"""Команда `manifest_patch` (ARCH-2): движок — единственный писатель `manifest.json`.

Приложение сначала дописывает патч в журнал папки (`manifest_outbox.py`), потом шлёт
`manifest_patch {out_dir, patch, replace?, patch_id}`. Движок под замком манифеста
разбирает журнал по порядку и, если патча с этим id там не было (журнал не записался),
накладывает присланный. Ответ — `{ok, manifest}`.

Команды выполняются одним своим потоком по очереди прихода: поток stdin не ждёт замок
манифеста (до двух секунд), а патчи без журнала не обгоняют друг друга.
"""
from __future__ import annotations

import queue
import threading
from pathlib import Path
from typing import Any

from . import crash_report
from . import meeting_folder


class BadPatch(ValueError):
    pass


def parse(command: dict[str, Any]) -> tuple[Path, dict[str, Any], list[str], str | None]:
    out_dir = command.get("out_dir")
    if not isinstance(out_dir, str) or not out_dir:
        raise BadPatch("out_dir — путь папки встречи")
    folder = Path(out_dir).expanduser()
    if not folder.is_dir():
        raise BadPatch("папки встречи нет")
    patch = command.get("patch", {})
    if not isinstance(patch, dict):
        raise BadPatch("patch — объект")
    replace = command.get("replace") or []
    if not isinstance(replace, list) or not all(isinstance(key, str) for key in replace):
        raise BadPatch("replace — список ключей")
    patch_id = command.get("patch_id")
    if patch_id is not None and (not isinstance(patch_id, str) or not patch_id):
        raise BadPatch("patch_id — строка")
    return folder, patch, replace, patch_id


def apply(command: dict[str, Any]) -> dict[str, Any]:
    folder, patch, replace, patch_id = parse(command)
    return meeting_folder.update_manifest(folder, patch, replace=replace, patch_id=patch_id)


class ManifestWriter:
    """Очередь `manifest_patch` с одним потоком. `reply(id, **fields)`, `error(code, message, command_id=)`."""

    def __init__(self, engine: Any) -> None:
        self._engine = engine
        self._queue: queue.Queue[dict[str, Any]] = queue.Queue()
        self._thread: threading.Thread | None = None
        self._lock = threading.Lock()

    def submit(self, command: dict[str, Any]) -> None:
        try:
            parse(command)
        except BadPatch as error:
            self._engine.error("bad_request", str(error), command_id=command.get("id"))
            return
        with self._lock:
            if self._thread is None:
                self._thread = threading.Thread(target=self._run, name="mostik-manifest", daemon=True)
                self._thread.start()
        self._queue.put(command)

    def _run(self) -> None:
        while True:
            command = self._queue.get()
            command_id = command.get("id")

            def job(command: dict[str, Any] = command, command_id: Any = command_id) -> None:
                try:
                    manifest = apply(command)
                except BadPatch as error:  # папку убрали, пока команда ждала
                    self._engine.error("bad_request", str(error), command_id=command_id)
                    return
                self._engine.reply(command_id, manifest=manifest)

            crash_report.answered(self._engine, command_id, job)()

