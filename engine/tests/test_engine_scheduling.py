"""Медленная проверяющая модель и сбои файлового режима, без весов моделей и микрофона."""
import sys
import threading
import wave

import numpy as np
import pytest

from conftest import SR, FakePool, FakeVerifier, tone
from mostik_engine import meeting, verifier_worker
from mostik_engine.server import Engine, read_wav_pcm16
from test_audit_asr import write_wav
from test_audit_engine import dictate
from test_protocol import Sink, send


def test_dictation_finishes_while_file_waits_for_verification(tmp_path):
    wav = tmp_path / "recording.wav"
    write_wav(wav, tone(32) * 32767)
    verifier = FakeVerifier()  # приняла пачки; ответ для файла подадим после диктовки
    sink = Sink()
    engine = Engine(sink, pool=FakePool(), verifier=verifier, polishers={})
    send(engine, cmd="transcribe_file", id=1, session="file", path=str(wav))
    sink.wait(lambda e: e.get("session") == "file" and e.get("stage") == "verify")
    try:
        dictate(engine, "interactive", 10)
        assert sink.wait(lambda e: e.get("id") == 11, timeout=2)["text"]
        assert not any(e.get("id") == 1 for e in sink.lines)
        session = engine._live["file"]
        assert session.samples == SR * 32 and not session._buffer
        for pack in session.packs:
            if pack.submitted:
                engine._on_verifier({"window_id": f"file:{pack.index}", "text": "проверено"})
        assert sink.wait(lambda e: e.get("id") == 1)["verifier"] == "done"
    finally:
        send(engine, cmd="cancel", session="file")


@pytest.mark.parametrize("during", ["load", "step"])
def test_failed_file_releases_its_hold_and_answers_once(tmp_path, monkeypatch, during):
    seen = []
    class Backend:
        def hold(self, session):
            return lambda: seen.append(session)

    def fail(*args, **kwargs):
        raise RuntimeError("Искусственная ошибка обработки")

    wav = tmp_path / "test.wav"
    write_wav(wav, tone(2) * 32767)
    pool = FakePool()
    if during == "load":
        monkeypatch.setattr("mostik_engine.server.read_wav_pcm16", fail)
    else:
        monkeypatch.setattr(pool, "speech_spans", fail)
    sink = Sink()
    engine = Engine(sink, pool=pool, verifier=FakeVerifier(), polishers={"mlx": Backend()})
    send(engine, cmd="transcribe_file", id=7, session="failed", path=str(wav))
    error = sink.wait(lambda e: e.get("id") == 7)
    assert error["event"] == "error" and error["session"] == "failed"
    assert "failed" not in engine._live and seen == ["failed"]
    assert sum(e.get("id") == 7 for e in sink.lines) == 1


def test_cancel_during_file_verification_releases_session_immediately(tmp_path, monkeypatch):
    wav = tmp_path / "cancel.wav"
    write_wav(wav, tone(32) * 32767)
    sink = Sink()
    verifier = FakeVerifier()
    engine = Engine(sink, pool=FakePool(), verifier=verifier, polishers={})
    settled = threading.Event()
    finish = engine._finish
    def until_finished(*args):
        try:
            finish(*args)
        finally:
            settled.set()
    monkeypatch.setattr(engine, "_finish", until_finished)
    send(engine, cmd="transcribe_file", id=20, session="old", path=str(wav))
    sink.wait(lambda e: e.get("session") == "old" and e.get("stage") == "verify")
    session = engine._live["old"]
    send(engine, cmd="cancel", id=21, session="old")
    assert sink.wait(lambda e: e.get("id") == 21)["ok"]
    assert session.cancelled and "old" in verifier.cancelled
    assert "old" not in engine._live
    assert settled.wait(2)
    assert not any(e.get("id") == 20 for e in sink.lines)


def test_failure_of_cancelled_read_cannot_finish_a_reused_session(tmp_path, monkeypatch):
    entered, resume, finished = threading.Event(), threading.Event(), threading.Event()
    def blocked_read(path):
        entered.set()
        resume.wait(5)
        raise OSError("Искусственный отказ чтения")

    sink = Sink()
    engine = Engine(sink, pool=FakePool(), verifier=FakeVerifier(), polishers={})
    fail = engine._session_failed
    def failed(*args):
        try:
            fail(*args)
        finally:
            finished.set()
    monkeypatch.setattr("mostik_engine.server.read_wav_pcm16", blocked_read)
    monkeypatch.setattr(engine, "_session_failed", failed)
    send(engine, cmd="transcribe_file", id=30, session="same", path=str(tmp_path / "old.wav"))
    try:
        assert entered.wait(2)
        old = engine._live["same"]
        send(engine, cmd="cancel", id=31, session="same")
        send(engine, cmd="start", id=32, session="same", verify=False)
        replacement = engine._live["same"]
        assert replacement is not old
        resume.set()
        assert finished.wait(2)
        assert engine._live["same"] is replacement and not replacement.cancelled
        assert not any(e.get("id") == 30 for e in sink.lines)
    finally:
        resume.set()
        send(engine, cmd="cancel", session="same")


def test_cold_worker_accepts_bounded_audio_and_drops_cancelled_windows(tmp_path, monkeypatch):
    gate = tmp_path / "ready"
    script = """
import json, pathlib, sys, time
while not pathlib.Path(sys.argv[1]).exists():
    time.sleep(0.01)
print(json.dumps({"ready": True}), flush=True)
for line in sys.stdin:
    request = json.loads(line)
    if "window_id" in request:
        print(json.dumps({"window_id": request["window_id"], "text": "ok"}), flush=True)
"""
    monkeypatch.setattr(verifier_worker.isolation, "module_command",
                        lambda *args: [sys.executable, "-I", "-c", script, str(gate)])
    monkeypatch.setattr(verifier_worker, "MAX_PENDING_PACKS", 2)
    received = []
    delivered = threading.Event()
    def accept(message):
        received.append(message["window_id"])
        if len(received) == 2:
            delivered.set()
    client = verifier_worker.VerifierClient(on_result=accept)
    pcm = bytes(SR * 2 * 8)
    sent = threading.Event()
    def submit():
        if client.submit("a:0", "a", pcm, "ru"):
            sent.set()
    thread = threading.Thread(target=submit, daemon=True)
    thread.start()
    try:
        assert sent.wait(2), "медленная загрузка не должна задерживать отправителя"
        assert client.submit("b:0", "b", pcm, "ru")
        assert not client.submit("c:0", "c", pcm, "ru")
        assert client.submit("primary:1", "primary", pcm, "en", urgent=True)
        client.cancel("a")
        gate.touch()
        assert delivered.wait(3)
        assert set(received) == {"b:0", "primary:1"}
    finally:
        gate.touch()
        thread.join(timeout=2)
        client.stop()


def test_worker_that_never_reports_ready_is_stopped(monkeypatch):
    monkeypatch.setattr(verifier_worker, "READY_TIMEOUT_S", 0.1)
    monkeypatch.setattr(verifier_worker.isolation, "module_command",
                        lambda *args: [sys.executable, "-I", "-c", "import time; time.sleep(10)"])
    client = verifier_worker.VerifierClient()
    try:
        assert client.ensure()
        process = client._process
        assert not client.wait_ready(2)
        assert process.wait(timeout=1) != 0
    finally:
        client.stop()


def test_stop_reaps_a_ready_worker_that_has_stopped_reading(monkeypatch):
    script = """import time; print('{"ready":true}', flush=True); time.sleep(20)"""
    monkeypatch.setattr(verifier_worker.isolation, "module_command",
                        lambda *args: [sys.executable, "-I", "-c", script])
    monkeypatch.setattr(verifier_worker, "STOP_TIMEOUT_S", 0.25)
    client = verifier_worker.VerifierClient()
    assert client.ensure()
    process = client._process
    try:
        assert client.wait_ready(2)
        entered = threading.Event()
        pipe = process.stdin
        class ObservedPipe:
            def write(self, data):
                entered.set()
                return pipe.write(data)
            flush = pipe.flush
            close = pipe.close
        process.stdin = ObservedPipe()
        assert client.submit("a:0", "a", bytes(SR * 2 * 24), "ru")
        assert entered.wait(2)
        finished = threading.Event()
        def stop():
            client.cancel("a")
            client.stop()
            finished.set()
        thread = threading.Thread(target=stop, daemon=True)
        thread.start()
        assert finished.wait(3)
        assert process.poll() is not None
    finally:
        if process.poll() is None:
            process.kill()
            process.wait(timeout=2)


def test_track_finishes_with_large_unused_stdout(monkeypatch):
    monkeypatch.setattr(meeting, "check_media_tools", lambda *args: None)
    command = [sys.executable, "-I", "-c",
               "import signal, sys; signal.alarm(3); sys.stdout.write('x' * 524288); sys.stdout.flush()"]
    meeting.run_track(command, track="mic", index=0, count=1, emit=lambda event: None)


def test_segment_join_keeps_overlaps_gaps_and_native_pcm(tmp_path):
    first, second, third = [tmp_path / (name + ".wav") for name in ("one", "two", "three")]
    write_wav(first, np.full(SR * 2, 1000))
    write_wav(second, np.full(SR, -1000))
    write_wav(third, np.full(SR, 4))
    target = tmp_path / "joined.wav"
    assert meeting.join_segments([(third, 4), (first, 0), (second, 1)], target) == target
    expected = [1000] * SR + [-1000] * SR + [0] * (2 * SR) + [4] * SR
    with wave.open(str(target), "rb") as reader:
        assert reader.getnframes() == 5 * SR
    assert read_wav_pcm16(target) == np.array(expected, dtype="<i2").tobytes()
