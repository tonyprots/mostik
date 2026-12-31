"""Курьер: единственный процесс движка, которому доступна сеть (`network_ban.py`).

Сам движок запущен под запретом сети. Сюда он передаёт по каналу два вида заданий:

- `claude`/`codex` — только найденная на этом Mac программа и только командой, которую строит
  `polish.ClaudeCliBackend`; произвольную команду, адрес или окружение передать нельзя;
- загрузка моделей по кнопке — только ключи из манифеста, проверка сумм та же (`model_store.Downloader`).

Звука здесь нет ни в каком виде: ни заданий с ним, ни путей к нему. Включён «Ничего не отправлять» —
`claude`/`codex` не запускаются, что бы ни попросил движок. Движок закрылся или упал — канал закрыт, курьер
гасит своих детей и выходит.

Канал — строки JSON: запрос `{"n", "op", …}`, ответ `{"n", "ok", …}`, ход загрузки `{"n", "progress"}`.
"""
from __future__ import annotations

import base64
import itertools
import json
import os
import queue
import subprocess
import sys
import tempfile
import threading
from typing import Any, BinaryIO, Callable

GONE = "курьер движка не отвечает — перезапустите Mostik"
REFUSED = "курьер отклонил команду"


def _b64(data: bytes) -> str:
    return base64.b64encode(data).decode("ascii")


# --- процесс курьера ------------------------------------------------------------------------------


def allowed_command(command: Any) -> bool:
    """Та ли это команда, которую строит `ClaudeCliBackend`, и та ли программа: собираем её заново и сравниваем."""
    from .polish import ClaudeCliBackend, find_claude, find_codex, is_codex

    if not isinstance(command, list) or not command or not all(isinstance(part, str) for part in command):
        return False
    path = command[0]
    if path not in {found for found in (find_claude(), find_codex()) if found}:
        return False
    if is_codex(path):
        return command == ClaudeCliBackend().invocation(path, "", "")[0]
    if command[1:] == ["auth", "status"]:
        return True
    try:
        model = command[command.index("--model") + 1]
        system = command[command.index("--system-prompt") + 1]
    except (ValueError, IndexError):
        return False
    if model.startswith("-"):
        return False
    backend = ClaudeCliBackend(model=model)
    return command in (backend.command(path, system), backend.command(path, system, stream=True))


class Server:
    def __init__(self, source: BinaryIO, sink: BinaryIO) -> None:
        self.source, self.sink = source, sink
        self._lock = threading.Lock()
        self._processes: dict[int, tuple[subprocess.Popen, tempfile.TemporaryDirectory]] = {}
        self._downloader: Any = None

    def send(self, **payload: Any) -> None:
        line = json.dumps(payload, ensure_ascii=False).encode("utf-8") + b"\n"
        with self._lock:
            try:
                self.sink.write(line)
                self.sink.flush()
            except (OSError, ValueError):
                pass  # движка уже нет; чтение канала сейчас кончится

    def run(self) -> None:
        try:
            for line in self.source:
                try:
                    request = json.loads(line)
                    number, op = int(request["n"]), request["op"]
                except (ValueError, KeyError, TypeError):
                    continue
                # Свой поток на задание: ответ модели идёт секунды, а отмена должна пройти сразу.
                threading.Thread(target=self._serve, args=(number, op, request), daemon=True).start()
        finally:
            self.close()

    def _serve(self, number: int, op: str, request: dict) -> None:
        handler = {"probe": self.probe, "spawn": self.spawn, "talk": self.talk, "poll": self.poll,
                   "drop": self.drop, "download": self.download, "download_cancel": self.download_cancel}.get(op)
        try:
            if handler is None:
                raise PermissionError(REFUSED)
            self.send(n=number, ok=True, **(handler(number, request) or {}))
        except Exception as error:  # noqa: BLE001 — одно задание не роняет курьера
            self.send(n=number, ok=False, kind=type(error).__name__, code=getattr(error, "code", None)
                      if isinstance(getattr(error, "code", None), str) else None, message=str(error))

    # Задания

    def probe(self, _number: int, request: dict) -> dict:
        from . import polish

        endpoint = polish.api_endpoint(polish.ClaudeCliBackend.environment(), request.get("codex") is True)
        return {"up": polish._connects(*endpoint, polish.PROBE_TIMEOUT_S)}

    def spawn(self, _number: int, request: dict) -> dict:
        from . import polish, privacy

        command = request.get("command")
        if privacy.nothing_leaves():
            raise PermissionError(privacy.NOTHING_LEAVES)
        if not allowed_command(command):
            raise PermissionError(REFUSED)
        cwd = tempfile.TemporaryDirectory(prefix="mostik-polish-")
        try:
            process = subprocess.Popen(command, cwd=cwd.name, env=polish.ClaudeCliBackend.environment(),
                                       stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                       start_new_session=True)
        except OSError:
            cwd.cleanup()
            raise
        with self._lock:
            self._processes[process.pid] = (process, cwd)
        return {"pid": process.pid}

    def _process(self, request: dict) -> subprocess.Popen:
        with self._lock:
            entry = self._processes.get(request.get("pid"))
        if entry is None:
            raise ProcessLookupError("нет такого процесса")
        return entry[0]

    def talk(self, _number: int, request: dict) -> dict:
        from . import privacy

        process = self._process(request)
        # Процесс поднимают до конца фразы: выключатель могли включить уже после `spawn`, а текст уходит здесь.
        if request.get("input") and privacy.nothing_leaves():
            raise PermissionError(privacy.NOTHING_LEAVES)
        out, err = process.communicate(base64.b64decode(request.get("input") or ""))
        return {"out": _b64(out), "err": _b64(err), "code": process.returncode}

    def poll(self, _number: int, request: dict) -> dict:
        return {"code": self._process(request).poll()}

    def drop(self, _number: int, request: dict) -> dict:
        with self._lock:
            entry = self._processes.pop(request.get("pid"), None)
        if entry is not None:
            self._end(*entry)
        return {}

    @staticmethod
    def _end(process: subprocess.Popen, cwd: tempfile.TemporaryDirectory) -> None:
        from .polish import _kill_group

        _kill_group(process.pid)
        try:
            process.wait(timeout=2)
        except subprocess.TimeoutExpired:
            pass
        for pipe in (process.stdin, process.stdout, process.stderr):
            try:
                pipe.close()
            except (OSError, ValueError):
                pass
        cwd.cleanup()

    def download(self, number: int, request: dict) -> dict:
        from . import model_store, privacy

        base_url = request.get("base_url")
        if base_url is not None and not privacy.dev_overrides_allowed():
            base_url = None  # в выпуске адрес один — huggingface.co
        downloader = model_store.Downloader(base_url=base_url)
        self._downloader = downloader
        try:
            return {"installed": downloader.download(
                [str(key) for key in request.get("keys") or []],
                lambda event: self.send(n=number, progress=event))}
        finally:
            self._downloader = None

    def download_cancel(self, _number: int, _request: dict) -> dict:
        downloader = self._downloader
        if downloader is not None:
            downloader.cancel()
        return {}

    def close(self) -> None:
        with self._lock:
            entries = list(self._processes.values())
            self._processes.clear()
        for entry in entries:
            self._end(*entry)


# --- сторона движка -------------------------------------------------------------------------------


class Client:
    """Задания курьеру из движка; потокобезопасен."""

    def __init__(self, source: BinaryIO, sink: BinaryIO) -> None:
        self._source, self._sink = source, sink
        self._lock = threading.Lock()
        self._numbers = itertools.count(1)
        self._waiting: dict[int, queue.SimpleQueue] = {}
        self._gone = False
        threading.Thread(target=self._read, name="mostik-courier", daemon=True).start()

    def _read(self) -> None:
        try:
            for line in self._source:
                try:
                    reply = json.loads(line)
                    waiting = self._waiting.get(reply["n"])
                except (ValueError, KeyError, TypeError):
                    continue
                if waiting is not None:
                    waiting.put(reply)
        except (OSError, ValueError):
            pass
        with self._lock:
            self._gone = True
            waiting = list(self._waiting.values())
        for one in waiting:
            one.put(None)

    def request(self, op: str, timeout: float | None = None, progress: Callable[[dict], None] | None = None,
                **fields: Any) -> dict:
        """Ответ курьера; срок вышел — `TimeoutExpired`, курьера нет — `BrokenPipeError`, отказ — `Failure`."""
        inbox: queue.SimpleQueue = queue.SimpleQueue()
        with self._lock:
            if self._gone:
                raise BrokenPipeError(GONE)
            number = next(self._numbers)
            self._waiting[number] = inbox
            try:
                self._sink.write(json.dumps({"n": number, "op": op, **fields}, ensure_ascii=False).encode("utf-8") + b"\n")
                self._sink.flush()
            except (OSError, ValueError) as error:
                self._waiting.pop(number, None)
                raise BrokenPipeError(GONE) from error
        try:
            while True:
                try:
                    reply = inbox.get(timeout=timeout)
                except queue.Empty:
                    raise subprocess.TimeoutExpired(op, timeout or 0) from None
                if reply is None:
                    raise BrokenPipeError(GONE)
                if "progress" in reply:
                    if progress is not None:
                        progress(reply["progress"])
                    continue
                if not reply.get("ok"):
                    raise Failure(reply.get("message") or REFUSED, reply.get("code"), reply.get("kind"))
                return reply
        finally:
            with self._lock:
                self._waiting.pop(number, None)

    def reachable(self, codex: bool, timeout: float) -> bool:
        try:
            return self.request("probe", timeout=timeout + 1.0, codex=codex).get("up") is True
        except (OSError, subprocess.TimeoutExpired):
            return False

    def popen(self, command: list[str]) -> "RemoteProcess":
        return RemoteProcess(self, command, self.request("spawn", timeout=10.0, command=command)["pid"])

    def download(self, keys: list[str], progress: Callable[[dict], None], base_url: str | None = None) -> list[str]:
        from .model_store import ModelDownloadError

        try:
            return self.request("download", keys=keys, base_url=base_url, progress=progress)["installed"]
        except Failure as error:
            if error.code:
                raise ModelDownloadError(error.code, str(error)) from error
            raise

    def cancel_download(self) -> None:
        self.request("download_cancel", timeout=5.0)


class Failure(OSError):
    """Задание не выполнено. `OSError` — чтобы вызывающий код видел то же, что при незапустившемся процессе."""

    def __init__(self, message: str, code: str | None = None, kind: str | None = None) -> None:
        super().__init__(message)
        self.code, self.kind = code, kind


class RemoteDownloader:
    """`model_store.Downloader` в объёме, нужном серверу: качает курьер."""

    def __init__(self, client: Client, base_url: str | None = None) -> None:
        self._client, self._base_url = client, base_url

    def download(self, keys: Any, progress: Callable[[dict], None]) -> list[str]:
        return self._client.download(list(keys), progress, self._base_url)

    def cancel(self) -> None:
        try:
            self._client.cancel_download()
        except (OSError, subprocess.TimeoutExpired):
            pass


class RemoteProcess:
    """`subprocess.Popen` в объёме, нужном `polish.py`. pid настоящий: группу движок убивает сам, как и раньше."""

    stdin = stdout = stderr = None

    def __init__(self, client: Client, command: list[str], pid: int) -> None:
        self._client, self.args, self.pid = client, command, pid
        self.returncode: int | None = None
        self._talked = self._dropped = False

    def poll(self) -> int | None:
        if self.returncode is None and not self._dropped:
            try:
                self.returncode = self._client.request("poll", timeout=2.0, pid=self.pid)["code"]
            except (OSError, subprocess.TimeoutExpired):
                self.returncode = -1  # курьера нет — процесса тоже: вызывающий пойдёт обычным путём
        return self.returncode

    def communicate(self, input: bytes | None = None, timeout: float | None = None) -> tuple[bytes, bytes]:  # noqa: A002
        if self._talked:
            self.close()  # срок вышел, процесс уже убит: остаток вывода не нужен
            return b"", b""
        self._talked = True
        reply = self._client.request("talk", timeout=timeout, pid=self.pid, input=_b64(input or b""))
        self.returncode = reply["code"]
        return base64.b64decode(reply["out"]), base64.b64decode(reply["err"])

    def wait(self, timeout: float | None = None) -> int | None:
        """Конец работы с процессом: курьер добивает группу и убирает временную папку."""
        self.close()
        return self.returncode

    def close(self) -> None:
        if self._dropped:
            return
        self._dropped = True
        try:
            self._client.request("drop", timeout=3.0, pid=self.pid)
        except (OSError, subprocess.TimeoutExpired):
            pass


def main() -> int:
    from .network_ban import COURIER_ENV

    os.environ.pop(COURIER_ENV, None)
    # Свои каналы — только протоколу: случайный print не должен попасть в него, а дети — их унаследовать.
    source, sink = os.fdopen(os.dup(0), "rb"), os.fdopen(os.dup(1), "wb")
    null = os.open(os.devnull, os.O_RDONLY)
    os.dup2(null, 0)
    os.dup2(2, 1)
    sys.stdout = sys.stderr
    Server(source, sink).run()
    return 0


if __name__ == "__main__":
    sys.exit(main())
