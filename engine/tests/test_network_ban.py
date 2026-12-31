"""Запрет сети движку (`network_ban.py`) и курьер (`courier.py`).

Песочница есть только на macOS: там тест поднимает настоящий процесс и проверяет, что сеть закрыта ему и
его детям, а курьеру — нет. Протокол курьера проверяется на любой системе с поддельным `claude`."""
from __future__ import annotations

import json
import os
import subprocess
import sys
import threading
import time
from pathlib import Path

import pytest

from mostik_engine import courier as C
from mostik_engine import fluid_offline, isolation, model_store, network_ban, privacy
from mostik_engine import polish as P

ENGINE = Path(__file__).resolve().parents[1]
macos = pytest.mark.skipif(sys.platform != "darwin", reason="sandbox-exec есть только на macOS")

FAKE_CLAUDE = """#!/bin/sh
if [ "$1" = auth ]; then echo '{"loggedIn": true}'; exit 0; fi
if [ "$1" = exec ]; then cat; exit 0; fi
body=$(cat)
case "$body" in
  *sleep*) sleep 30 ;;
  *fail*) echo boom >&2; exit 3 ;;
esac
printf '%s|%s' "$body" "$PWD"
"""


@pytest.fixture
def claude(tmp_path, monkeypatch):
    path = tmp_path / "bin" / "claude"
    path.parent.mkdir()
    path.write_text(FAKE_CLAUDE)
    path.chmod(0o755)
    monkeypatch.setattr(P, "find_claude", lambda *a: str(path))
    monkeypatch.setattr(P, "find_codex", lambda *a: None)
    return str(path)


@pytest.fixture
def client(monkeypatch):
    """Курьер в потоке, на настоящих каналах; движок считает его своим."""
    to_read, to_write = os.pipe()
    from_read, from_write = os.pipe()
    server = C.Server(os.fdopen(to_read, "rb"), os.fdopen(from_write, "wb"))
    thread = threading.Thread(target=server.run, daemon=True)
    thread.start()
    one = C.Client(os.fdopen(from_read, "rb"), os.fdopen(to_write, "wb"))
    one.server, one.thread = server, thread
    monkeypatch.setattr(network_ban, "_courier", one)
    yield one
    try:
        one._sink.close()
    except OSError:
        pass
    thread.join(5)


def test_courier_runs_only_the_commands_polish_builds(claude):
    backend = P.ClaudeCliBackend(model="haiku")
    assert C.allowed_command(backend.command(claude, "система"))
    assert C.allowed_command(backend.command(claude, "система", stream=True))
    assert C.allowed_command([claude, "auth", "status"])
    good = backend.command(claude, "система")
    for bad in ([], None, "claude", ["/bin/sh", "-c", "id"], [claude], [claude, "auth", "logout"],
                [claude, "-p", "--dangerously-skip-permissions"], good + ["--mcp-config", "/x"],
                [part.replace("--strict-mcp-config", "--continue") for part in good],
                ["/tmp/claude", *good[1:]], [claude, *good[1:], 1]):
        assert not C.allowed_command(bad), bad
    assert not C.allowed_command(P.ClaudeCliBackend(model="--mcp-config=/x").command(claude, "система"))


def test_courier_accepts_codex(tmp_path, monkeypatch):
    codex = str(tmp_path / "codex")
    monkeypatch.setattr(P, "find_claude", lambda *a: None)
    monkeypatch.setattr(P, "find_codex", lambda *a: codex)
    command, _ = P.ClaudeCliBackend().invocation(codex, "система", "текст")
    assert C.allowed_command(command)
    assert not C.allowed_command([part.replace("read-only", "danger-full-access") for part in command])


def test_polish_goes_through_the_courier(claude, client, monkeypatch):
    real = subprocess.Popen
    owners: list[str] = []
    monkeypatch.setattr(C.subprocess, "Popen", lambda *a, **k: owners.append(threading.current_thread().name) or real(*a, **k))
    out = P.ClaudeCliBackend().complete("система", "привет", 10)
    text, _, cwd = out.partition("|")
    assert text == "привет" and "mostik-polish-" in cwd
    assert owners and all(name != threading.current_thread().name for name in owners), "процесс поднимает не движок"
    assert P.ClaudeCliBackend().logged_in(claude) is True
    assert client.server._processes == {}, "за каждым вызовом курьер прибрался"


def test_courier_keeps_exit_code_and_timeout(claude, client):
    with pytest.raises(P.PolishError) as failed:
        P.ClaudeCliBackend().complete("система", "fail", 10)
    assert "3" in str(failed.value) and "boom" in str(failed.value)
    started = time.monotonic()
    with pytest.raises(P.PolishTimeout):
        P.ClaudeCliBackend().complete("система", "sleep", 0.5)
    assert time.monotonic() - started < 5
    assert client.server._processes == {}


def test_insert_now_kills_the_call_at_the_courier(claude, client):
    token = P.CancelToken()
    threading.Timer(0.5, token.cancel).start()
    started = time.monotonic()
    with token.scope(), pytest.raises(P.PolishError) as error:
        P.ClaudeCliBackend().complete("система", "sleep", 20)
    assert error.value.status == "skipped" and time.monotonic() - started < 5


def test_courier_refuses_when_nothing_leaves(claude, client, mostik_home):
    mostik_home.mkdir(parents=True, exist_ok=True)
    (mostik_home / "settings.json").write_text(json.dumps({"sendNothing": True}))
    with pytest.raises(P.PolishUnavailable) as error:
        P.ClaudeCliBackend().complete("система", "привет", 10)
    assert "Ничего не отправлять" in str(error.value)
    assert privacy.refusal({"cmd": "polish", "backend": "claude", "consent": True}) == privacy.NOTHING_LEAVES
    assert privacy.refusal({"cmd": "polish", "backend": "mlx"}) is None


@pytest.mark.parametrize("through_courier", [True, False])
@pytest.mark.parametrize("paused", [False, True])
def test_switch_turned_on_mid_dictation_stops_the_text(claude, client, mostik_home, monkeypatch, through_courier, paused):
    """`claude` поднят в начале фразы, «Ничего не отправлять» включили до её конца: текст к нему не попадает."""
    if not through_courier:
        monkeypatch.setattr(network_ban, "_courier", None)
    monkeypatch.setattr(P.ClaudeCliBackend, "require_network", lambda *a: None)
    got = Path(claude).with_name("got")
    Path(claude).write_text(f"#!/bin/sh\ncat >> '{got}'\n")
    stream = P.ClaudeStream(P.ClaudeCliBackend(), P.PolishRequest(text="", language="ru"), claude)
    assert stream._spawned.wait(5) and stream._process is not None
    if paused:
        mostik_home.mkdir(parents=True, exist_ok=True)
        (mostik_home / "settings.json").write_text(json.dumps({"sendNothing": True}))
    process = stream._process
    outcome = stream.finish("завтра созвонимся по проекту", timeout=5)
    assert not outcome.polished
    assert ("созвонимся" in (got.read_text() if got.exists() else "")) is not paused
    if paused:
        assert "Ничего не отправлять" in (outcome.detail or "")
        if through_courier:
            with pytest.raises(OSError):
                C.RemoteProcess(client, [claude], process.pid).communicate(b"text", timeout=5)


def test_courier_gone_is_an_error_not_a_hang(claude, client):
    client._sink.close()
    client.thread.join(5)
    client.server.sink.close()
    with pytest.raises(P.PolishUnavailable):
        P.ClaudeCliBackend().complete("система", "привет", 10)


def test_engine_exit_kills_what_the_courier_started(claude, client):
    process = client.popen(P.ClaudeCliBackend().command(claude, "система"))
    client._sink.close()
    client.thread.join(5)
    with pytest.raises(OSError):
        os.kill(process.pid, 0)


def test_model_download_through_the_courier(client, monkeypatch):
    class Fake:
        def __init__(self, base_url=None):
            assert base_url is None, "в выпуске адрес из команды не действует"

        def download(self, keys, progress):
            if keys == ["нет"]:
                raise model_store.ModelDownloadError("checksum", "файл повреждён")
            progress({"key": keys[0], "done": 1, "total": 2})
            return keys

    monkeypatch.setattr(model_store, "Downloader", Fake)
    monkeypatch.setattr(privacy, "dev_overrides_allowed", lambda: False)
    remote = C.RemoteDownloader(client, "http://127.0.0.1:1")
    seen: list[dict] = []
    assert remote.download(["vad"], seen.append) == ["vad"]
    assert seen == [{"key": "vad", "done": 1, "total": 2}]
    with pytest.raises(model_store.ModelDownloadError) as error:
        remote.download(["нет"], seen.append)
    assert error.value.code == "checksum" and "повреждён" in str(error.value)
    remote.cancel()


def test_no_nested_sandbox(monkeypatch):
    monkeypatch.setattr(network_ban, "_active", True)
    assert fluid_offline.no_network_prefix() == []


def test_entry_point_bans_network_before_server_import():
    source = (ENGINE / "mostik_engine" / "__main__.py").read_text(encoding="utf-8")
    assert source.index("scrub_dev_overrides(os.environ)") < source.index("network_ban.enter()") \
        < source.index("from .server import main")


def test_stale_courier_variable_does_not_reach_children(monkeypatch):
    monkeypatch.setenv(network_ban.COURIER_ENV, "0,1")
    monkeypatch.setattr(sys, "platform", "linux")
    network_ban.enter()
    assert network_ban.COURIER_ENV not in os.environ


_PROBE = """
import json, os, subprocess, sys
from mostik_engine import network_ban, polish
network_ban.enter()
import socket
child = subprocess.run([sys.executable, "-c",
    "import socket; s = socket.socket(); print(s.connect_ex(('127.0.0.1', 9)))"], capture_output=True, text=True)
from mostik_engine import meeting_questions
polish.api_endpoint = None  # адрес выбирает курьер, не движок
a, b = socket.socketpair(); a.send(b"x")
print(json.dumps({"active": network_ban.active(), "courier": network_ban.courier() is not None,
                  "child": child.stdout.strip(), "pid": os.getpid(), "pair": b.recv(1).decode(),
                  "memory": meeting_questions._rss_kb([os.getpid()]),
                  "reachable": network_ban.courier().reachable(False, 1.0),
                  "env": network_ban.COURIER_ENV in os.environ, "argv": sys.argv[1:]}))
"""


@macos
def test_engine_and_children_have_no_network_but_the_courier_has(tmp_path):
    """Настоящий запуск: `exec` сохраняет pid, движку и его детям сеть закрыта, курьеру открыта."""
    import errno
    import socket

    with socket.socket() as listener:
        listener.bind(("127.0.0.1", 0))
        listener.listen()
        env = {**os.environ, "PYTHONPATH": str(ENGINE), "MOSTIK_HOME": str(tmp_path / "home"),
               "ANTHROPIC_BASE_URL": f"http://127.0.0.1:{listener.getsockname()[1]}"}
        for key in ("HTTPS_PROXY", "https_proxy", "ALL_PROXY", "all_proxy"):
            env.pop(key, None)
        process = subprocess.Popen([sys.executable, "-c", _PROBE, "довод"], stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, env=env)
        out, err = process.communicate(timeout=60)
    assert process.returncode == 0, err.decode()
    seen = json.loads(out)
    assert seen["active"] and seen["courier"] and seen["reachable"], seen
    assert seen["child"] == str(errno.EPERM), "дети движка тоже без сети"
    assert seen["pid"] == process.pid, "приложение следит за процессом по pid"
    assert seen["pair"] == "x" and seen["memory"] and not seen["env"] and seen["argv"] == ["довод"]


@macos
def test_courier_process_exits_with_the_engine():
    process = subprocess.Popen(isolation.module_command(sys.executable, "mostik_engine.courier", ENGINE),
                               stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    process.stdin.close()
    assert process.wait(timeout=30) == 0
