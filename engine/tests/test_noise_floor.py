"""Полная тишина в дорожке звонка не доходит до FluidAudio: от неё один голос делился на несколько."""
import json
import wave
from pathlib import Path

import numpy as np
import pytest

from mostik_engine import paths

paths.setup_import_path()
from audio_transcription import diarization_worker as worker  # noqa: E402
from audio_transcription.audio import add_noise_floor  # noqa: E402

RATE = 16000


def _write(path: Path, samples, *, rate: int = RATE, channels: int = 1) -> Path:
    with wave.open(str(path), "wb") as out:
        out.setnchannels(channels)
        out.setsampwidth(2)
        out.setframerate(rate)
        out.writeframes(np.asarray(samples, dtype="<i2").tobytes())
    return path


def _read(path: Path):
    with wave.open(str(path), "rb") as source:
        return np.frombuffer(source.readframes(source.getnframes()), dtype="<i2").astype(float)


def _call(amplitude: float = 4000.0):
    """Две секунды «речи», три секунды нулей, две секунды «речи» и хвост короче блока."""
    speech = amplitude * np.sin(np.arange(2 * RATE) * 0.1)
    return np.concatenate([speech, np.zeros(3 * RATE), speech, np.zeros(777)])


@pytest.mark.parametrize("amplitude", [20000.0, 4000.0, 200.0])
def test_silence_becomes_quiet_noise_and_speech_stays(tmp_path, amplitude):
    samples = _call(amplitude)
    source = _write(tmp_path / "a.wav", samples)
    result = _read(add_noise_floor(source, tmp_path / "b.wav"))
    assert len(result) == len(samples)
    gap = result[2 * RATE + 100:5 * RATE - 100]
    speech_rms = amplitude / np.sqrt(2)
    # Шум есть, но не громче 36 дБ ниже речи (у тихой записи — одна единица PCM16).
    assert 0.5 < gap.std() < max(1.5, speech_rms * 10 ** (-36 / 20))
    assert result[-500:].std() > 0.5
    assert np.abs(result[:2 * RATE] - samples[:2 * RATE]).max() < max(8, amplitude * 0.05)


def test_same_recording_gives_same_noise_and_source_is_untouched(tmp_path):
    source = _write(tmp_path / "a.wav", _call())
    before = source.read_bytes()
    first = add_noise_floor(source, tmp_path / "b.wav").read_bytes()
    assert first == add_noise_floor(source, tmp_path / "c.wav").read_bytes()
    assert source.read_bytes() == before


def test_nothing_to_fill_returns_source(tmp_path):
    target = tmp_path / "out.wav"
    other = tmp_path / "a.m4a"
    other.write_bytes(b"not a wav")
    for source in (_write(tmp_path / "silent.wav", np.zeros(RATE)), _write(tmp_path / "empty.wav", []),
                   _write(tmp_path / "44.wav", _call(), rate=44100), other):
        assert add_noise_floor(source, target) == source
    assert not target.exists()


def test_worker_gives_fluidaudio_the_noisy_copy_and_removes_it(tmp_path, monkeypatch):
    source = _write(tmp_path / "prepared.wav", _call())
    binary = tmp_path / "fluidaudiocli"
    binary.write_text(
        "#!/bin/sh\n"
        f"cp \"$2\" '{tmp_path}/seen.wav'\n"
        "while [ $# -gt 0 ]; do [ \"$1\" = --output ] && out=\"$2\"; shift; done\n"
        "echo '{\"segments\": [{\"speakerId\": \"S1\", \"startTimeSeconds\": 0, \"endTimeSeconds\": 2}]}' > \"$out\"\n")
    binary.chmod(0o755)
    monkeypatch.setattr(worker, "_fluid_binary", lambda config: binary)
    monkeypatch.setattr(worker, "ensure_fluid_models", lambda **_: "ready")
    work = tmp_path / "work"
    work.mkdir()
    result = worker._run_fluidaudio(source, {}, work / "progress.json", work / "result.json")
    assert [turn.speakers for turn in result.turns] == [("speaker_1",)]
    assert _read(tmp_path / "seen.wav")[3 * RATE:4 * RATE].std() > 0.5
    assert not list(work.glob("*.wav")) and json.loads((work / "progress.json").read_text())["stage"]
