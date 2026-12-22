"""REC-8: дорожки встречи после сжатия (FLAC, Opus/CAF) читаются так же, как WAV.

Звук синтетический. Сжатие делает системный `/usr/bin/afconvert` — тем же способом, что приложение;
без него (не macOS) тесты кодека пропускаются.
"""
from __future__ import annotations

import json
import math
import shutil
import struct
import wave
from pathlib import Path

import pytest

from mostik_engine import audio_store
from mostik_engine import meeting as m
from mostik_engine import meeting_folder as mf
from mostik_engine import meeting_store

needs_afconvert = pytest.mark.skipif(not Path(audio_store.AFCONVERT).is_file(), reason="нет afconvert")


def write_wav(path: Path, seconds: float, frequency: float) -> bytes:
    count = int(seconds * 16_000)
    frames = b"".join(
        struct.pack("<h", int(5000 * math.sin(2 * math.pi * frequency * i / 16_000)) + (i * 7919) % 400 - 200)
        for i in range(count)
    )
    with wave.open(str(path), "wb") as writer:
        writer.setnchannels(1)
        writer.setsampwidth(2)
        writer.setframerate(16_000)
        writer.writeframes(frames)
    return frames


def frames_of(path: Path) -> bytes:
    with wave.open(str(path), "rb") as reader:
        return reader.readframes(reader.getnframes())


def compress(path: Path, fmt: str) -> Path:
    """Как приложение (`MeetingAudioCodec`): новый файл рядом, WAV удаляется."""
    target = path.with_suffix(".flac" if fmt == "flac" else ".caf")
    args = ["-f", "flac", "-d", "flac"] if fmt == "flac" else ["-f", "caff", "-d", "opus", "-b", "24000"]
    import subprocess

    subprocess.run([audio_store.AFCONVERT, *args, str(path), str(target)], check=True, capture_output=True)
    path.unlink()
    return target


def test_names_and_resolve(tmp_path):
    for name in ("mic.wav", "system.2.wav", "mic.flac", "system.caf", "mic.3.flac"):
        assert audio_store.is_audio_name(name) and mf.AUDIO_RE.match(name)
    for name in (".mic.partial.flac", "mic.m4a", "clip.flac"):
        assert not audio_store.is_audio_name(name)
    assert audio_store.resolve(tmp_path / "mic.wav") is None
    (tmp_path / "mic.flac").write_bytes(b"x")
    assert audio_store.resolve(tmp_path / "mic.wav") == tmp_path / "mic.flac"
    (tmp_path / "mic.wav").write_bytes(b"x")
    assert audio_store.resolve(tmp_path / "mic.wav") == tmp_path / "mic.wav", "оба на месте — WAV, он исходник"
    (tmp_path / "system.2.caf").write_bytes(b"x")
    assert audio_store.resolve(str(tmp_path / "system.2.wav")) == tmp_path / "system.2.caf"
    assert mf.audio_files(tmp_path) == ["mic.flac", "mic.wav", "system.2.caf"]


@needs_afconvert
def test_flac_decodes_bit_exact_and_keeps_sample_count(tmp_path):
    original = write_wav(tmp_path / "mic.wav", 3.0, 220)
    flac = compress(tmp_path / "mic.wav", "flac")
    decoded = audio_store.as_wav(tmp_path / "mic.wav", tmp_path / ".scratch")
    assert decoded is not None and decoded.parent.name == ".scratch"
    assert frames_of(decoded) == original, "FLAC — бит в бит, метки sync.jsonl по сэмплам остаются верными"
    assert abs(audio_store.seconds(flac) - 3.0) < 1e-6
    assert abs(mf.wav_seconds(flac) - 3.0) < 1e-6


@needs_afconvert
def test_opus_keeps_duration(tmp_path):
    write_wav(tmp_path / "system.wav", 4.0, 330)
    caf = compress(tmp_path / "system.wav", "compact")
    decoded = audio_store.as_wav(tmp_path / "system.wav", tmp_path / ".scratch")
    with wave.open(str(decoded), "rb") as reader:
        assert (reader.getframerate(), reader.getnchannels(), reader.getsampwidth()) == (16_000, 1, 2)
        assert reader.getnframes() == 64_000, "Opus/CAF хранит точное число кадров"
    assert abs(audio_store.seconds(caf) - 4.0) < 0.05


@needs_afconvert
def test_broken_compressed_track_fails_with_code(tmp_path):
    (tmp_path / "mic.flac").write_bytes(b"fLaC not really")
    with pytest.raises(audio_store.AudioDecodeError) as error:
        audio_store.as_wav(tmp_path / "mic.wav", tmp_path / ".scratch")
    assert error.value.code == "bad_audio"


@needs_afconvert
def test_assemble_tracks_joins_compressed_segments(tmp_path):
    folder = tmp_path / "2026-12-21-100000"
    folder.mkdir()
    first = write_wav(folder / "mic.wav", 2.0, 220)
    second = write_wav(folder / "mic.2.wav", 1.0, 440)
    mf.update_manifest(folder, {"recording": {"segments": [
        {"track": "mic", "file": "mic.wav", "offset_seconds": 0},
        {"track": "mic", "file": "mic.2.wav", "offset_seconds": 3.0},
    ]}})
    scratch = folder / ".scratch"
    scratch.mkdir()
    before = frames_of(Path(m.assemble_tracks({}, folder, scratch)["mic"]))
    compress(folder / "mic.wav", "flac")
    compress(folder / "mic.2.wav", "flac")
    shutil.rmtree(scratch)
    scratch.mkdir()
    after = m.assemble_tracks({}, folder, scratch)
    assert frames_of(Path(after["mic"])) == before
    assert len(before) == 4 * 16_000 * 2 and before[2 * 32_000:3 * 32_000] == bytes(32_000)
    assert first and second


@needs_afconvert
@pytest.mark.parametrize("fmt", ["flac", "compact"])
def test_rerun_meeting_reads_compressed_tracks(tmp_path, monkeypatch, fmt):
    """Повтор расшифровки и «без голосов» после сжатия: движок получает читаемый WAV той же длины."""
    folder = tmp_path / "2026-12-21-110000"
    folder.mkdir()
    write_wav(folder / "mic.wav", 2.0, 220)
    write_wav(folder / "system.wav", 2.0, 330)
    for name in ("mic.wav", "system.wav"):
        compress(folder / name, fmt)
    seen: dict[str, int] = {}
    real_usable = m.track_usable

    def usable(path):
        ok, duration = real_usable(path)
        if path:
            with wave.open(str(path), "rb") as reader:
                seen[Path(path).name] = reader.getnframes()
        return ok, duration

    monkeypatch.setattr(m, "track_usable", usable)
    monkeypatch.setattr(m, "diarization_problem", lambda **kw: None)
    monkeypatch.setattr(m, "run_track", lambda command, **kw: None)
    monkeypatch.setattr(m, "load_segments", lambda output: [])
    payload = {"mic": str(folder / "mic.wav"), "system": str(folder / "system.wav"), "out_dir": str(folder),
               "language": "ru", "diarize": False}
    m.run_meeting(payload, lambda event: None)
    assert seen == {"mic.decoded.wav": 32_000, "system.decoded.wav": 32_000}
    assert not (folder / ".scratch").exists(), "декодированные копии убраны вместе с временной папкой"
    assert sorted(mf.audio_files(folder)) == sorted(p.name for p in folder.iterdir() if p.suffix in (".flac", ".caf"))
    manifest = json.loads((folder / "manifest.json").read_text())
    assert manifest["audio"]["files"] == mf.audio_files(folder)


def test_meeting_store_sees_compressed_meeting(tmp_path):
    folder = tmp_path / "2026-12-21-120000"
    folder.mkdir()
    (folder / "mic.flac").write_bytes(b"x")
    assert meeting_store._is_meeting(folder)
    assert meeting_store.load(folder).status == "recorded"


def test_cancel_stops_decoder_process(tmp_path):
    """ARCH-4 × REC-8: «Отменить» останавливает и декодирование сжатой дорожки, а не ждёт его конца."""
    import threading
    import time

    from mostik_engine import meeting_cancel

    token = meeting_cancel.CancelToken()
    meeting_cancel.bind(token)
    timer = threading.Timer(0.3, token.cancel)
    timer.start()
    started = time.monotonic()
    try:
        with pytest.raises(meeting_cancel.MeetingCancelled):
            audio_store._run_decoder(["/bin/sleep", "30"])
    finally:
        timer.cancel()
        meeting_cancel.bind(None)
    assert time.monotonic() - started < 10


def test_decoder_without_token_runs_as_before():
    code, stderr = audio_store._run_decoder(["/bin/sh", "-c", "echo oops >&2; exit 3"])
    assert code == 3 and stderr.strip() == b"oops"


def test_decode_error_message_has_no_raw_afconvert_output(tmp_path, monkeypatch):
    """Сообщение AudioDecodeError уходит в engine.log и приложению: путь из stderr afconvert не попадает."""
    leaked = "/Users/demo/Library/Application Support/Mostik/meetings/2026-12-21-120000/mic.flac"
    monkeypatch.setattr(audio_store, "_run_decoder",
                        lambda command: (1, f"Error: ExtAudioFileOpenURL failed for {leaked} ('typ?')".encode()))
    (tmp_path / "mic.flac").write_bytes(b"x")
    with pytest.raises(audio_store.AudioDecodeError) as error:
        audio_store.decode_to_wav(tmp_path / "mic.flac", tmp_path / ".scratch" / "mic.decoded.wav")
    message = str(error.value)
    assert message.startswith("mic.flac: afconvert exit 1") and "/Users/demo" not in message
    assert "скрыт" in message
