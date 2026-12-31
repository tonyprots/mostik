"""Запрет сети движку средствами macOS.

Распознавание, проверяющая модель, локальная LLM и расшифровка встреч и так никуда не ходят, но раньше это
было обещанием кода. Теперь движок сразу после запуска перезапускает сам себя (`exec`, тот же pid и те же
каналы приложения) под `sandbox-exec` с профилем `(deny network*)`: система отказывает в соединении ему и
всем его детям, что бы ни стояло в коде, библиотеке или модели.

Два дела без сети не сделать: скачать модель по кнопке и отправить текст в Claude/Codex с согласия
пользователя. Их выполняет отдельный маленький процесс — курьер (`courier.py`), поднятый до запрета. Он не
загружает моделей и не получает звука, а выполняет только эти два вида заданий.

Сработал ли запрет, проверяется попыткой соединения, а не тем, что мы его просили: приложение пишет о
запрете в «Приватности» только по этому ответу (`hello.network_blocked`). Если `sandbox-exec` нет или он не
сработал, движок работает как раньше, без запрета, и так и отвечает.
"""
from __future__ import annotations

import errno
import os
import socket
import subprocess
import sys
from typing import Any

SANDBOX_EXEC = "/usr/bin/sandbox-exec"
PROFILE = "(version 1)(allow default)(deny network*)"
# Дескрипторы каналов курьера: «чтение,запись». Ставит только сам движок перед `exec`; приложение переменную снимает.
COURIER_ENV = "MOSTIK_COURIER"

_active = False
_courier: Any = None


def _log(message: str) -> None:
    print(f"[mostik-engine] {message}", file=sys.stderr, flush=True)


def active() -> bool:
    """Запрет действует: проверен попыткой соединения при запуске."""
    return _active


def courier() -> Any:
    """Клиент курьера; None — запрета нет, сеть доступна напрямую (тесты, Linux, сбой песочницы)."""
    return _courier


def blocked() -> bool:
    """Отказывает ли система в соединении. Закрытый порт этой машины: без запрета — ECONNREFUSED, с ним — EPERM."""
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as probe:
            probe.settimeout(1.0)
            code = probe.connect_ex(("127.0.0.1", 9))
    except PermissionError:
        return True
    except OSError:
        return False
    return code in (errno.EPERM, errno.EACCES)


def _works() -> bool:
    """Запускается ли вообще `sandbox-exec` с нашим профилем: после `exec` отступать уже некуда."""
    if not os.access(SANDBOX_EXEC, os.X_OK):
        return False
    try:
        return subprocess.run([SANDBOX_EXEC, "-p", PROFILE, "/usr/bin/true"], timeout=5, stdin=subprocess.DEVNULL,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0
    except (OSError, subprocess.SubprocessError):
        return False


def enter() -> None:
    """Из `__main__`, до импорта сервера: первый проход перезапускает процесс, второй подключает курьера."""
    global _active, _courier
    raw = os.environ.pop(COURIER_ENV, None)
    if sys.platform != "darwin":
        return
    if raw is None:
        _reexec()
        # Сюда попадаем, только если перезапуск не удался. Под чужим запретом песочница не вкладывается.
        _active = blocked()
        if not _active:
            _log("запрет сети не включился: sandbox-exec недоступен")
        return
    _active = blocked()
    if not _active:
        _log("запрет сети не подтвердился")
        return
    try:
        read_fd, write_fd = (int(part) for part in raw.split(","))
        os.set_inheritable(read_fd, False)
        os.set_inheritable(write_fd, False)
        from .courier import Client

        _courier = Client(os.fdopen(read_fd, "rb"), os.fdopen(write_fd, "wb"))
    except (ValueError, OSError) as error:
        _log(f"курьер не подключился: {type(error).__name__}")


def _reexec() -> None:
    from . import isolation

    if not _works():
        return
    process = None
    try:
        process = subprocess.Popen(isolation.module_command(sys.executable, "mostik_engine.courier"),
                                   stdin=subprocess.PIPE, stdout=subprocess.PIPE, start_new_session=True)
        read_fd, write_fd = process.stdout.fileno(), process.stdin.fileno()
        os.set_inheritable(read_fd, True)
        os.set_inheritable(write_fd, True)
        sys.stdout.flush()
        sys.stderr.flush()
        os.execve(SANDBOX_EXEC, [SANDBOX_EXEC, "-p", PROFILE, sys.executable, *sys.orig_argv[1:]],
                  {**os.environ, COURIER_ENV: f"{read_fd},{write_fd}"})
    except OSError as error:
        _log(f"запрет сети: перезапуск не удался ({type(error).__name__})")
        if process is not None:
            process.kill()
            process.wait()
