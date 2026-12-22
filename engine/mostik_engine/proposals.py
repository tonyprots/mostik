"""Очередь предложений: «агент или Мостик предлагает, человек решает» (расширение G3).

Предложение — запись в `<MOSTIK_HOME>/proposals/queue.json`, а не действие. Пишут в очередь
двое: MCP-инструменты `propose_*` (источник `agent`, только при включённой настройке
«Агент может предлагать действия») и сам Мостик после расшифровки встречи (`mostik`:
найденные задачи, термины для словаря, имена говорящим). Решает только человек в окне
приложения: «Принять» запускает обычный код приложения (тот же, что у кнопок), «Отклонить»
просто закрывает запись. Ни MCP, ни CLI решить предложение не могут.

Виды (`kind`):

| kind | payload | что делает «Принять» в приложении |
|---|---|---|
| `close_action` | `meeting, key, task, assignee` | задача встречи — «сделано» |
| `action_found` | `meeting, key, task, assignee, due` | задача остаётся открытой; «Отклонить» — «снято» |
| `glossary_term` | `canonical, heard, language` | термин — в личный словарь |
| `speaker_name` | `meeting, label, name` | метке встречи — это имя |
| `recording` | `action: start | stop` | начать или остановить запись встречи |
| `brief` | `event, points, related` | открыть прошлую встречу (бриф перед встречей календаря) |

Текст от агента (`reason`, имена, термины) — данные третьих лиц: строка без переводов строк
и управляющих символов, с ограничением длины; приложение показывает её как текст и ничего
по ней не выполняет. Чувствительные встречи («Только на этом Mac») агенту не видны и здесь.
"""
from __future__ import annotations

import datetime as _dt
import fcntl
import json
import os
import re
import uuid
from pathlib import Path
from typing import Any, Iterable

from . import paths

SCHEMA = "mostik.proposals"
VERSION = 1
KINDS = ("close_action", "action_found", "glossary_term", "speaker_name", "recording", "brief")
AGENT_KINDS = ("close_action", "glossary_term", "speaker_name", "recording")
SOURCES = ("agent", "mostik")
# `accepting` — человек нажал «Принять», приложение выполняет действие (`claim`): срок уже проверен,
# запись не устареет посреди выполнения. Не дождались решения за CLAIM_TTL — снова `pending`.
STATUSES = ("pending", "accepting", "accepted", "rejected", "expired", "failed")
OPEN_STATUSES = ("pending", "accepting")
DECISIONS = ("accepted", "rejected", "failed")

# Агент не может завалить очередь: столько ждущих предложений от агентов, дальше — отказ.
AGENT_PENDING_LIMIT = 20
# Всего записей в файле; старые решённые уходят первыми.
KEEP_ITEMS = 300
# Ждущее предложение агента без решения устаревает через неделю, запись — через 10 минут:
# «начни запись» через час уже не про этот звонок.
AGENT_TTL = _dt.timedelta(days=7)
RECORDING_TTL = _dt.timedelta(minutes=10)
BRIEF_TTL = _dt.timedelta(hours=3)
CLAIM_TTL = _dt.timedelta(minutes=5)
REASON_LIMIT = 300
TEXT_LIMIT = 200
NAME_LIMIT = 60
TERM_LIMIT = 60
AUTHOR_LIMIT = 40
# Сколько своих предложений Мостик кладёт за одну встречу, по видам.
SCAN_LIMITS = {"action_found": 8, "glossary_term": 5, "speaker_name": 6}

_KEY = re.compile(r"^[0-9a-f]{12}$")


class ProposalError(ValueError):
    """Предложение не принято в очередь: `code` — для конверта MCP, `fix` — что сделать."""

    def __init__(self, code: str, message: str, fix: str | None = None) -> None:
        super().__init__(message)
        self.code = code
        self.message = message
        self.fix = fix


# --- настройка ----------------------------------------------------------------------------

def agent_proposals_enabled() -> bool:
    """«Агент может предлагать действия»: `settings.json → agentContext.proposals`, по умолчанию нет.

    `MOSTIK_PROPOSALS=0` выключает поверх настройки (как `MOSTIK_HOOK` у хука)."""
    if os.environ.get("MOSTIK_PROPOSALS", "").strip().lower() in ("0", "off", "false"):
        return False
    try:
        raw = json.loads((paths.mostik_home() / "settings.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return False
    section = raw.get("agentContext") if isinstance(raw, dict) else None
    return isinstance(section, dict) and section.get("proposals") is True


# --- текст --------------------------------------------------------------------------------

def flat(text: Any, limit: int) -> str:
    """Строка для показа: без переводов строк, управляющих и невидимых знаков, не длиннее `limit`."""
    cleaned = []
    for ch in str(text or ""):
        code = ord(ch)
        if code < 32 or 0x7F <= code < 0xA0 or ch in "\u2028\u2029\u200b\u200e\u200f\u202a\u202b\u202c\u202d\u202e\ufeff":
            cleaned.append(" ")
        else:
            cleaned.append(ch)
    line = " ".join("".join(cleaned).split())
    return line if len(line) <= limit else line[: limit - 1].rstrip() + "…"


def _now() -> _dt.datetime:
    return _dt.datetime.now().astimezone()


def _iso(moment: _dt.datetime) -> str:
    return moment.isoformat(timespec="seconds")


def _parse(value: Any) -> _dt.datetime | None:
    try:
        moment = _dt.datetime.fromisoformat(str(value))
    except (TypeError, ValueError):
        return None
    return moment if moment.tzinfo else moment.astimezone()


# --- файл ---------------------------------------------------------------------------------

def queue_path() -> Path:
    return paths.mostik_home() / "proposals" / "queue.json"


def _read() -> list[dict[str, Any]]:
    try:
        data = json.loads(queue_path().read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return []
    items = data.get("items") if isinstance(data, dict) else None
    return [item for item in items or [] if isinstance(item, dict) and item.get("kind") in KINDS]


def _write(items: list[dict[str, Any]]) -> None:
    path = queue_path()
    tmp = path.with_name(f".{path.name}.{os.getpid()}.tmp")
    tmp.write_text(json.dumps({"schema": SCHEMA, "version": VERSION, "items": items}, ensure_ascii=False,
                              indent=1) + "\n", encoding="utf-8")
    os.chmod(tmp, 0o600)
    tmp.replace(path)


class _Locked:
    """Межпроцессный замок файла очереди: пишут и движок, и отдельный процесс MCP."""

    def __enter__(self) -> list[dict[str, Any]]:
        path = queue_path()
        path.parent.mkdir(parents=True, exist_ok=True)
        self.handle = open(path.with_suffix(".lock"), "a+", encoding="utf-8")
        fcntl.flock(self.handle, fcntl.LOCK_EX)
        return _read()

    def __exit__(self, *exc: Any) -> None:
        fcntl.flock(self.handle, fcntl.LOCK_UN)
        self.handle.close()


def _expire(items: list[dict[str, Any]], now: _dt.datetime) -> bool:
    changed = False
    for item in items:
        if item.get("status") == "accepting":
            claimed = _parse(item.get("claimed")) or now
            if now - claimed <= CLAIM_TTL:
                continue
            # Приложение взяло запись и пропало (вышло, упало): вернуть в ленту, срок — как обычно.
            item["status"] = "pending"
            item.pop("claimed", None)
            changed = True
        if item.get("status") != "pending":
            continue
        created = _parse(item.get("created")) or now
        if item["kind"] == "recording":
            ttl = RECORDING_TTL
        elif item["kind"] == "brief":
            ttl = BRIEF_TTL
        elif item.get("source") == "agent":
            ttl = AGENT_TTL
        else:
            continue
        if now - created > ttl:
            item.update(status="expired", decided=_iso(now))
            changed = True
    return changed


def _prune(items: list[dict[str, Any]]) -> list[dict[str, Any]]:
    if len(items) <= KEEP_ITEMS:
        return items
    pending = [item for item in items if item.get("status") in OPEN_STATUSES]
    decided = [item for item in items if item.get("status") not in OPEN_STATUSES]
    keep = max(0, KEEP_ITEMS - len(pending))
    decided = decided[len(decided) - keep:] if keep else []
    kept = {id(item) for item in pending + decided}
    return [item for item in items if id(item) in kept]


def dedupe_key(kind: str, payload: dict[str, Any]) -> str:
    if kind in ("close_action", "action_found"):
        return f"{kind}:{payload.get('meeting')}:{payload.get('key')}"
    if kind == "glossary_term":
        return f"{kind}:{str(payload.get('canonical', '')).casefold()}:{str(payload.get('heard', '')).casefold()}"
    if kind == "speaker_name":
        return f"{kind}:{payload.get('meeting')}:{payload.get('label')}:{str(payload.get('name', '')).casefold()}"
    if kind == "recording":
        return f"{kind}:{payload.get('action')}"
    return f"{kind}:{payload.get('event', {}).get('id') if isinstance(payload.get('event'), dict) else ''}"


# --- проверка содержимого ---------------------------------------------------------------------

def _meeting(meeting_id: Any) -> Any:
    """Встреча, видимая агенту: чувствительной для очереди нет, как и для MCP."""
    from . import meeting_store as store

    try:
        return store.get(str(meeting_id or ""), with_transcript=False)
    except store.MeetingError as error:
        raise ProposalError(error.code, error.message, "list_meetings") from None


def _task(record: Any, key: Any, task_n: Any) -> dict[str, Any]:
    from . import meeting_store as store

    tasks = store.actions(record)
    if key not in (None, ""):
        key = str(key).strip().lower()
        if not _KEY.match(key):
            raise ProposalError("bad_request", "key: ожидался ключ задачи из open_actions (12 знаков)",
                                "open_actions")
        found = next((task for task in tasks if task["key"] == key), None)
    else:
        try:
            number = int(task_n)
        except (TypeError, ValueError):
            raise ProposalError("bad_request", "нужен key или task_n задачи из open_actions", "open_actions") from None
        found = tasks[number] if 0 <= number < len(tasks) else None
    if found is None:
        raise ProposalError("not_found", "такой задачи во встрече нет", "open_actions")
    return found


def validate(kind: str, arguments: dict[str, Any]) -> tuple[dict[str, Any], str | None]:
    """Аргументы от агента → payload очереди и id встречи. Ошибка — `ProposalError`."""
    if kind == "close_action":
        record = _meeting(arguments.get("meeting_id") or arguments.get("meeting"))
        task = _task(record, arguments.get("task_key") or arguments.get("key"), arguments.get("task_n"))
        if not task["open"]:
            raise ProposalError("conflict", "задача уже закрыта", "open_actions")
        payload = {"meeting": record.id, "meeting_title": flat(record.title, TEXT_LIMIT), "key": task["key"],
                   "task": flat(task["task"], TEXT_LIMIT), "assignee": flat(task.get("assignee"), NAME_LIMIT) or None}
        return payload, record.id
    if kind == "glossary_term":
        from .personal_glossary import clean_pair

        canonical = flat(arguments.get("canonical") or arguments.get("term"), TERM_LIMIT)
        heard = flat(arguments.get("heard"), TERM_LIMIT)
        pair = clean_pair(heard, canonical)
        if pair is None:
            raise ProposalError("bad_request", "canonical: термин из букв, до нескольких слов", None)
        language = arguments.get("language") if arguments.get("language") in ("ru", "en") else None
        return {"canonical": pair[1], "heard": pair[0], "language": language}, None
    if kind == "speaker_name":
        from . import meeting_speakers

        record = _meeting(arguments.get("meeting_id") or arguments.get("meeting"))
        label = flat(arguments.get("label"), NAME_LIMIT)
        name = flat(arguments.get("name"), NAME_LIMIT)
        if not label or not name:
            raise ProposalError("bad_request", "нужны label (метка из get_meeting) и name", "get_meeting")
        if name == meeting_speakers.ME or label == meeting_speakers.ME:
            raise ProposalError("bad_request", "«Я» — дорожка микрофона, её не переименовывают", None)
        try:
            labels = meeting_speakers._system_labels(meeting_speakers.load(record.folder))
        except (meeting_speakers.SpeakerEditError, KeyError):
            labels = set()
        if label not in labels:
            raise ProposalError("not_found", f"во встрече нет говорящего {label!r}", "get_meeting")
        return {"meeting": record.id, "meeting_title": flat(record.title, TEXT_LIMIT), "label": label,
                "name": name}, record.id
    if kind == "recording":
        action = arguments.get("action")
        if action not in ("start", "stop"):
            raise ProposalError("bad_request", "action: start или stop", None)
        return {"action": action}, None
    raise ProposalError("bad_request", f"неизвестный вид предложения {kind!r}", "tools/list")


# --- очередь ------------------------------------------------------------------------------------

def public(item: dict[str, Any]) -> dict[str, Any]:
    """Запись для ответа: без служебного ключа повтора."""
    return {key: value for key, value in item.items() if key != "dedupe"}


def _add(items: list[dict[str, Any]], kind: str, payload: dict[str, Any], *, source: str, meeting: str | None,
         reason: str, author: str | None, now: _dt.datetime, revive: bool) -> tuple[dict[str, Any], bool]:
    """Добавить, если такого ещё нет. `revive` — повтор решённого снова ставится (агент); Мостик не повторяет."""
    key = dedupe_key(kind, payload)
    for item in items:
        if item.get("dedupe") != key:
            continue
        if item.get("status") in OPEN_STATUSES or not revive:
            return item, False
    item = {"id": uuid.uuid4().hex[:12], "kind": kind, "source": source, "status": "pending",
            "created": _iso(now), "decided": None, "meeting": meeting, "payload": payload,
            "reason": flat(reason, REASON_LIMIT) or None, "author": flat(author, AUTHOR_LIMIT) or None,
            "dedupe": key}
    items.append(item)
    return item, True


def propose(kind: str, arguments: dict[str, Any], *, author: str | None = None) -> dict[str, Any]:
    """Предложение агента (MCP): проверка, лимит, повтор не плодит записей. Ничего не выполняет."""
    if kind not in AGENT_KINDS:
        raise ProposalError("bad_request", f"агент не предлагает {kind!r}", "tools/list")
    if not agent_proposals_enabled():
        raise ProposalError("proposals_off", "пользователь не разрешил агенту предлагать действия",
                            "попросите пользователя включить в Mostik: Настройки → Агенты → "
                            "«Агент может предлагать действия»")
    payload, meeting = validate(kind, arguments if isinstance(arguments, dict) else {})
    now = _now()
    with _Locked() as items:
        _expire(items, now)
        waiting = sum(1 for item in items if item.get("source") == "agent" and item.get("status") in OPEN_STATUSES)
        key = dedupe_key(kind, payload)
        duplicate = any(item.get("dedupe") == key and item.get("status") in OPEN_STATUSES for item in items)
        if waiting >= AGENT_PENDING_LIMIT and not duplicate:
            raise ProposalError("too_many", f"уже {waiting} предложений ждут решения пользователя",
                                "list_proposals")
        item, created = _add(items, kind, payload, source="agent", meeting=meeting,
                             reason=str(arguments.get("reason") or ""), author=author, now=now, revive=True)
        _write(_prune(items))
    return {"proposal": public(item), "created": created,
            "note": "Предложение ждёт решения пользователя в окне Mostik; ничего не выполнено."}


def add_from_mostik(kind: str, payload: dict[str, Any], *, meeting: str | None = None, reason: str = "") -> bool:
    """Своё предложение Мостика; решённое раньше (принято или отклонено) не возвращается."""
    now = _now()
    with _Locked() as items:
        _expire(items, now)
        _, created = _add(items, kind, payload, source="mostik", meeting=meeting, reason=reason, author=None,
                          now=now, revive=False)
        if created:
            _write(_prune(items))
    return created


def list_items(*, status: str | None = "pending", meeting: str | None = None, source: str | None = None,
               limit: int = 200) -> list[dict[str, Any]]:
    """Записи, новые первыми. Устаревшие помечаются при чтении. `pending` включает и `accepting`:
    решение ещё не принято, приложение как раз выполняет действие."""
    now = _now()
    with _Locked() as items:
        if _expire(items, now):
            _write(items)
    selected = [item for item in items
                if (status is None or item.get("status") == status
                    or (status == "pending" and item.get("status") in OPEN_STATUSES))
                and (meeting is None or item.get("meeting") == meeting)
                and (source is None or item.get("source") == source)]
    selected.reverse()
    return [public(item) for item in selected[: max(0, int(limit))]]


def _find(items: list[dict[str, Any]], proposal_id: str) -> dict[str, Any]:
    item = next((entry for entry in items if entry.get("id") == proposal_id), None)
    if item is None:
        raise ProposalError("not_found", "такого предложения нет")
    return item


def claim(proposal_id: str) -> dict[str, Any]:
    """«Принять», шаг первый: под замком проверить срок и пометить `accepting`. Только после этого
    приложение выполняет действие — устаревшая «начни запись» не запустит запись (ответ `conflict`)."""
    now = _now()
    with _Locked() as items:
        changed = _expire(items, now)
        item = _find(items, proposal_id)
        if item.get("status") != "pending":
            if changed:
                _write(items)
            raise ProposalError("conflict", f"предложение уже {item.get('status')}")
        item.update(status="accepting", claimed=_iso(now))
        item.pop("detail", None)
        _write(items)
    return public(item)


def release(proposal_id: str, *, detail: str | None = None) -> dict[str, Any]:
    """Действие не выполнилось (запись уже идёт, движок перезапускался): запись снова ждёт в ленте с причиной."""
    now = _now()
    with _Locked() as items:
        _expire(items, now)
        item = _find(items, proposal_id)
        if item.get("status") == "accepting":
            item["status"] = "pending"
            item.pop("claimed", None)
            if detail:
                item["detail"] = flat(detail, TEXT_LIMIT)
            _write(items)
    return public(item)


def decide(proposal_id: str, decision: str, *, detail: str | None = None) -> dict[str, Any]:
    """Решение человека (только из приложения): `accepted` (после `claim` и выполнения), `rejected` или
    `failed` (принятое окончательно невыполнимо). Устаревшее не принимается: `conflict`."""
    if decision not in DECISIONS:
        raise ProposalError("bad_request", f"decision: одно из {', '.join(DECISIONS)}")
    now = _now()
    with _Locked() as items:
        changed = _expire(items, now)
        item = _find(items, proposal_id)
        if item.get("status") not in OPEN_STATUSES:
            if changed:
                _write(items)
            raise ProposalError("conflict", f"предложение уже {item.get('status')}")
        item.update(status=decision, decided=_iso(now))
        item.pop("claimed", None)
        if detail:
            item["detail"] = flat(detail, TEXT_LIMIT)
        _write(items)
    return public(item)


def counts() -> dict[str, int]:
    pending = list_items(status="pending", limit=KEEP_ITEMS)
    return {"pending": len(pending), "agent": sum(1 for item in pending if item.get("source") == "agent")}


# --- после расшифровки: что Мостик предлагает сам ---------------------------------------------------

_TERM = re.compile(r"(?<![\w-])([A-Za-z][A-Za-z0-9]*(?:[-.][A-Za-z0-9]+)*)(?![\w-])")


def term_candidates(texts: Iterable[str], known: Iterable[str], limit: int = SCAN_LIMITS["glossary_term"]) -> list[str]:
    """Термины латиницей, которых нет в словаре: аббревиатуры (`CRM`), слова с заглавной и цифрами
    (`GigaAM`, `S3`), прозвучавшие хотя бы дважды. Обычные английские слова — мимо."""
    from . import wordlists

    known_folded = {str(word).casefold() for word in known}
    counts_: dict[str, int] = {}
    shown: dict[str, str] = {}
    for text in texts:
        for match in _TERM.finditer(str(text or "")):
            word = match.group(1)
            if len(word) < 2 or len(word) > TERM_LIMIT:
                continue
            folded = word.casefold()
            if folded in known_folded or wordlists.is_common(word) or wordlists.is_plain_english(word):
                continue
            # Термином считаем только то, что отличается от обычного слова формой.
            if not (any(ch.isdigit() for ch in word) or sum(ch.isupper() for ch in word) >= 2
                    or (word[0].isupper() and any(ch.isupper() for ch in word[1:]))
                    or (word.isupper() and len(word) >= 2)):
                continue
            counts_[folded] = counts_.get(folded, 0) + 1
            shown.setdefault(folded, word)
    ranked = sorted((folded for folded, count in counts_.items() if count >= 2), key=lambda f: (-counts_[f], f))
    return [shown[folded] for folded in ranked[:limit]]


def scan_meeting(meeting_id: str, *, glossary: Iterable[str] = ()) -> dict[str, int]:
    """Найти предложения по готовой встрече: задачи из сводки, новые термины, имена по подсказкам.

    Ничего не меняет во встрече. Повторный вызов не дублирует записи и не возвращает отклонённое."""
    from . import meeting_speakers
    from . import meeting_store as store

    try:
        record = store.get(meeting_id, with_transcript=True)
    except store.MeetingError:
        return {}  # чувствительная или пропавшая встреча — предложений нет
    title = flat(record.title, TEXT_LIMIT)
    added = {"action_found": 0, "glossary_term": 0, "speaker_name": 0}
    for task in store.actions(record):
        if added["action_found"] >= SCAN_LIMITS["action_found"]:
            break
        if not task["open"]:
            continue
        payload = {"meeting": record.id, "meeting_title": title, "key": task["key"],
                   "task": flat(task["task"], TEXT_LIMIT), "assignee": flat(task.get("assignee"), NAME_LIMIT) or None,
                   "due": flat(task.get("due"), NAME_LIMIT) or None}
        if add_from_mostik("action_found", payload, meeting=record.id):
            added["action_found"] += 1
    texts = [turn.get("text", "") for turn in store.turns(record)]
    for term in term_candidates(texts, glossary):
        payload = {"canonical": term, "heard": "", "language": record.language if record.language in ("ru", "en") else None,
                   "meeting": record.id, "meeting_title": title}
        if add_from_mostik("glossary_term", payload, meeting=record.id):
            added["glossary_term"] += 1
    try:
        document = meeting_speakers.load(record.folder)
    except Exception:  # noqa: BLE001 — нет расшифровки с метками: имён не предлагаем
        document = {}
    names = document.get("speaker_names") if isinstance(document.get("speaker_names"), dict) else {}
    sources = document.get("speaker_name_sources") if isinstance(document.get("speaker_name_sources"), dict) else {}
    hints = document.get("speaker_hints") if isinstance(document.get("speaker_hints"), dict) else {}
    labels = meeting_speakers._system_labels(document) if document else set()
    for label, candidates in sorted(hints.items()):
        if added["speaker_name"] >= SCAN_LIMITS["speaker_name"]:
            break
        if label not in labels or sources.get(label) == "manual":
            continue
        options = [flat(name, NAME_LIMIT) for name in (candidates if isinstance(candidates, list) else [candidates])]
        options = [name for name in options if name and name != meeting_speakers.ME and name != names.get(label)]
        if not options:
            continue
        payload = {"meeting": record.id, "meeting_title": title, "label": flat(label, NAME_LIMIT), "name": options[0],
                   "others": options[1:3]}
        if add_from_mostik("speaker_name", payload, meeting=record.id):
            added["speaker_name"] += 1
    return added


def add_brief(brief: dict[str, Any]) -> bool:
    """Бриф перед встречей календаря — в ту же ленту, тихо (решение «Скрыть» или «Открыть»)."""
    event = brief.get("event") if isinstance(brief.get("event"), dict) else {}
    points = [{"kind": str(point.get("kind") or ""), "text": flat(point.get("text"), 400),
               "meeting": point.get("meeting")} for point in brief.get("points") or [] if isinstance(point, dict)]
    if not event.get("id") or not points:
        return False
    payload = {"event": {"id": str(event["id"]), "title": flat(event.get("title"), TEXT_LIMIT),
                         "start": event.get("start")},
               "points": points,
               "related": [str(ref.get("id")) for ref in brief.get("related") or []
                           if isinstance(ref, dict) and ref.get("id")][:5]}
    return add_from_mostik("brief", payload)


# --- команда движка `proposals` (из приложения) -------------------------------------------------

def _known_terms(engine: Any) -> list[str]:
    personal = getattr(engine, "personal", None)
    try:
        entries = personal.list() if personal is not None else []
    except Exception:  # noqa: BLE001 — словарь не прочитался: сравниваем с пустым
        entries = []
    known: list[str] = []
    for entry in entries:
        known.append(str(entry.get("canonical") or ""))
        known.extend(str(alias) for alias in entry.get("aliases") or [])
    return known


def apply_decision(item: dict[str, Any]) -> None:
    """Что решение меняет в данных движка: отметка задачи (`task_state`, как кнопки «Сделано» / «Снято»).

    Остальные виды выполняет приложение своим обычным кодом до того, как сообщить решение."""
    from . import task_state

    payload = item.get("payload") or {}
    if item["kind"] == "close_action" and item["status"] == "accepted":
        task_state.set_status(str(payload.get("meeting")), str(payload.get("key")), "done")
    elif item["kind"] == "action_found" and item["status"] == "rejected":
        task_state.set_status(str(payload.get("meeting")), str(payload.get("key")), "dropped")


def handle(engine: Any, command: dict) -> None:
    """`proposals {op: list | claim | release | decide | scan | brief}` — решения принимает только приложение.

    | op | поля | ответ |
    |---|---|---|
    | `list` | `status` (по умолчанию pending; `all` — все), `meeting`, `limit` | `{items, counts}` |
    | `claim` | `proposal` | `{item}` со статусом `accepting`; устаревшее — ошибка `conflict` |
    | `release` | `proposal`, `detail` | `{item}` — снова `pending`, причина в `detail` |
    | `decide` | `proposal`, `decision: accepted | rejected | failed`, `detail` | `{item}` |
    | `scan` | `meeting` | `{added}` — предложения Мостика по готовой встрече |
    | `brief` | `event {id, title, start, attendees}` или готовый `brief` | `{added}` — бриф в ленту |
    """
    import threading

    from . import crash_report

    command_id = command.get("id")
    op = command.get("op") or "list"

    def job() -> None:
        try:
            if op == "list":
                status = command.get("status", "pending")
                items = list_items(status=None if status == "all" else status, meeting=command.get("meeting"),
                                   limit=int(command.get("limit") or 200))
                engine.reply(command_id, items=items, counts=counts())
            elif op == "claim":
                engine.reply(command_id, item=claim(str(command.get("proposal") or "")))
            elif op == "release":
                engine.reply(command_id, item=release(str(command.get("proposal") or ""),
                                                      detail=command.get("detail")))
            elif op == "decide":
                item = decide(str(command.get("proposal") or ""), str(command.get("decision") or ""),
                              detail=command.get("detail"))
                apply_decision(item)
                engine.reply(command_id, item=item)
            elif op == "scan":
                engine.reply(command_id, added=scan_meeting(str(command.get("meeting") or ""),
                                                            glossary=_known_terms(engine)))
            elif op == "brief":
                brief = command.get("brief")
                event = command.get("event")
                if not isinstance(brief, dict) and isinstance(event, dict):
                    from . import archive

                    brief = archive.brief(event, language="en" if command.get("language") == "en" else "ru")
                engine.reply(command_id, added=add_brief(brief) if isinstance(brief, dict) else False)
            else:
                raise ProposalError("bad_request", f"op: list, claim, release, decide, scan или brief, а не {op!r}")
        except ProposalError as error:
            engine.error(error.code, error.message, command_id=command_id)

    threading.Thread(target=crash_report.answered(engine, command_id, job), name="mostik-proposals",
                     daemon=True).start()
