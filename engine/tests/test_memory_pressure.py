"""Нехватка памяти на Mac с 8 ГБ: прогретая, но не понадобившаяся модель уходит раньше. Модели не нужны."""
from __future__ import annotations

import sys
import time

import pytest

from mostik_engine import memory_policy, models
from mostik_engine.personal_glossary import PersonalGlossary
from mostik_engine.server import Engine
from test_protocol import Sink

GIB = memory_policy.GIB


class Recognizer:
    def recognize(self, waveform, sample_rate=None):
        return "слово"


@pytest.fixture
def pool(monkeypatch):
    import onnx_asr

    monkeypatch.setattr(onnx_asr, "load_model", lambda *args, **kwargs: Recognizer())
    monkeypatch.setattr(onnx_asr, "load_vad", lambda *args, **kwargs: object())
    monkeypatch.setattr(models, "_local_path", lambda entry: None)
    return models.ModelPool()


def after(seconds: float) -> float:
    return time.monotonic() + seconds


def test_unused_model_leaves_early_only_under_pressure(pool):
    pool.warmup("ru")
    assert pool.sweep(after(300)) == []
    assert pool.sweep(after(170), release_unused=True) == []
    assert len(pool.sweep(after(190), release_unused=True)) == 1
    assert not pool.has_primary("ru")


def test_dictated_model_keeps_the_usual_timeout(pool):
    pool.warmup("ru")
    pool.primary("ru")  # диктовка
    pool.warmup("ru")   # разблокировка экрана греет ещё раз
    assert pool.sweep(after(590), release_unused=True) == []
    assert pool.sweep(after(610)) and not pool.has_primary("ru")


def test_model_warmed_again_after_release_is_unused_again(pool):
    pool.warmup("ru")
    pool.primary("ru")
    pool.unload_all()
    pool.warmup("ru")
    assert pool.sweep(after(190), release_unused=True)


@pytest.mark.parametrize("ram, level, expected", [
    (8 * GIB, 1, False), (8 * GIB, 2, True), (8 * GIB, 4, True), (8 * GIB, None, False),
    (16 * GIB, 4, False), (None, 4, False),
])
def test_policy(monkeypatch, ram, level, expected):
    monkeypatch.setattr(memory_policy, "memory_pressure_level", lambda: level)
    assert memory_policy.release_unused_early(ram) is expected


def test_sweeper_passes_the_policy_to_the_pool(monkeypatch, tmp_path):
    from mostik_engine import server

    seen = []

    class Pool:
        def sweep(self, now=None, *, release_unused=False):
            seen.append(release_unused)
            return []

    monkeypatch.setattr(server, "SWEEP_EVERY_S", 0.01)
    monkeypatch.setattr(memory_policy, "memory_pressure_level", lambda: 2)
    engine = Engine(Sink(), pool=Pool(), personal=PersonalGlossary(tmp_path / "g.yaml", import_transcriber=False),
                    polishers={}, ram_bytes=8 * GIB)
    deadline = time.monotonic() + 5
    while not seen and time.monotonic() < deadline:
        time.sleep(0.01)
    engine._stopping.set()
    assert seen and all(seen)


@pytest.mark.skipif(sys.platform != "darwin", reason="уровень даёт ядро macOS")
def test_macos_reports_the_pressure_level():
    assert memory_policy.memory_pressure_level() in (1, 2, 4)


@pytest.mark.skipif(sys.platform != "darwin", reason="песочница macOS")
def test_level_is_readable_under_the_network_ban():
    import subprocess

    from mostik_engine import network_ban

    if not network_ban._works():
        pytest.skip("sandbox-exec недоступен")
    code = "from mostik_engine import memory_policy; print(memory_policy.memory_pressure_level())"
    done = subprocess.run([network_ban.SANDBOX_EXEC, "-p", network_ban.PROFILE, sys.executable, "-c", code],
                          cwd=str(memory_policy.__file__).rsplit("/", 2)[0], capture_output=True, text=True, timeout=30)
    assert done.stdout.strip() in {"1", "2", "4"}, done.stderr
