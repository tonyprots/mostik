"""Трек ARCH ревью 2026-12-21: снимок настроек в hello (ARCH-3), отмена встречи и проверяющая
посреди неё (ARCH-4), выгрузка пула диктовки (ARCH-5), версия протокола (ARCH-8).

Всё на поддельных моделях и синтетических папках; transcriber подменяется.
"""
from __future__ import annotations

import sys
import threading
import time
import types

import pytest

from conftest import FakePool, FakeVerifier
from mostik_engine import engine_protocol, meeting_cancel, memory_policy
from mostik_engine.personal_glossary import PersonalGlossary
from mostik_engine.server import Engine
from test_protocol import Sink, send

GIB = memory_policy.GIB


class TrackingPool(FakePool):
    """Пул, который помнит загруженные языки, выгрузку и подъём."""

    def __init__(self, loaded=("ru",)) -> None:
        super().__init__()
        self.languages = set(loaded)
        self.unloaded = 0
        self.warmed: list[str] = []
        self.warm_event = threading.Event()

    def has_primary(self, language):
        return language in self.languages

    def unload_all(self):
        self.unloaded += 1
        self.languages.clear()
        return []

    def warmup(self, language):
        self.warmed.append(language)
        self.languages.add(language)
        self.warm_event.set()
        return [language]


class TrackingLLM:
    def __init__(self) -> None:
        self.swept: list[float] = []

    def sweep(self, now=None):
        self.swept.append(now)
        return True

    def status(self):
        return {"available": True}


def make_engine(tmp_path, *, ram=8 * GIB, pool=None, polishers=None, settings_wait=0.0):
    sink = Sink()
    verifier = FakeVerifier()
    eng = Engine(sink, pool=pool or FakePool(), verifier=verifier,
                 personal=PersonalGlossary(tmp_path / "glossary.yaml", import_transcriber=False),
                 polishers=polishers if polishers is not None else {}, settings_wait=settings_wait, ram_bytes=ram)
    verifier.sink = eng._on_verifier
    return eng, sink


def fake_meeting(monkeypatch, run):
    monkeypatch.setitem(sys.modules, "mostik_engine.meeting", types.SimpleNamespace(run_meeting=run))


DONE = {"transcript_md": "/x/t.md", "transcript_json": "/x/t.json", "speakers": 1, "seconds": 0.1}


# --- ARCH-8: версия протокола -------------------------------------------------------------

def test_protocol_warning():
    assert engine_protocol.protocol_warning(engine_protocol.PROTOCOL_VERSION) is None
    assert "mismatch" in engine_protocol.protocol_warning(engine_protocol.PROTOCOL_VERSION + 1)
    assert "no protocol" in engine_protocol.protocol_warning(None)
    assert "not an integer" in engine_protocol.protocol_warning("1")
    assert "not an integer" in engine_protocol.protocol_warning(True)


def test_hello_reports_protocol_and_survives_mismatch(tmp_path):
    eng, sink = make_engine(tmp_path)
    send(eng, cmd="hello", id=1, protocol=999)
    reply = sink.wait(lambda e: e.get("id") == 1)
    assert reply["ok"] is True and reply["protocol"] == engine_protocol.PROTOCOL_VERSION


def test_protocol_version_matches_app():
    from pathlib import Path

    swift = (Path(__file__).resolve().parents[2] / "Sources" / "MostikCore" / "EngineProtocol.swift").read_text("utf-8")
    assert f"public static let version = {engine_protocol.PROTOCOL_VERSION}" in swift


# --- ARCH-3: снимок настроек ----------------------------------------------------------------

def test_parse_settings_keeps_known_typed_keys():
    parsed = engine_protocol.parse_settings({
        "voice_memory": True, "hidden_terms": ["Mostik", "kafka"], "power": {"thermal": "serious"},
        "polish_cli": "codex", "unknown": 1,
    })
    assert parsed == {"voice_memory": True, "hidden_terms": ["Mostik", "kafka"],
                      "power": {"thermal": "serious"}, "polish_cli": "codex"}
    assert engine_protocol.parse_settings({"voice_memory": "yes", "hidden_terms": [1], "power": []}) == {}
    assert engine_protocol.parse_settings(None) == {}


def test_hello_settings_applied_before_next_command(tmp_path):
    eng, sink = make_engine(tmp_path)
    send(eng, cmd="hello", id=1, settings_only=True, protocol=engine_protocol.PROTOCOL_VERSION,
         settings={"voice_memory": True, "hidden_terms": [" Kafka ", ""],
                   "power": {"thermal": "serious", "on_battery": False, "low_power": False, "battery": None}})
    # Ответ на settings_only — сразу, синхронно: без опроса бэкендов.
    assert sink.lines[-1]["id"] == 1 and sink.lines[-1]["protocol"] == engine_protocol.PROTOCOL_VERSION
    assert eng.voice_memory is True
    assert eng.hidden_terms == frozenset({"Kafka"})
    assert eng.power.verifier_enabled is False
    assert eng._settings_ready.is_set()
    # Живые изменения по-прежнему отдельными командами.
    send(eng, cmd="voices_config", id=2, enabled=False)
    assert eng.voice_memory is False


def test_queued_meeting_waits_for_settings_snapshot(tmp_path, monkeypatch):
    """Встреча из очереди пришла раньше рукопожатия: полоса ждёт снимок и берёт из него голосовую память."""
    eng, sink = make_engine(tmp_path, settings_wait=5.0)
    seen = {}

    def run(payload, emit):
        seen.update(payload)
        return dict(DONE)

    fake_meeting(monkeypatch, run)
    send(eng, cmd="meeting", id=5, mic="/m.wav", system="/s.wav", out_dir=str(tmp_path / "m1"), language="ru")
    time.sleep(0.3)
    assert not seen, "без снимка настроек встреча не стартует"
    send(eng, cmd="hello", id=6, settings_only=True, settings={"voice_memory": True})
    sink.wait(lambda e: e.get("event") == "meeting_done" and e.get("id") == 5)
    assert seen["voice_memory"] is True


def test_meeting_runs_with_defaults_when_snapshot_never_comes(tmp_path, monkeypatch):
    eng, sink = make_engine(tmp_path, settings_wait=0.2)
    fake_meeting(monkeypatch, lambda payload, emit: dict(DONE))
    send(eng, cmd="meeting", id=7, mic="/m.wav", system="/s.wav", out_dir=str(tmp_path / "m2"), language="ru")
    sink.wait(lambda e: e.get("event") == "meeting_done" and e.get("id") == 7)


# --- ARCH-4: отмена встречи и проверяющая посреди неё -------------------------------------

def test_verifier_policy_by_memory():
    assert memory_policy.verifier_during_meeting(8 * GIB) is False
    assert memory_policy.verifier_during_meeting(16 * GIB) is False
    assert memory_policy.verifier_during_meeting(32 * GIB) is True
    assert memory_policy.verifier_during_meeting(None) is False, "неизвестный объём — безопасная сторона"


@pytest.mark.parametrize("ram, allowed", [(8 * GIB, False), (64 * GIB, True)])
def test_verifier_allowed_during_meeting_depends_on_memory(tmp_path, ram, allowed):
    eng, _ = make_engine(tmp_path, ram=ram)
    assert eng.verifier_allowed() is True
    eng.meeting_running.set()
    assert eng.verifier_allowed() is allowed
    eng.meeting_running.clear()
    assert eng.verifier_allowed() is True


def test_cancel_running_meeting(tmp_path, monkeypatch):
    eng, sink = make_engine(tmp_path)
    started = threading.Event()

    def run(payload, emit):
        token = meeting_cancel.current()
        assert token is not None
        started.set()
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            token.check()  # как run_track после остановки transcriber
            time.sleep(0.01)
        return dict(DONE)

    fake_meeting(monkeypatch, run)
    out = str(tmp_path / "m3")
    send(eng, cmd="meeting", id=8, mic="/m.wav", system="/s.wav", out_dir=out, language="ru")
    assert started.wait(5)
    send(eng, cmd="meeting_cancel", id=9, out_dir=out)
    assert sink.wait(lambda e: e.get("id") == 9)["cancelled"] == "running"
    error = sink.wait(lambda e: e.get("id") == 8 and e.get("event") == "error")
    assert error["code"] == "cancelled"
    assert meeting_cancel.current() is None
    deadline = time.monotonic() + 2
    while eng.meeting_running.is_set() and time.monotonic() < deadline:
        time.sleep(0.01)
    assert not eng.meeting_running.is_set()


def test_cancel_queued_meeting_skips_it(tmp_path, monkeypatch):
    eng, sink = make_engine(tmp_path)
    release = threading.Event()
    ran: list[str] = []

    def run(payload, emit):
        ran.append(payload["out_dir"])
        if payload["out_dir"].endswith("first"):
            release.wait(5)
        return dict(DONE)

    fake_meeting(monkeypatch, run)
    first, second = str(tmp_path / "first"), str(tmp_path / "second")
    from mostik_engine import meeting_folder as mf

    (tmp_path / "second").mkdir()
    mf.update_manifest(tmp_path / "second", {"transcript": {"status": "pending"}})
    send(eng, cmd="meeting", id=10, mic="/m.wav", system="/s.wav", out_dir=first, language="ru")
    send(eng, cmd="meeting", id=11, mic="/m.wav", system="/s.wav", out_dir=second, language="ru")
    send(eng, cmd="meeting_cancel", id=12, out_dir=second)
    assert sink.wait(lambda e: e.get("id") == 12)["cancelled"] == "queued"
    release.set()
    sink.wait(lambda e: e.get("id") == 10 and e.get("event") == "meeting_done")
    error = sink.wait(lambda e: e.get("id") == 11 and e.get("event") == "error")
    assert error["code"] == "cancelled" and ran == [first]
    transcript = mf.read_manifest(tmp_path / "second")["transcript"]
    assert transcript["status"] == "cancelled" and transcript["code"] is None, "восстановление не вернёт её в очередь"
    # Отмена чужой или уже завершённой встречи — не ошибка.
    send(eng, cmd="meeting_cancel", id=13, out_dir=first)
    assert sink.wait(lambda e: e.get("id") == 13)["cancelled"] == "none"
    send(eng, cmd="meeting_cancel", id=14)
    assert sink.wait(lambda e: e.get("id") == 14)["code"] == "bad_request"


def test_run_track_cancel_stops_subprocess(monkeypatch):
    """Настоящий дочерний процесс вместо transcriber: отмена останавливает его, а не ждёт конца."""
    from mostik_engine import meeting as m

    token = meeting_cancel.CancelToken()
    meeting_cancel.bind(token)
    try:
        threading.Timer(0.3, token.cancel).start()
        started = time.monotonic()
        with pytest.raises(meeting_cancel.MeetingCancelled):
            m.run_track([sys.executable, "-c", "import time; time.sleep(30)"], track="mic", index=0, count=1,
                        emit=lambda event: None)
        assert time.monotonic() - started < 10
    finally:
        meeting_cancel.bind(None)


def test_run_track_cancelled_before_start_does_not_spawn(monkeypatch):
    from mostik_engine import meeting as m

    token = meeting_cancel.CancelToken()
    token.cancel()
    meeting_cancel.bind(token)
    spawned = []
    monkeypatch.setattr(m.subprocess, "Popen", lambda *a, **k: spawned.append(a))
    try:
        with pytest.raises(meeting_cancel.MeetingCancelled):
            m.run_track(["true"], track="mic", index=0, count=1, emit=lambda event: None)
    finally:
        meeting_cancel.bind(None)
    assert spawned == []


# --- ARCH-5: выгрузка пула диктовки ---------------------------------------------------------

def test_unload_policy():
    assert memory_policy.unload_dictation_for_meeting(8 * GIB) is True
    assert memory_policy.unload_dictation_for_meeting(16 * GIB) is True
    assert memory_policy.unload_dictation_for_meeting(24 * GIB) is False
    assert memory_policy.unload_dictation_for_meeting(None) is True
    assert memory_policy.reload_dictation_after_meeting(8 * GIB, unloaded=True, queue_empty=True) is True
    assert memory_policy.reload_dictation_after_meeting(8 * GIB, unloaded=True, queue_empty=False) is False
    assert memory_policy.reload_dictation_after_meeting(8 * GIB, unloaded=False, queue_empty=True) is False
    assert memory_policy.reload_dictation_after_meeting(32 * GIB, unloaded=True, queue_empty=True) is False


def test_total_ram_is_positive_or_none():
    value = memory_policy.total_ram_bytes()
    assert value is None or value > GIB


def test_small_mac_unloads_pool_and_llm_then_reloads(tmp_path, monkeypatch):
    pool, llm = TrackingPool(("ru",)), TrackingLLM()
    eng, sink = make_engine(tmp_path, ram=8 * GIB, pool=pool, polishers={"mlx": llm})
    seen = {}

    def run(payload, emit):
        seen["unloaded"] = pool.unloaded
        seen["languages"] = set(pool.languages)
        return dict(DONE)

    fake_meeting(monkeypatch, run)
    send(eng, cmd="meeting", id=20, mic="/m.wav", system="/s.wav", out_dir=str(tmp_path / "m4"), language="ru")
    sink.wait(lambda e: e.get("id") == 20 and e.get("event") == "meeting_done")
    assert seen == {"unloaded": 1, "languages": set()}, "transcriber стартует без моделей диктовки"
    assert llm.swept and llm.swept[0] > time.monotonic() + 1e6, "локальная LLM выгружена как по простою"
    assert pool.warm_event.wait(5) and pool.warmed == ["ru"], "после встречи пул поднимается в фоне"


def test_big_mac_keeps_pool(tmp_path, monkeypatch):
    pool = TrackingPool(("ru",))
    eng, sink = make_engine(tmp_path, ram=64 * GIB, pool=pool, polishers={})
    fake_meeting(monkeypatch, lambda payload, emit: dict(DONE))
    send(eng, cmd="meeting", id=21, mic="/m.wav", system="/s.wav", out_dir=str(tmp_path / "m5"), language="ru")
    sink.wait(lambda e: e.get("id") == 21 and e.get("event") == "meeting_done")
    time.sleep(0.1)
    assert pool.unloaded == 0 and pool.warmed == []


def test_model_pool_unload_all_drops_everything():
    from mostik_engine.models import ModelPool, _slot

    pool = ModelPool()
    pool._primary[_slot("ru")] = object()
    pool._vad = object()
    pool._used.update({_slot("ru"): time.monotonic(), "vad": time.monotonic()})
    assert pool.has_primary("ru")
    pool.unload_all()
    assert not pool.has_primary("ru") and pool._vad is None


# --- ревью ветки w3-manifest: отмена ждущей встречи, гонки выгрузки, внуки transcriber -------

def test_cancel_queued_meeting_is_persisted_at_once(tmp_path, monkeypatch):
    """Отмена ждущей встречи: манифест и `error cancelled` — сразу, а не когда полоса до неё дойдёт.

    Иначе выход из приложения или перезапуск движка за время текущей встречи теряли отмену.
    """
    eng, sink = make_engine(tmp_path)
    release, started = threading.Event(), threading.Event()
    ran: list[str] = []

    def run(payload, emit):
        ran.append(payload["out_dir"])
        if payload["out_dir"].endswith("first"):
            started.set()
            release.wait(5)
        return dict(DONE)

    fake_meeting(monkeypatch, run)
    from mostik_engine import meeting_folder as mf

    first, second = str(tmp_path / "first"), str(tmp_path / "second")
    (tmp_path / "second").mkdir()
    mf.update_manifest(tmp_path / "second", {"transcript": {"status": "pending"}})
    try:
        send(eng, cmd="meeting", id=30, mic="/m.wav", system="/s.wav", out_dir=first, language="ru")
        assert started.wait(5)  # иначе на медленной машине отмена второй обгоняет старт первой
        send(eng, cmd="meeting", id=31, mic="/m.wav", system="/s.wav", out_dir=second, language="ru")
        send(eng, cmd="meeting_cancel", id=32, out_dir=second)
        # Первая встреча ещё идёт, а отмена второй уже записана и объявлена.
        error = sink.wait(lambda e: e.get("id") == 31 and e.get("event") == "error", timeout=2)
        assert error["code"] == "cancelled"
        assert sink.wait(lambda e: e.get("id") == 32)["cancelled"] == "queued"
        assert mf.read_manifest(tmp_path / "second")["transcript"]["status"] == "cancelled"
        assert not release.is_set() and ran == [first]
        # Повтор той же папки — новая заявка, прежняя отмена её не снимает.
        send(eng, cmd="meeting", id=33, mic="/m.wav", system="/s.wav", out_dir=second, language="ru")
    finally:
        release.set()
    sink.wait(lambda e: e.get("id") == 33 and e.get("event") == "meeting_done")
    assert ran == [first, second]
    assert len([e for e in sink.lines if e.get("id") == 31 and e.get("event") == "error"]) == 1, \
        "полоса не шлёт второй error за уже снятую заявку"


def test_unload_skipped_when_dictation_started_after_idle_check(tmp_path, monkeypatch):
    """Диктовка, начатая между `idle()` полосы и выгрузкой, не теряет модель посреди работы."""
    pool = TrackingPool(("en",))
    eng, _ = make_engine(tmp_path, ram=8 * GIB, pool=pool)
    with eng._sessions_lock:
        eng._live["s1"] = object()
    assert eng._unload_for_meeting() == []
    assert pool.unloaded == 0 and pool.languages == {"en"}
    with eng._sessions_lock:
        eng._live.clear()
    assert eng._unload_for_meeting() == ["en"] and pool.unloaded == 1


def test_cancel_kills_grandchild_that_ignores_sigterm(monkeypatch):
    """Лидер группы умер от SIGTERM, внук SIGTERM игнорирует и держит stdout: SIGKILL группе всё равно уходит."""
    from mostik_engine import meeting as m

    monkeypatch.setattr(meeting_cancel, "KILL_AFTER_S", 0.5)
    grandchild = ("import signal, time; signal.signal(signal.SIGTERM, signal.SIG_IGN); time.sleep(30)")
    parent = ("import subprocess, sys, time; "
              f"subprocess.Popen([sys.executable, '-c', {grandchild!r}]); time.sleep(30)")
    token = meeting_cancel.CancelToken()
    meeting_cancel.bind(token)
    try:
        threading.Timer(0.5, token.cancel).start()
        started = time.monotonic()
        with pytest.raises(meeting_cancel.MeetingCancelled):
            m.run_track([sys.executable, "-c", parent], track="mic", index=0, count=1, emit=lambda event: None)
        assert time.monotonic() - started < 10, "run_track не ждёт внука, который держит stdout"
    finally:
        meeting_cancel.bind(None)


def test_cancel_after_last_track_stops_meeting(tmp_path, monkeypatch):
    """Отмена во время сведения (дорожки уже кончились): встреча не доходит до meeting_done."""
    from mostik_engine import meeting as m
    from mostik_engine import meeting_folder as mf

    out = tmp_path / "2026-12-21-100000"
    token = meeting_cancel.CancelToken()

    def track(command, **kwargs):
        token.cancel()  # отмена пришла, когда transcriber уже вышел

    monkeypatch.setattr(m, "track_usable", lambda path: (bool(path), 10.0))
    monkeypatch.setattr(m, "run_track", track)
    monkeypatch.setattr(m, "load_segments", lambda output: [])
    meeting_cancel.bind(token)
    try:
        with pytest.raises(meeting_cancel.MeetingCancelled):
            m.run_meeting({"mic": "/m.wav", "system": None, "out_dir": str(out), "language": "ru"}, lambda e: None)
    finally:
        meeting_cancel.bind(None)
    assert not (out / "transcript.md").exists()
    transcript = mf.read_manifest(out)["transcript"]
    assert transcript["status"] == "cancelled" and transcript["code"] is None
