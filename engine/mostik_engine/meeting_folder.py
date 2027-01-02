"""Папка встречи как контракт (M10): `manifest.json`, `meeting.md`, `transcript.json`, `notes.md`.

Описание для людей и агентов — `docs/meeting-folder.md`, схемы — `docs/schemas/`.
Этот модуль — единственное место, где пишется `manifest.json` (ARCH-2: движок —
единственный писатель), и место, где движок пишет `meeting.md`. Приложение (Swift)
свои поля в манифест не пишет: оно дописывает патч в журнал `.manifest-outbox.jsonl`
и шлёт команду `manifest_patch`; журнал разбирает `update_manifest` под замком
(`manifest_outbox.py`). Чтение (`read_manifest`) накладывает ещё не разобранные
патчи журнала, так что MCP, CLI и список встреч видят их сразу.

Правила, на которые опираются чужие модули (MCP, CLI, хуки):

- встреча чувствительная, если `manifest.sensitive` истинно ИЛИ в YAML-шапке
  `meeting.md` стоит `sensitive: true` (`is_sensitive`). Такую встречу не
  получают хуки, рецепты, брифы и MCP;
- `meeting.md` генерируется. Правку человека (кроме строки `sensitive:`)
  перед перегенерацией сохраняем рядом как `meeting.edited-<время>.md`;
- старые папки без манифеста получают его при миграции; существующие файлы
  миграция не переписывает и не удаляет — только добавляет недостающие;
- `version` манифеста — версия схемы. Миграции только вперёд (`MIGRATIONS`,
  `upgrade_manifest`), при чтении; манифест новее этой сборки (откат на старую
  версию Mostik) читается как есть, его версия и незнакомые ключи при записи
  сохраняются (`deep_merge`, `max` версий). Поле не удаляется в той же версии,
  где появилось его замещение.
"""
from __future__ import annotations

import contextlib
import datetime as _dt
import fcntl
import hashlib
import json
import logging
import os
import threading
import re
import time
from pathlib import Path
from typing import Any, Callable, Iterable

from . import languages
from . import manifest_outbox

SCHEMA = "mostik.meeting"
# 2 — статус расшифровки `cancelled` вместо `failed` + `code: cancelled` (миграция при чтении).
VERSION = 2
TRANSCRIPT_SCHEMA = "mostik.transcript"

MANIFEST = "manifest.json"
# ARCH-2: межпроцессный замок чтения-слияния-записи манифеста. То же имя у приложения
# (`MeetingFolder.lockName`): flock на этом файле держат оба процесса. Файл служебный и скрытый —
# сканеры встреч, архив и экспорт его не берут.
MANIFEST_LOCK_FILE = ".manifest.lock"
MANIFEST_LOCK_WAIT = 2.0  # секунды; дольше чужой процесс манифест не держит — пишем без замка
MEETING_MD = "meeting.md"
NOTES_MD = "notes.md"
TRANSCRIPT_JSON = "transcript.json"
TRANSCRIPT_MD = "transcript.md"
SUMMARY_MD = "summary.md"
NOTES_JSON = "notes.json"

RECORDING_STATES = ("recording", "complete", "recovered", "incomplete")
TRANSCRIPT_STATES = ("pending", "processing", "done", "failed", "cancelled", "missing")
CANCELLED = "cancelled"
# REC-8: после расшифровки дорожки могут лежать как `.flac` или `.caf` (`audio_store`).
AUDIO_RE = re.compile(r"^(mic|system)(\.\d+)?\.(wav|flac|caf)$")
SENSITIVE_LINE = re.compile(r"^sensitive:\s*(true|false|yes|no|on|off)\s*$", re.I | re.M)
DECISION_RE = re.compile(
    r"^\s*(решил[иа]?|решено|договорил[ии]сь|согласовал[иа]?|утвердил[иа]?|приняли решение|"
    r"decided|agreed|approved|we will go with)\b",
    re.I,
)
GROUP_LABEL = {"ru": "группа", "en": "group"}


# --- время -----------------------------------------------------------------------

def now_iso() -> str:
    return _dt.datetime.now().astimezone().isoformat(timespec="seconds")


def folder_date(folder: Path) -> _dt.datetime | None:
    """Начало встречи из имени папки `yyyy-MM-dd-HHmmss` (старое — `yyyy-MM-dd-HHmm`, бывает суффикс `-2`)."""
    match = re.fullmatch(r"(\d{4}-\d{2}-\d{2})-(\d{6}|\d{4})(?:-\d+)?", Path(folder).name)
    if not match:
        return None
    pattern = "%Y-%m-%d-%H%M%S" if len(match.group(2)) == 6 else "%Y-%m-%d-%H%M"
    try:
        return _dt.datetime.strptime(f"{match.group(1)}-{match.group(2)}", pattern).astimezone()
    except ValueError:
        return None


def parse_iso(value: Any) -> _dt.datetime | None:
    if not isinstance(value, str) or not value:
        return None
    try:
        parsed = _dt.datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        return None
    return parsed if parsed.tzinfo else parsed.astimezone()


# --- манифест --------------------------------------------------------------------

def manifest_path(folder: Path) -> Path:
    return Path(folder) / MANIFEST


def read_json(path: Path) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None


def _cancelled_status(data: dict[str, Any]) -> dict[str, Any]:
    """1 → 2: отменённая расшифровка была `failed` + `code: cancelled`, теперь — свой статус `cancelled`.

    Версия 1 при отмене повтора оставляла прежнюю расшифровку, и список показывал встречу готовой.
    Если `transcript.json` в папке был (`files.transcript_json`), встреча так и остаётся `done`:
    обновление не прячет текст, который человек видел. Иначе — `cancelled`.
    """
    transcript = data.get("transcript")
    if isinstance(transcript, dict) and transcript.get("status") == "failed" and transcript.get("code") == CANCELLED:
        files = data.get("files") if isinstance(data.get("files"), dict) else {}
        status = "done" if files.get("transcript_json") else CANCELLED
        data = {**data, "transcript": {**transcript, "status": status, "code": None, "error": None}}
    return data


# MIGRATIONS[n] переводит манифест версии n в n+1. Версия 1 — первая (выпуск 0.1.0).
MIGRATIONS: dict[int, Callable[[dict[str, Any]], dict[str, Any]]] = {1: _cancelled_status}


def upgrade_manifest(data: dict[str, Any]) -> dict[str, Any]:
    """Довести манифест до `VERSION` шагами вперёд. Новее — без изменений: «миграций назад» нет."""
    try:
        version = int(data.get("version") or 1)
    except (TypeError, ValueError):
        version = 1
    if version >= VERSION:
        return data
    result = dict(data)
    while version < VERSION:
        step = MIGRATIONS.get(version)
        if step is None:
            raise RuntimeError(f"нет миграции манифеста встречи {version} → {version + 1}")
        result = step(result)
        version += 1
        result["version"] = version
    return result


_MANIFEST_LOCK = threading.RLock()
_TRANSCRIPT_LOCKS: dict[str, threading.RLock] = {}
_TRANSCRIPT_LOCKS_GUARD = threading.Lock()


def transcript_lock(folder: Path) -> threading.RLock:
    """Замок чтения-правки-записи `transcript.json` одной встречи между потоками движка.

    Финал расшифровки, `meeting_retitled` и правка говорящих пишут один файл из разных потоков:
    без замка правка, прочитавшая старый документ, записала бы его поверх новой расшифровки.
    Порядок: этот замок, потом замок манифеста — не наоборот.
    """
    key = os.path.abspath(os.fspath(folder))
    with _TRANSCRIPT_LOCKS_GUARD:
        return _TRANSCRIPT_LOCKS.setdefault(key, threading.RLock())


def _read_manifest_file(folder: Path) -> dict[str, Any] | None:
    """Только `manifest.json`, без ждущих патчей журнала (для записи)."""
    data = read_json(manifest_path(folder))
    return upgrade_manifest(data) if isinstance(data, dict) else None


def read_manifest(folder: Path) -> dict[str, Any] | None:
    """Манифест для чтения: файл плюс ещё не разобранные патчи журнала приложения (ARCH-2).

    Манифеста нет, а журнал есть (приложение записало встречу, пока движок не работал) — базовый
    манифест с патчами. Манифест битый — None, как раньше: журнал поверх него не накладываем.
    """
    folder = Path(folder)
    # Журнал читается ДО файла: строку, которую движок разберёт между двумя чтениями, новый файл уже
    # содержит (и её id в `outbox_applied` — фильтр снимет повтор). В обратном порядке читатель мог
    # получить старый файл и уже пустой журнал и не увидеть, например, «Только на этом Mac».
    journal = manifest_outbox.read_entries(folder)
    current = _read_manifest_file(folder)
    if not journal:
        return current
    if current is None and _has_unreadable_manifest(folder):
        return None
    start = current if current is not None else base_manifest(folder)
    entries = manifest_outbox.pending(folder, start, entries=journal)
    if not entries:
        return current
    return manifest_outbox.overlay(start, entries, deep_merge)


def write_json_atomic(path: Path, data: Any) -> None:
    # pid + поток: две записи одного файла из разных потоков движка не делят временный файл.
    tmp = path.with_name(f".{path.name}.{os.getpid()}.{threading.get_ident()}.tmp")
    tmp.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    tmp.replace(path)


def deep_merge(base: dict[str, Any], patch: dict[str, Any]) -> dict[str, Any]:
    """Словари сливаются по ключам, всё остальное (списки, строки) заменяется целиком."""
    result = dict(base)
    for key, value in patch.items():
        if isinstance(value, dict) and isinstance(result.get(key), dict):
            result[key] = deep_merge(result[key], value)
        else:
            result[key] = value
    return result


def base_manifest(folder: Path) -> dict[str, Any]:
    started = folder_date(folder)
    return {
        "schema": SCHEMA,
        "version": VERSION,
        "id": folder.name,
        "title": None,
        "title_source": "default",
        "started": started.isoformat(timespec="seconds") if started else None,
        "ended": None,
        "duration_seconds": None,
        "language": None,
        "attendees": [],
        "calendar": None,
        "sensitive": False,
        "recording": {"status": "complete", "restarts": 0, "segments": [], "warnings": []},
        "transcript": {"status": "pending", "attempts": 0, "error": None},
        "summary": {"status": "none", "mode": None},
        "audio": {"kept": True, "trashed_at": None, "files": []},
        "files": {},
        "created_by": "mostik",
        "created_at": now_iso(),
        "updated_at": now_iso(),
    }


@contextlib.contextmanager
def manifest_file_lock(folder: Path, *, wait: float | None = None):
    """flock на `<папка>/.manifest.lock` (ARCH-2): приложение и движок не теряют патчи друг друга.

    Замок рекомендательный, ожидание ограничено `wait` (по умолчанию `MANIFEST_LOCK_WAIT`): зависший
    чужой процесс не должен останавливать расшифровку. Не дождались или файл замка не открыть — пишем
    без замка и оставляем предупреждение в логе. Отдаёт True, если замок взят.
    """
    wait = MANIFEST_LOCK_WAIT if wait is None else wait
    fd = None
    try:
        fd = os.open(Path(folder) / MANIFEST_LOCK_FILE, os.O_RDWR | os.O_CREAT, 0o600)
    except OSError as error:
        logging.getLogger(__name__).warning("manifest lock unavailable (%s); writing without lock", error.strerror)
    locked = False
    if fd is not None:
        deadline = time.monotonic() + max(0.0, wait)
        while True:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                locked = True
                break
            except BlockingIOError:
                if time.monotonic() >= deadline:
                    logging.getLogger(__name__).warning(
                        "manifest lock busy for %.1fs; writing without lock", wait)
                    break
                time.sleep(0.02)
            except OSError as error:
                logging.getLogger(__name__).warning("manifest lock failed (%s); writing without lock", error.strerror)
                break
    try:
        yield locked
    finally:
        if fd is not None:
            if locked:
                with contextlib.suppress(OSError):
                    fcntl.flock(fd, fcntl.LOCK_UN)
            os.close(fd)


def update_manifest(folder: Path, patch: dict[str, Any], *, replace: Iterable[str] = (),
                    patch_id: str | None = None) -> dict[str, Any]:
    """Прочитать (или создать), применить ждущие патчи журнала приложения, слить `patch`, записать атомарно.

    `replace` — ключи верхнего уровня `patch`, которые заменяются целиком. `patch_id` — id патча
    приложения (`manifest_patch`): если он уже применён или ждёт в журнале, `patch` второй раз не
    накладывается. Возвращает итог.
    """
    folder = Path(folder)
    # Чтение-слияние-запись целиком: RLock — между потоками движка, flock — с журналом приложения (ARCH-2).
    with _MANIFEST_LOCK, manifest_file_lock(folder):
        return _update_manifest(folder, patch, replace=replace, patch_id=patch_id)


def flush_outbox(folder: Path) -> dict[str, Any] | None:
    """Разобрать журнал приложения, если он есть. Возвращает манифест, None — журнала нет или манифест битый."""
    folder = Path(folder)
    if not manifest_outbox.has_outbox(folder):
        return None
    with _MANIFEST_LOCK, manifest_file_lock(folder):
        current = _read_manifest_file(folder)
        if current is None and _has_unreadable_manifest(folder):
            _update_manifest(folder, {})  # битый не чиним: копия .bad, журнал ждёт, пока человек разберётся
            return None
        if not manifest_outbox.pending(folder, current):
            # Всё уже применено (упали между записью манифеста и вычёркиванием) — только убрать строки.
            manifest_outbox.drop_applied(folder, manifest_outbox.applied_ids(current))
            return current
        return _update_manifest(folder, {})


def _update_manifest(folder: Path, patch: dict[str, Any], *, replace: Iterable[str] = (),
                     patch_id: str | None = None) -> dict[str, Any]:
    current = _read_manifest_file(folder)
    if current is None and _has_unreadable_manifest(folder):
        # Как MeetingFolder.update в приложении: поверх битого не пишем — базовый стёр бы название
        # и пометку «Только на этом Mac». Копия — manifest.json.bad, результат — пустой словарь.
        try:
            raw = manifest_path(folder).read_bytes()
            bad = manifest_path(folder).with_name(manifest_path(folder).name + ".bad")
            if bad.is_file() and bad.read_bytes() == raw:
                return {}
            tmp = bad.with_name(f".{bad.name}.{os.getpid()}.{threading.get_ident()}.tmp")
            tmp.write_bytes(raw)
            tmp.replace(bad)
        except OSError:
            pass
        return {}
    current = current or base_manifest(folder)
    entries = manifest_outbox.pending(folder, current)
    applied = [entry["id"] for entry in entries]
    merged = manifest_outbox.overlay(current, entries, deep_merge)
    already = patch_id is not None and (patch_id in applied or patch_id in manifest_outbox.applied_ids(current))
    if not already:
        if patch_id is None:
            patch = _keep_manual_title(merged, patch)
        merged = manifest_outbox.apply_patch(merged, patch, replace, deep_merge)
        if patch_id is not None:
            applied.append(patch_id)
    merged = _keep_previous_on_cancel(folder, current, merged)
    merged = manifest_outbox.remember_applied(merged, applied)
    merged["schema"] = SCHEMA
    merged["version"] = max(VERSION, int(merged.get("version") or VERSION))
    merged["id"] = folder.name
    merged["files"] = present_files(folder)
    merged.setdefault("audio", {})["files"] = audio_files(folder)
    merged["updated_at"] = now_iso()
    write_json_atomic(manifest_path(folder), merged)
    if entries:
        # Манифест с id уже на диске: упадём здесь — следующий разбор эти строки пропустит.
        manifest_outbox.drop_applied(folder, applied)
    return merged


def _keep_manual_title(current: dict[str, Any], patch: dict[str, Any]) -> dict[str, Any]:
    """Патч самого движка не перебивает название, введённое человеком (`title_source: manual`).

    Приложение кладёт переименование в журнал, а движок мог прочитать манифест до этой строки
    (`after_transcript`, тема из сводки) — под замком записи журнал уже наложен, и решение
    принимается здесь. Явная смена на ручной источник (миграция `user`) проходит.
    """
    if not title_is_manual(current) or not ({"title", "title_source"} & patch.keys()):
        return patch
    if patch.get("title_source") in MANUAL_TITLE_SOURCES:
        return patch
    return {key: value for key, value in patch.items() if key not in ("title", "title_source")}


def _has_unreadable_manifest(folder: Path) -> bool:
    """Файл манифеста есть и не пустой, но словарём не читается (обрезан, правили руками)."""
    try:
        return manifest_path(folder).stat().st_size > 0
    except OSError:
        return False


def present_files(folder: Path) -> dict[str, str]:
    names = {
        "meeting_md": MEETING_MD, "notes_md": NOTES_MD, "transcript_json": TRANSCRIPT_JSON,
        "transcript_md": TRANSCRIPT_MD, "summary_md": SUMMARY_MD, "notes_json": NOTES_JSON,
    }
    return {key: name for key, name in names.items() if (folder / name).is_file()}


def audio_files(folder: Path) -> list[str]:
    try:
        return sorted(item.name for item in folder.iterdir() if AUDIO_RE.match(item.name))
    except OSError:
        return []


# --- чувствительность ------------------------------------------------------------

def front_matter(text: str) -> dict[str, Any]:
    """YAML-шапка между `---` в начале файла. PyYAML, если есть; иначе — простые `ключ: значение`."""
    match = re.match(r"^---\s*\n(.*?)\n---\s*(\n|$)", text, re.S)
    if not match:
        return {}
    block = match.group(1)
    try:
        import yaml  # type: ignore

        data = yaml.safe_load(block)
        return data if isinstance(data, dict) else {}
    except Exception:  # noqa: BLE001 — нет PyYAML или шапку правили руками
        result: dict[str, Any] = {}
        for line in block.splitlines():
            item = re.match(r"^([A-Za-z_][\w-]*):\s*(.*)$", line)
            if not item:
                continue
            raw = item.group(2).strip()
            if raw.lower() in ("true", "yes", "on"):
                result[item.group(1)] = True
            elif raw.lower() in ("false", "no", "off"):
                result[item.group(1)] = False
            elif raw.startswith('"'):
                try:
                    result[item.group(1)] = json.loads(raw)
                except ValueError:
                    result[item.group(1)] = raw.strip('"')
            else:
                result[item.group(1)] = raw or None
        return result


def is_sensitive(folder: Path) -> bool:
    """Встреча чувствительная: флаг в манифесте ИЛИ `sensitive: true` в шапке `meeting.md`."""
    folder = Path(folder)
    manifest = read_manifest(folder)
    if manifest is None and manifest_path(folder).exists():
        return True  # манифест есть, но не читается: пометку не видно — считаем закрытой
    if bool((manifest or {}).get("sensitive")):
        return True
    try:
        text = (folder / MEETING_MD).read_text(encoding="utf-8")
    except OSError:
        return False
    return front_matter(text).get("sensitive") is True


# --- YAML без зависимостей ---------------------------------------------------------

def _scalar(value: Any) -> str:
    if value is None:
        return "null"
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, (int, float)):
        return json.dumps(value)
    # Строка JSON — валидная двойная кавычка YAML: экранирование и юникод совпадают.
    return json.dumps(str(value), ensure_ascii=False)


def dump_yaml(data: dict[str, Any]) -> str:
    """Плоский словарь со списками строк и списками словарей скаляров — ровно то, что нужно шапке."""
    lines: list[str] = []
    for key, value in data.items():
        if isinstance(value, list):
            if not value:
                lines.append(f"{key}: []")
                continue
            lines.append(f"{key}:")
            for item in value:
                if isinstance(item, dict):
                    first = True
                    for sub_key, sub_value in item.items():
                        prefix = "  - " if first else "    "
                        lines.append(f"{prefix}{sub_key}: {_scalar(sub_value)}")
                        first = False
                else:
                    lines.append(f"  - {_scalar(item)}")
        else:
            lines.append(f"{key}: {_scalar(value)}")
    return "\n".join(lines)


# --- содержание meeting.md -------------------------------------------------------

def clock(seconds: Any) -> str:
    try:
        total = max(0, int(float(seconds)))
    except (TypeError, ValueError):
        total = 0
    hours, rest = divmod(total, 3600)
    minutes, secs = divmod(rest, 60)
    return f"{hours}:{minutes:02d}:{secs:02d}" if hours else f"{minutes:02d}:{secs:02d}"


def best_mode(notes: Any) -> dict[str, Any] | None:
    """Последний удачный режим ИИ из `notes.json` (сначала `last_mode`, потом подробный)."""
    if not isinstance(notes, dict) or not isinstance(notes.get("modes"), dict):
        return None
    modes = notes["modes"]
    order = [notes.get("last_mode"), "detailed", "brief"]
    for name in order:
        mode = modes.get(name) if isinstance(name, str) else None
        if isinstance(mode, dict) and mode.get("status") in ("done", "partial"):
            return mode
    return None


def action_items(mode: dict[str, Any] | None) -> list[dict[str, Any]]:
    """Задачи M7 → `action_items[{assignee, task, due}]`; «группа» — исполнитель-группа."""
    if not mode:
        return []
    language = languages.prompt_language(mode.get("language"))
    items = []
    for task in mode.get("tasks") or []:
        if not isinstance(task, dict) or not str(task.get("text") or "").strip():
            continue
        assignee = task.get("assignee")
        if task.get("assignee_kind") == "group":
            assignee = GROUP_LABEL[language]
        items.append({
            "assignee": assignee or None,
            "task": " ".join(str(task["text"]).split()),
            "due": task.get("due") or None,
        })
    return items


def decisions(mode: dict[str, Any] | None) -> list[str]:
    """Решения: отдельный список модели, если есть; иначе пункты сводки, начинающиеся с «решили / договорились»."""
    if not mode:
        return []
    explicit = mode.get("decisions")
    if isinstance(explicit, list):
        return [" ".join(str(item.get("text") if isinstance(item, dict) else item).split())
                for item in explicit if item]
    result = []
    for point in mode.get("points") or []:
        text = " ".join(str(point.get("text") if isinstance(point, dict) else point or "").split())
        if text and DECISION_RE.search(text):
            result.append(text)
    return result


def attendee_names(manifest: dict[str, Any], transcript: dict[str, Any] | None) -> list[str]:
    names: list[str] = []
    for item in manifest.get("attendees") or []:
        name = item.get("name") if isinstance(item, dict) else item
        name = " ".join(str(name or "").split())
        if name and name not in names:
            names.append(name)
    if not names and transcript:
        for name in transcript.get("participants") or []:
            if name and name not in names:
                names.append(str(name))
    return names


def default_title(manifest: dict[str, Any], language: str = "ru") -> str:
    started = parse_iso(manifest.get("started"))
    word = "Встреча" if languages.prompt_language(language) == "ru" else "Meeting"
    return f"{word} {started:%Y-%m-%d %H:%M}" if started else f"{word} {manifest.get('id') or ''}".strip()


def render_meeting_md(manifest: dict[str, Any], transcript: dict[str, Any] | None,
                      notes: dict[str, Any] | None) -> str:
    language = languages.prompt_language(manifest.get("language"))
    en = languages.prompt_language(language) == "en"
    mode = best_mode(notes)
    items = action_items(mode)
    decided = decisions(mode)
    title = manifest.get("title") or default_title(manifest, language)
    header = {
        "id": manifest.get("id"),
        "title": title,
        "started": manifest.get("started"),
        "ended": manifest.get("ended"),
        "duration_seconds": manifest.get("duration_seconds"),
        "attendees": attendee_names(manifest, transcript),
        "action_items": items,
        "decisions": decided,
        "sensitive": bool(manifest.get("sensitive")),
    }
    lines = ["---", dump_yaml(header), "---", "", f"# {title}", ""]
    started = parse_iso(manifest.get("started"))
    meta = []
    if started:
        meta.append(("Start" if en else "Начало") + f": {started:%Y-%m-%d %H:%M}")
    if manifest.get("duration_seconds"):
        meta.append(("Duration" if en else "Длительность") + f": {clock(manifest['duration_seconds'])}")
    if meta:
        lines.append("- " + " · ".join(meta))
    if header["attendees"]:
        lines.append(("- Attendees: " if en else "- Участники: ") + ", ".join(header["attendees"]))
    link = (manifest.get("calendar") or {}).get("link") if isinstance(manifest.get("calendar"), dict) else None
    if link:
        lines.append(("- Call link: " if en else "- Ссылка на звонок: ") + str(link))
    files = []
    if (transcript is not None):
        files.append(f"[{'transcript' if en else 'расшифровка'}]({TRANSCRIPT_MD})")
    files.append(f"[{'notes' if en else 'заметки'}]({NOTES_MD})")
    lines.append(("- Files: " if en else "- Файлы: ") + " · ".join(files))
    status = (manifest.get("recording") or {}).get("status")
    if status in ("recovered", "incomplete"):
        lines.append(("- Recording: " if en else "- Запись: ")
                     + {"recovered": ("recovered after a stall" if en else "восстановлена после сбоя"),
                        "incomplete": ("incomplete, part of the audio is missing" if en
                                       else "неполная, часть звука потеряна")}[status])
    lines.append("")
    if manifest.get("sensitive"):
        lines += [("> Marked sensitive: hooks, recipes, briefs and MCP do not get this meeting." if en else
                   "> Встреча помечена как чувствительная: её не получают хуки, рецепты, брифы и MCP."), ""]
    lines += [f"## {'Summary' if en else 'Сводка'}", ""]
    if mode:
        if mode.get("overview"):
            lines += [" ".join(str(mode["overview"]).split()), ""]
        for point in mode.get("points") or []:
            text = point.get("text") if isinstance(point, dict) else point
            if text:
                lines.append(f"- {' '.join(str(text).split())}")
        if mode.get("points"):
            lines.append("")
    elif transcript is None:
        lines += [("No transcript yet." if en else "Расшифровки пока нет."), ""]
    else:
        lines += [("No summary yet." if en else "Сводки пока нет."), ""]
    if decided:
        lines += [f"## {'Decisions' if en else 'Решения'}", ""] + [f"- {item}" for item in decided] + [""]
    if items:
        lines += [f"## {'Action items' if en else 'Поручения'}", ""]
        for item in items:
            who = item["assignee"] or ("not set" if en else "не указан")
            tail = f"; {'due' if en else 'срок'}: {item['due']}" if item["due"] else ""
            lines.append(f"- [ ] {item['task']} — {who}{tail}")
        lines.append("")
    return "\n".join(lines).rstrip() + "\n"


def _digest(text: str) -> str:
    """Отпечаток без строки `sensitive:`: её правит приложение, это не правка человека."""
    return hashlib.sha1(SENSITIVE_LINE.sub("", text).encode("utf-8")).hexdigest()


def write_meeting_md(folder: Path, manifest: dict[str, Any] | None = None) -> Path:
    """Перегенерировать `meeting.md`; правку человека сохранить рядом, его `sensitive: true` — уважать."""
    folder = Path(folder)
    path = folder / MEETING_MD
    if not manifest and read_manifest(folder) is None and _has_unreadable_manifest(folder):
        return path  # манифест битый: не перегенерировать шапку без пометки «Только на этом Mac»
    manifest = manifest or read_manifest(folder) or base_manifest(folder)
    if path.is_file():
        old = path.read_text(encoding="utf-8")
        generated = (manifest.get("generated") or {}).get("meeting_md_sha1")
        edited = generated != _digest(old)
        if edited:
            stamp = _dt.datetime.now().strftime("%Y%m%d-%H%M%S")
            backup = folder / f"meeting.edited-{stamp}.md"
            if not backup.exists():
                backup.write_text(old, encoding="utf-8")
        if edited and front_matter(old).get("sensitive") is True and not manifest.get("sensitive"):
            manifest = update_manifest(folder, {"sensitive": True})
    transcript = read_json(folder / TRANSCRIPT_JSON)
    notes = read_json(folder / NOTES_JSON)
    text = render_meeting_md(manifest, transcript if isinstance(transcript, dict) else None,
                             notes if isinstance(notes, dict) else None)
    tmp = path.with_name(f".{path.name}.tmp")
    tmp.write_text(text, encoding="utf-8")
    tmp.replace(path)
    update_manifest(folder, {"generated": {"meeting_md_sha1": _digest(text)}})
    return path


# --- notes.md ----------------------------------------------------------------------

MARKS_HEADING = {"ru": "## Пометки", "en": "## Marks"}


def render_notes_md(title: str, *, agenda: Iterable[str] = (), prep: str = "",
                    marks: Iterable[dict[str, Any]] = (), language: str = "ru") -> str:
    en = languages.prompt_language(language) == "en"
    lines = [f"# {'Notes' if en else 'Заметки'}: {title}", ""]
    agenda = [" ".join(str(item).split()) for item in agenda if str(item).strip()]
    if agenda:
        lines += [f"## {'Agenda' if en else 'Повестка'}", ""] + [f"- [ ] {item}" for item in agenda] + [""]
    if prep.strip():
        lines += [f"## {'Prep' if en else 'Подготовка'}", "", prep.strip(), ""]
    marks = list(marks)
    if marks:
        lines += [MARKS_HEADING[language], ""]
        lines += [f"- {clock(mark.get('at'))} — {' '.join(str(mark.get('text') or '').split())}" for mark in marks]
        lines.append("")
    return "\n".join(lines).rstrip() + "\n"


def ensure_notes_md(folder: Path, title: str, *, agenda: Iterable[str] = (), prep: str = "",
                    marks: Iterable[dict[str, Any]] = (), language: str = "ru") -> Path:
    """Создать `notes.md`; если он уже есть (его пишет человек) — только дописать пометки, если их там нет."""
    folder = Path(folder)
    path = folder / NOTES_MD
    marks = [mark for mark in marks if str(mark.get("text") or "").strip()]
    # Та же блокировка, что у `meeting_store.append_note` (MCP дописывает заметки агента):
    # flock на самом файле, запись только дописыванием — без замены inode.
    with open(path, "a+", encoding="utf-8") as handle:
        fcntl.flock(handle, fcntl.LOCK_EX)
        try:
            handle.seek(0)
            text = handle.read()
            if not text.strip():
                handle.write(render_notes_md(title, agenda=agenda, prep=prep, marks=marks, language=language))
            elif marks and MARKS_HEADING["ru"] not in text and MARKS_HEADING["en"] not in text:
                block = render_notes_md("", marks=marks, language=language).split("\n", 2)[2]
                handle.write(("" if text.endswith("\n\n") else "\n" if text.endswith("\n") else "\n\n") + block)
            handle.flush()
        finally:
            fcntl.flock(handle, fcntl.LOCK_UN)
    return path


# --- после расшифровки и ИИ ------------------------------------------------------------

def speaker_count(transcript: dict[str, Any] | list[Any]) -> int:
    """Число людей в репликах для списка встреч, с учётом перекрытий и старого формата."""
    turns = transcript if isinstance(transcript, list) else (
        transcript.get("turns") or transcript.get("segments") or transcript.get("lines") or []
    )
    if not isinstance(turns, list):
        return 0
    return len({
        " ".join(name.split()).lower()
        for turn in turns if isinstance(turn, dict)
        for name in str(turn.get("speaker") or "").split(" + ")
        if name.strip() and name != "📌"
    })


# Названия, введённые человеком: `manual` пишет окно встречи, `user` — прежнее имя того же значения.
MANUAL_TITLE_SOURCES = ("manual", "user")


def title_is_manual(manifest: dict[str, Any] | None) -> bool:
    return bool(manifest) and (manifest or {}).get("title_source") in MANUAL_TITLE_SOURCES


def calendar_overrides(folder: Path, title: str | None, attendees: Any) -> tuple[str | None, Any]:
    """Название и участники из команды `meeting` против манифеста на момент расшифровки.

    Команда уходит в очередь при остановке записи, а человек мог успеть переименовать встречу,
    снять событие («Не эта встреча»), не ответить на «Это …?» или выбрать другое событие. Манифест
    в этих случаях главнее; в обычной встрече (событие найдено и не тронуто) всё как в команде.
    """
    manifest = read_manifest(Path(folder)) or {}
    calendar = manifest.get("calendar") if isinstance(manifest.get("calendar"), dict) else None
    detached = bool(manifest.get("calendar_detached")) or isinstance(manifest.get("calendar_suggestion"), dict)
    if detached and not calendar:
        title, attendees = None, []
    elif calendar and calendar.get("match") == "manual":
        title = calendar.get("title") or title
        attendees = manifest.get("attendees") or []
    elif calendar and not title and not attendees:
        # Продолжение записи (REC-6 после падения, «Продолжить»): событие решено при первом старте и лежит
        # в манифесте, а команда пришла без него.
        title = calendar.get("title") or None
        attendees = manifest.get("attendees") or []
    if title_is_manual(manifest) and manifest.get("title"):
        title = manifest["title"]
    return title, attendees


def _calendar_people(manifest: dict[str, Any]) -> list[str] | None:
    """Участники события по манифесту, если событие решено человеком: снято — [], выбрано — его люди.

    None — событие не трогали, участники в расшифровке остаются как есть.
    """
    calendar = manifest.get("calendar") if isinstance(manifest.get("calendar"), dict) else None
    if not calendar and (manifest.get("calendar_detached") or isinstance(manifest.get("calendar_suggestion"), dict)):
        return []
    if calendar and calendar.get("match") == "manual":
        people = []
        for item in manifest.get("attendees") or []:
            name = " ".join(str((item.get("name") if isinstance(item, dict) else item) or "").split())
            if name and name not in people:
                people.append(name)
        return people
    return None


def _sync_calendar_people(document: dict[str, Any], manifest: dict[str, Any], folder: Path) -> bool:
    """Снятое или заменённое событие: участники расшифровки и имена, подставленные по календарю.

    Имена с источником `calendar` (догадка по приглашённым, M2) снимаются, если такого человека в событии
    больше нет: метка снова «Собеседник N». Имена из ВКС и введённые человеком не трогаем. Человек выбрал
    другое событие — единственный собеседник получает имя по нему, по тем же правилам, что при расшифровке
    (`calendar_names`). True — изменилось.
    """
    from . import calendar_names, meeting_speakers

    people = _calendar_people(manifest)
    if people is None:
        return False
    before = list(document.get("attendees") or [])
    # Человек мог подтвердить то же событие, которому Mostik не верил: приглашённые прежние, а сомнение снято.
    replaced = before != people or bool(document.get("calendar_doubt"))
    changed = replaced
    document["attendees"] = people
    shown = {calendar_names.display(name) for name in people} | set(people)
    names = dict(document.get("speaker_names") or {})
    sources = dict(document.get("speaker_name_sources") or {})
    stale = [label for label, source in sources.items() if (source == "calendar" or str(source).endswith("+calendar")) and names.get(label) not in shown]
    for label in stale:
        names.pop(label, None)
        sources.pop(label, None)
    if stale:
        document["speaker_names"] = names
        document["speaker_name_sources"] = sources
        for label in stale:
            meeting_speakers._redisplay(document, label)
        changed = True
    if replaced:
        _rename_by_event(document, manifest, folder, before, shown)
    return changed


def _rename_by_event(document: dict[str, Any], manifest: dict[str, Any], folder: Path,
                     before: list[str], shown: set[str]) -> None:
    """Событие только что сменили: подсказки прежнего уходят, имена выбираются заново по новому.

    Имена, которые назвал человек, и «Я» не трогаем; остальное решает то же правило, что при расшифровке.
    """
    from . import calendar_names, meeting_speakers, name_evidence, speaker_timeline

    names = dict(document.get("speaker_names") or {})
    sources = dict(document.get("speaker_name_sources") or {})
    final = {label for label, name in names.items()
             if name == name_evidence.ME or sources.get(label) in name_evidence.FINAL or not sources.get(label)}
    clues = [item for item in name_evidence.stored(document) if name_evidence.family(item.source) != "calendar"]
    people = [{"name": name, "self": False} for name in document["attendees"]]
    ribbon = speaker_timeline.load(folder)
    event = calendar_names.read_event(people, manifest, ribbon, [])
    seen = {label: name for label, name in names.items() if label in final
            or name_evidence.family(sources[label]) in name_evidence.SEEN}
    clues += calendar_names.decide(document["turns"], event, ribbon, named=seen).evidence()
    refused = [(str(item.get("label")), str(item.get("name"))) for item in document.get("speaker_names_rejected") or []]
    decision = name_evidence.decide([item for item in clues if item.label not in final], attendees=event.others,
                                    rejected=refused)
    for label in {item.label for item in clues} - final:
        chosen = decision.named.get(label)
        if chosen:
            names[label], sources[label] = chosen.name, chosen.source
        else:
            names.pop(label, None)
            sources.pop(label, None)
    gone = ({calendar_names.display(name) for name in before} | set(before)) - shown
    hints = {label: [name for name in items if name not in gone]
             for label, items in (document.get("speaker_hints") or {}).items()
             if label not in {item.label for item in clues}}
    hints.update(decision.hints)
    for key, value in (("speaker_evidence", [item.to_dict() for item in clues]),
                       ("speaker_hints", {label: items for label, items in hints.items() if items})):
        if value:
            document[key] = value
        else:
            document.pop(key, None)
    # Событие теперь решил человек — сомнений, что оно чужое, больше нет.
    document.pop("calendar_doubt", None)
    renamed = {label for label in {*names, *(document.get("speaker_names") or {})}
               if names.get(label) != (document.get("speaker_names") or {}).get(label)}
    document["speaker_names"], document["speaker_name_sources"] = names, sources
    for label in renamed:
        meeting_speakers._redisplay(document, label)


def sync_title(folder: Path) -> dict[str, Any]:
    """Название поменяли в окне встречи: `transcript.json`, `transcript.md` и `meeting.md` — по манифесту.

    Индекс «Спросить» и поиск берут название из `transcript.json` и перечитывают его по mtime, MCP и архив —
    из манифеста. Встреча без расшифровки получает только `meeting.md`, если он уже есть.
    """
    from . import meeting_speakers

    folder = Path(folder)
    with transcript_lock(folder):
        return _sync_title(folder, meeting_speakers)


def _sync_title(folder: Path, meeting_speakers: Any) -> dict[str, Any]:
    manifest = read_manifest(folder)
    if manifest is None:
        return {"title": None, "title_source": None}
    title = manifest.get("title") or None
    document = read_json(folder / TRANSCRIPT_JSON)
    if isinstance(document, dict) and isinstance(document.get("turns"), list):
        changed = _sync_calendar_people(document, manifest, folder)
        if document.get("title") != title:
            document["title"] = title
            changed = True
        if changed:
            meeting_speakers.save(folder, document)
        else:
            write_meeting_md(folder)
    elif (folder / MEETING_MD).is_file():
        write_meeting_md(folder)
    return {"title": title, "title_source": manifest.get("title_source")}


def after_transcript(folder: Path, payload: dict[str, Any], transcript: dict[str, Any]) -> dict[str, Any]:
    """Расшифровка готова: манифест, `notes.md` (пометки), `meeting.md`."""
    folder = Path(folder)
    patch: dict[str, Any] = {
        # `code` пишется всегда: `diarization_unavailable` — расшифровано без разделения по голосам,
        # повтор с fluidaudiocli код снимает.
        # `previous` — снимок прошлой расшифровки на время повтора; новая готова — он больше не нужен.
        "transcript": {"status": "done", "error": None, "finished_at": now_iso(), "speaker_count": speaker_count(transcript),
                       "code": (transcript.get("diarization") or {}).get("code"), "previous": None},
        "duration_seconds": transcript.get("duration_seconds"),
        "language": transcript.get("language"),
    }
    title = transcript.get("title")
    current = read_manifest(folder) or {}
    # Событие сняли, пока шла расшифровка (название и участники уже прочитаны `calendar_overrides`):
    # от события в манифест ничего не возвращаем, расшифровку поправит `sync_title` ниже.
    people = _calendar_people(current)
    # Название, введённое человеком в окне встречи, не перебивает ни событие, ни очередь расшифровки.
    if title and not title_is_manual(current) and people != []:
        patch["title"] = title
        patch["title_source"] = current.get("title_source") or "calendar"
        if patch["title_source"] == "default":
            patch["title_source"] = "calendar"
    attendees = payload.get("attendees")
    if attendees and people is None:
        patch["attendees"] = [
            {"name": item.get("name"), "self": bool(item.get("self"))} if isinstance(item, dict)
            else {"name": str(item), "self": False}
            for item in attendees if item
        ]
    for key in ("started", "ended", "calendar"):
        if payload.get(key):
            patch[key] = payload[key]
    if "sensitive" in payload:
        patch["sensitive"] = bool(payload["sensitive"])
    manifest = update_manifest(folder, patch)
    language = languages.prompt_language(manifest.get("language"))
    ensure_notes_md(folder, manifest.get("title") or default_title(manifest, language),
                    agenda=payload.get("agenda") or [], marks=transcript.get("marks") or [], language=language)
    # Переименовали или сняли событие, пока шла расшифровка: `meeting_retitled` тогда не нашёл
    # `transcript.json`, поэтому расшифровка сверяется с манифестом здесь.
    if (title_is_manual(manifest) and (manifest.get("title") or None) != title) or people is not None:
        sync_title(folder)
    else:
        write_meeting_md(folder)
    return read_manifest(folder) or manifest


def transcript_failed(folder: Path, error: str, code: str | None = None) -> None:
    """Расшифровка упала; `code` (например, `diarization_memory`) приложение читает после перезапуска."""
    # `code` пишется всегда: слияние манифеста иначе оставило бы код прошлого сбоя.
    update_manifest(folder, {"transcript": {"status": "failed", "error": error[:500], "code": code or None,
                                            "finished_at": now_iso()}})


def transcript_cancelled(folder: Path) -> None:
    """Расшифровку отменили (ARCH-4, решение 6): свой статус, а не сбой.

    Ничего не удаляется: звук на месте, файлы прошлой расшифровки (если это был повтор) не тронуты —
    `transcript.json` и `transcript.md` пишутся только в самом конце прогона, после последней
    точки отмены. Снимок прошлого блока `transcript.previous` остаётся: по нему приложение
    возвращает прежнюю расшифровку. Восстановление брошенных встреч `cancelled` не подхватывает.
    """
    update_manifest(folder, {"transcript": {"status": CANCELLED, "error": None, "code": None,
                                            "cancelled_at": now_iso(), "finished_at": now_iso()}})


def has_previous_transcript(folder: Path, manifest: dict[str, Any] | None = None) -> bool:
    """После отмены можно вернуть прежнюю расшифровку: статус `cancelled`, а `transcript.json` на месте.

    Сам файл — главный признак: движок пишет его только в самом конце удачного прогона, после последней
    точки отмены, значит у отменённой встречи он всегда от прошлой готовой расшифровки. Снимок
    `transcript.previous` нужен для полей блока; его может не быть (отмена из очереди в старой сборке,
    миграция) — тогда блок собирается из `transcript.json` (`previous_snapshot`).
    """
    manifest = read_manifest(folder) if manifest is None else manifest
    transcript = (manifest or {}).get("transcript")
    return (isinstance(transcript, dict) and transcript.get("status") == CANCELLED
            and (Path(folder) / TRANSCRIPT_JSON).is_file())


def previous_snapshot(folder: Path, block: dict[str, Any] | None) -> dict[str, Any]:
    """Блок «прежняя готовая расшифровка» для `transcript.previous` (решение 6).

    Блок уже `done` — он сам. Иначе (повтор после «Продолжить запись», где статус стал `pending`;
    отмена без снимка) — поля из блока плюс то, что известно по `transcript.json`.
    """
    block = {key: value for key, value in (block or {}).items() if key not in ("previous", "cancelled_at")}
    if block.get("status") == "done":
        return block
    transcript = read_json(Path(folder) / TRANSCRIPT_JSON)
    transcript = transcript if isinstance(transcript, dict) else {}
    diarization = transcript.get("diarization") if isinstance(transcript.get("diarization"), dict) else {}
    block.pop("started_at", None)
    return {**block, "status": "done", "error": None, "code": diarization.get("code"),
            "speaker_count": speaker_count(transcript) or block.get("speaker_count") or 0}


def _keep_previous_on_cancel(folder: Path, before: dict[str, Any] | None, merged: dict[str, Any]) -> dict[str, Any]:
    """Отмена любым путём (идущий прогон, снятие из очереди, патч приложения) не теряет прежнюю расшифровку.

    Если итог — `cancelled`, снимка `previous` нет, а `transcript.json` лежит, снимок делается здесь,
    из блока до этой записи. Так отмена повтора, который ещё ждал в очереди (до `transcript_started`),
    оставляет кнопку «Вернуть прежнюю расшифровку».
    """
    block = merged.get("transcript")
    if not isinstance(block, dict) or block.get("status") != CANCELLED or isinstance(block.get("previous"), dict):
        return merged
    if not (Path(folder) / TRANSCRIPT_JSON).is_file():
        return merged
    prior = (before or {}).get("transcript")
    prior = prior if isinstance(prior, dict) else block
    return {**merged, "transcript": {**block, "previous": previous_snapshot(folder, prior)}}


def transcript_started(folder: Path) -> dict[str, Any]:
    current = read_manifest(folder) or {}
    block = current.get("transcript") if isinstance(current.get("transcript"), dict) else {}
    attempts = int(block.get("attempts") or 0) + 1
    patch: dict[str, Any] = {"status": "processing", "attempts": attempts, "code": None, "started_at": now_iso()}
    if not isinstance(block.get("previous"), dict) and (Path(folder) / TRANSCRIPT_JSON).is_file():
        # Повтор при лежащей расшифровке (готовая встреча или «Продолжить запись», где статус уже `pending`):
        # запомнить прежнюю, чтобы отмена могла её вернуть (решение 6). Снимок уже есть (повтор после
        # отмены) — остаётся прежним, слияние его не трогает.
        patch["previous"] = previous_snapshot(folder, block)
    return update_manifest(folder, {"transcript": patch})


def after_ai(folder: Path) -> None:
    """ИИ встречи записал `notes.json`: статус сводки в манифест и свежий `meeting.md`."""
    folder = Path(folder)
    notes = read_json(folder / NOTES_JSON)
    mode = best_mode(notes)
    status = mode.get("status") if mode else "failed"
    name = None
    if isinstance(notes, dict):
        name = notes.get("last_mode")
    update_manifest(folder, {"summary": {"status": status, "mode": name, "updated_at": now_iso()}})
    write_meeting_md(folder)


# --- миграция старых папок -----------------------------------------------------------

def looks_like_meeting(folder: Path) -> bool:
    if not folder.is_dir() or folder.name.startswith("."):
        return False
    return (bool(audio_files(folder)) or (folder / TRANSCRIPT_JSON).is_file() or (folder / MANIFEST).is_file()
            or manifest_outbox.has_outbox(folder))


def wav_seconds(path: Path) -> float:
    if path.suffix.lower() != ".wav":
        from . import audio_store

        return audio_store.seconds(path)
    try:
        size = path.stat().st_size
    except OSError:
        return 0.0
    # Рекордер пишет 16 кГц моно int16 с 44-байтным заголовком.
    return max(0, size - 44) / 32_000


def migrate_folder(folder: Path) -> bool:
    """Старая папка → контракт. Существующие файлы не трогаем; True — что-то добавили."""
    folder = Path(folder)
    if not looks_like_meeting(folder):
        return False
    changed = False
    # Патчи, которые приложение записало, пока движок не работал (ARCH-2), — до разбора папки.
    if flush_outbox(folder) is not None:
        changed = True
    manifest = _read_manifest_file(folder)
    if manifest is None and _has_unreadable_manifest(folder):
        return False  # битый манифест не чиним базовым (update_manifest): решает человек, копия — .bad
    transcript_info = (manifest or {}).get("transcript")
    missing_count = not isinstance(transcript_info, dict) or not isinstance(transcript_info.get("speaker_count"), int)
    has_notes = (folder / NOTES_MD).is_file()
    raw = read_json(folder / TRANSCRIPT_JSON) if missing_count or not has_notes else None
    transcript = raw if isinstance(raw, dict) else None
    count = speaker_count(raw) if missing_count and isinstance(raw, (dict, list)) else None
    if manifest is None:
        patch: dict[str, Any] = {"created_by": "migration", "migrated_at": now_iso()}
        if transcript:
            patch["transcript"] = {"status": "done", "attempts": 1, "error": None}
            patch["title"] = transcript.get("title") or None
            patch["title_source"] = "calendar" if transcript.get("title") else "default"
            patch["language"] = transcript.get("language")
            patch["duration_seconds"] = transcript.get("duration_seconds")
            patch["attendees"] = [{"name": str(name), "self": False} for name in transcript.get("attendees") or []]
            if not folder_date(folder) and transcript.get("date"):
                started = parse_iso(transcript.get("date"))
                patch["started"] = started.isoformat(timespec="seconds") if started else None
        else:
            # Старую нерасшифрованную встречу сами при запуске не гоняем: только по кнопке.
            patch["transcript"] = {"status": "missing", "attempts": 0, "error": None}
            seconds = max([wav_seconds(folder / name) for name in audio_files(folder)] or [0.0])
            patch["duration_seconds"] = round(seconds, 2) if seconds else None
        notes = read_json(folder / NOTES_JSON)
        mode = best_mode(notes)
        if mode:
            patch["summary"] = {"status": mode.get("status"), "mode": (notes or {}).get("last_mode")}
        if count is not None:
            patch["transcript"]["speaker_count"] = count
        manifest = update_manifest(folder, patch)
        changed = True
    elif count is not None:
        manifest = update_manifest(folder, {"transcript": {"speaker_count": count}})
        changed = True
    if not (folder / MEETING_MD).is_file():
        write_meeting_md(folder, manifest)
        changed = True
    if transcript and transcript.get("marks") and not has_notes:
        language = languages.prompt_language(manifest.get("language"))
        ensure_notes_md(folder, manifest.get("title") or default_title(manifest, language),
                        marks=transcript.get("marks") or [], language=language)
        update_manifest(folder, {})
        changed = True
    return changed


def migrate_all(root: Path) -> dict[str, int]:
    root = Path(root).expanduser()
    stats = {"scanned": 0, "migrated": 0, "errors": 0}
    try:
        folders = sorted(item for item in root.iterdir() if item.is_dir())
    except OSError:
        return stats
    for folder in folders:
        if not looks_like_meeting(folder):
            continue
        stats["scanned"] += 1
        try:
            if migrate_folder(folder):
                stats["migrated"] += 1
        except OSError:
            stats["errors"] += 1
    return stats


def list_meetings(root: Path, *, include_sensitive: bool = False) -> list[dict[str, Any]]:
    """Манифесты встреч, новые первыми. Чувствительные — только по явному `include_sensitive`."""
    result = []
    root = Path(root).expanduser()
    try:
        folders = sorted((item for item in root.iterdir() if item.is_dir()), key=lambda p: p.name, reverse=True)
    except OSError:
        return result
    for folder in folders:
        manifest = read_manifest(folder)
        if manifest is None:
            continue
        sensitive = is_sensitive(folder)
        if sensitive and not include_sensitive:
            continue
        result.append({**manifest, "sensitive": sensitive, "path": str(folder)})
    return result
