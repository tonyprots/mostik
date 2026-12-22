"""Журнал патчей манифеста встречи (ARCH-2): движок — единственный писатель `manifest.json`.

Приложение не пишет `manifest.json` само. Свой патч оно дописывает строкой в
`<папка>/.manifest-outbox.jsonl` (под тем же `flock` на `.manifest.lock`) и шлёт
движку команду `manifest_patch`. Движок под замком применяет все ждущие патчи по
порядку строк, записывает манифест и только потом вычёркивает применённые строки.

Формат строки: `{"id": "<uuid>", "patch": {...}, "replace": ["ключ"], "at": "<ISO>"}`.
`replace` — ключи верхнего уровня, которые заменяются целиком, а не сливаются.

Гарантии:

- **не теряется**: строка лежит на диске до того, как приложение что-либо отправит;
  движок не запущен — журнал разберёт следующая команда этой папки или
  `meetings_migrate` при старте;
- **не применяется дважды**: id применённых патчей пишутся в сам манифест
  (`outbox_applied`) той же атомарной записью. Падение между записью манифеста
  и вычёркиванием строк безопасно: при следующем разборе эти id пропускаются;
- **порядок сохраняется**: патчи применяются в порядке строк, свой патч движка —
  после ждущих из журнала.

Здесь только работа с файлом журнала и наложение патчей; запись манифеста и
замок — в `meeting_folder.update_manifest`.
"""
from __future__ import annotations

import json
import logging
import os
import threading
from pathlib import Path
from typing import Any, Callable, Iterable

OUTBOX = ".manifest-outbox.jsonl"
# Ключ манифеста со списком id применённых патчей журнала.
APPLIED_KEY = "outbox_applied"
# Сколько последних id хранить. Журнал вычёркивается после каждого разбора, так что повторно
# встретиться могут только id последнего разбора — их храним все, плюс запас.
APPLIED_KEEP = 256

Merge = Callable[[dict[str, Any], dict[str, Any]], dict[str, Any]]

_log = logging.getLogger(__name__)


def outbox_path(folder: Path) -> Path:
    return Path(folder) / OUTBOX


def has_outbox(folder: Path) -> bool:
    try:
        return outbox_path(folder).stat().st_size > 0
    except OSError:
        return False


def _valid(entry: Any) -> bool:
    return (isinstance(entry, dict) and isinstance(entry.get("id"), str) and entry["id"]
            and isinstance(entry.get("patch"), dict))


def read_entries(folder: Path) -> list[dict[str, Any]]:
    """Строки журнала по порядку. Оборванная при падении строка и мусор пропускаются."""
    try:
        raw = outbox_path(folder).read_bytes()
    except OSError:
        return []
    entries = []
    for line in raw.split(b"\n"):
        if not line.strip():
            continue
        try:
            entry = json.loads(line.decode("utf-8"))
        except (UnicodeDecodeError, ValueError):
            continue
        if _valid(entry):
            entries.append(entry)
    return entries


def applied_ids(manifest: dict[str, Any] | None) -> list[str]:
    value = (manifest or {}).get(APPLIED_KEY)
    return [item for item in value if isinstance(item, str)] if isinstance(value, list) else []


def pending(folder: Path, manifest: dict[str, Any] | None,
            entries: list[dict[str, Any]] | None = None) -> list[dict[str, Any]]:
    """Строки журнала, которых манифест ещё не видел. Повтор id внутри журнала — один раз.

    `entries` — уже прочитанный журнал (чтение без замка читает журнал раньше манифеста).
    """
    seen = set(applied_ids(manifest))
    result = []
    for entry in read_entries(folder) if entries is None else entries:
        if entry["id"] in seen:
            continue
        seen.add(entry["id"])
        result.append(entry)
    return result


def apply_patch(current: dict[str, Any], patch: dict[str, Any], replace: Iterable[str], merge: Merge) -> dict[str, Any]:
    """Слить патч; ключи из `replace` (верхний уровень) заменить целиком."""
    base = dict(current)
    for key in replace or ():
        if isinstance(key, str) and key in patch:
            base.pop(key, None)
    return merge(base, patch)


def overlay(manifest: dict[str, Any], entries: Iterable[dict[str, Any]], merge: Merge) -> dict[str, Any]:
    """Манифест с наложенными ждущими патчами — только для чтения (MCP, CLI, список встреч)."""
    result = manifest
    for entry in entries:
        result = apply_patch(result, entry["patch"], entry.get("replace") or (), merge)
    return result


def remember_applied(manifest: dict[str, Any], ids: Iterable[str]) -> dict[str, Any]:
    new = [item for item in ids if item]
    if not new:
        return manifest
    keep = max(APPLIED_KEEP, len(new))
    merged = [item for item in applied_ids(manifest) if item not in set(new)] + new
    return {**manifest, APPLIED_KEY: merged[-keep:]}


def drop_applied(folder: Path, ids: Iterable[str]) -> None:
    """Вычеркнуть применённые строки (вызывать под замком манифеста). Пустой журнал удаляется.

    Перечитываем файл, а не пишем то, что разбирали: строки, дописанные приложением после разбора,
    остаются. Мусорные строки выбрасываются — их и так никто не применит.
    """
    done = set(ids)
    path = outbox_path(folder)
    try:
        raw = path.read_bytes()
    except OSError:
        return
    keep: list[bytes] = []
    dropped_bad = 0
    for line in raw.split(b"\n"):
        if not line.strip():
            continue
        try:
            entry = json.loads(line.decode("utf-8"))
        except (UnicodeDecodeError, ValueError):
            dropped_bad += 1
            continue
        if not _valid(entry):
            dropped_bad += 1
            continue
        if entry["id"] not in done:
            keep.append(line)
    if dropped_bad:
        _log.warning("manifest outbox: %d unreadable line(s) dropped", dropped_bad)
    try:
        if not keep:
            path.unlink(missing_ok=True)
            return
        tmp = path.with_name(f".{path.name}.{os.getpid()}.{threading.get_ident()}.tmp")
        tmp.write_bytes(b"\n".join(keep) + b"\n")
        tmp.replace(path)
    except OSError as error:
        # Не вычеркнули — не страшно: id уже в манифесте, повторно не применятся.
        _log.warning("manifest outbox: cleanup failed (%s)", error.strerror)


def append(folder: Path, entry: dict[str, Any]) -> None:
    """Дописать строку (для тестов и сторонних писателей на Python; приложение пишет так же из Swift).

    Вызывать под замком манифеста. Оборванная прошлая строка закрывается переводом строки.
    """
    if not _valid(entry):
        raise ValueError("outbox entry needs id and patch")
    path = outbox_path(folder)
    line = json.dumps(entry, ensure_ascii=False).encode("utf-8") + b"\n"
    with open(path, "ab") as handle:
        if handle.tell() > 0:
            with open(path, "rb") as reader:
                reader.seek(-1, os.SEEK_END)
                if reader.read(1) != b"\n":
                    line = b"\n" + line
        handle.write(line)
        handle.flush()
        os.fsync(handle.fileno())
