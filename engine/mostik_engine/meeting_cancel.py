"""Отмена расшифровки встречи (ARCH-4): токен полосы встреч и остановка процесса transcriber.

Полоса встреч одна и работает в своём потоке, поэтому токен текущей встречи — поток-локальный:
`run_track` берёт его через `current()` и не меняет свою сигнатуру. Команда `meeting_cancel`
зовёт `cancel()` из потока stdin: процесс transcriber получает SIGTERM всей группе, через
`KILL_AFTER_S` — SIGKILL. Встреча завершается ошибкой с кодом `cancelled`.
"""
from __future__ import annotations

import os
import signal
import subprocess
import threading
from typing import Any

CANCELLED = "cancelled"
KILL_AFTER_S = 5.0

_local = threading.local()


class MeetingCancelled(RuntimeError):
    """Расшифровку отменили; `code` уходит в событие `error` и в манифест."""

    code = CANCELLED

    def __init__(self, message: str = "расшифровка встречи отменена") -> None:
        super().__init__(message)


class CancelToken:
    """Флаг отмены и процесс, который нужно остановить. Потокобезопасен."""

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._event = threading.Event()
        self._process: subprocess.Popen | None = None

    @property
    def cancelled(self) -> bool:
        return self._event.is_set()

    def attach(self, process: subprocess.Popen) -> None:
        """Процесс текущей дорожки. Отмена уже пришла — останавливаем сразу."""
        with self._lock:
            self._process = process
        if self.cancelled:
            _stop(process)

    def detach(self) -> None:
        with self._lock:
            self._process = None

    def cancel(self) -> None:
        self._event.set()
        with self._lock:
            process = self._process
        if process is not None:
            _stop(process)

    def check(self) -> None:
        if self.cancelled:
            raise MeetingCancelled()


def _stop(process: Any) -> None:
    """SIGTERM группе процесса (у transcriber свои дети: ffmpeg, fluidaudiocli), потом SIGKILL."""
    if process.poll() is not None:
        return
    _signal(process, signal.SIGTERM)

    def finish() -> None:
        try:
            process.wait(timeout=KILL_AFTER_S)
        except subprocess.TimeoutExpired:
            pass
        # SIGKILL группе — и когда лидер уже вышел: внук (ffmpeg, fluidaudiocli) мог перехватить SIGTERM
        # и держать унаследованный stdout transcriber, тогда `run_track` ждал бы EOF без конца.
        # Пустая группа даёт ESRCH — его глотает `_signal`.
        _signal(process, signal.SIGKILL)

    threading.Thread(target=finish, name="mostik-meeting-kill", daemon=True).start()


def _signal(process: Any, sig: int) -> None:
    try:
        os.killpg(process.pid, sig)
    except (ProcessLookupError, PermissionError, OSError):
        try:
            process.send_signal(sig)
        except (ProcessLookupError, OSError):
            pass


def current() -> CancelToken | None:
    return getattr(_local, "token", None)


def bind(token: CancelToken | None) -> None:
    """Токен для текущего потока (полоса встреч); None — снять."""
    _local.token = token
