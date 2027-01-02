"""Имя собеседника из календаря: когда ему верить, а когда только предложить.

Раньше хватало двух условий: один голос на дорожке звонка и один приглашённый, кроме меня. Но событие
бывает чужим (звонок вне календаря, пока идёт другая встреча), прийти может не тот или не один.
Неверное имя хуже, чем «Собеседник 1», поэтому имя ставится само, только если сошлось всё:

1. приглашённый, кроме меня, ровно один (боты-протоколисты не в счёт, адрес рассылки — не человек);
2. событию можно верить: найдено по коду звонка, по названию или выбрано человеком, а найденное
   только по времени — началось вместе с записью и было единственным в это время;
3. голос на дорожке звонка один;
4. окно звонка не спорит: там не больше двух человек и нет другого имени.

Не сошлось что-то одно — имя идёт слабой подсказкой («Возможно: …»). Имя по всем источникам выбирает
`name_evidence.decide`, здесь — только то, что говорит календарь. Событие, которому нельзя верить
(`Event.trusted` — нет), не сверяет и догадки окна звонка: чужой список приглашённых их не отменяет.
"""
from __future__ import annotations

import datetime as _dt
import re
from dataclasses import dataclass, field
from typing import Any, Iterable

from . import speaker_timeline as timeline
from .name_evidence import NameEvidence, evidence
from .speaker_context import _DIMINUTIVES, to_cyrillic

SOURCE = "calendar"
# Найденному только по времени событию верим, если запись началась не раньше и не позже этого от его начала.
EARLY_S = 10 * 60
LATE_S = 15 * 60
DOUBTS = ("rivals", "off_time", "other_person")
STRONG_MATCHES = ("call_id", "title", "manual")

_BOT = re.compile(r"note[\s._-]?taker|fireflies|\botter\b|read\.ai|\bfathom\b|tl;?dv|\bmeetgeek\b|\bnoreply\b|no-reply",
                  re.IGNORECASE)
_LIST_WORDS = {"all", "team", "everyone", "group", "dept", "department", "office", "staff", "все", "всем",
               "команда", "группа", "отдел", "рассылка"}


@dataclass(frozen=True)
class Event:
    """Событие этой встречи: приглашённые, кроме меня, и насколько ему верить."""
    others: list[str] = field(default_factory=list)
    trusted: bool = True
    reason: str = ""


@dataclass(frozen=True)
class Decision:
    """Что календарь говорит об именах. `names` — можно ставить, `hints` — только предлагать.
    `reason` — короткий код: почему так (журнал, `why` подсказки)."""
    names: dict[str, str] = field(default_factory=dict)
    hints: dict[str, list[str]] = field(default_factory=dict)
    reason: str = ""

    def evidence(self) -> list[NameEvidence]:
        """Для общего правила `name_evidence.decide`. Сомнительному событию веры меньше, чем неполной
        картине: «голосов два» вместе с голосовой памятью даст имя, чужое событие — нет."""
        level = "low" if self.reason in DOUBTS else "medium"
        return [*(evidence(label, name, SOURCE, "high", self.reason) for label, name in self.names.items()),
                *(evidence(label, name, SOURCE, level, self.reason)
                  for label, names in self.hints.items() for name in names)]


# --- приглашённые --------------------------------------------------------------------------

def is_bot(name: str) -> bool:
    return bool(_BOT.search(name))


def is_list(name: str) -> bool:
    """Рассылка или группа («team@…», «Команда продукта»): сколько за ней людей, неизвестно."""
    words = re.split(r"[\s._+-]+", name.split("@")[0].casefold())
    return any(word in _LIST_WORDS for word in words)


def display(name: str) -> str:
    """Имя для расшифровки. Google часто отдаёт только почту: «petr.ivanov@…» → «Petr Ivanov»;
    из логина без точки имени не выдумываем — остаётся логин."""
    name = " ".join(name.split())
    if "@" not in name or " " in name:
        return name
    login = name.split("@")[0]
    parts = [part for part in re.split(r"[._]+", login) if part]
    if len(parts) == 2 and all(len(part) > 1 and part.replace("-", "").isalpha() for part in parts):
        return " ".join(part[:1].upper() + part[1:] for part in parts)
    return login or name


def _full_names(word: str) -> set[str]:
    """Полные имена, которым может принадлежать слово: «Ваня» и «Ivan» → {«иван»}. Незнакомое — само слово."""
    word = to_cyrillic(word).replace("ё", "е")
    found = {key.replace("ё", "е") for key, forms in _DIMINUTIVES.items()
             if word.startswith(key.replace("ё", "е"))
             or any(word.startswith(form.replace("ё", "е")) and len(word) <= len(form) + 2 for form in forms)}
    return found or {word}


def same_human(a: str, b: str) -> bool:
    """`same_person` плюс уменьшительные: «Петя Иванов» и «Пётр Иванов», «Ксюша» и «Ксения Орлова»."""
    a, b = display(a), display(b)
    left, right = a.split(), b.split()
    if not left or not right:
        return False
    first = bool(_full_names(left[0]) & _full_names(right[0]))
    if len(left) > 1 and len(right) > 1:
        mine, other = timeline._skeleton(left[-1]), timeline._skeleton(right[-1])
        if mine and other and min(len(mine), len(other)) == 1:
            return first and mine[0] == other[0]  # Zoom подписывает и «Павел К.»
        return timeline.same_person(a, b) or (first and bool(mine) and mine == other)
    return timeline.same_person(a, b) or first


def invited(attendees: Iterable[dict[str, Any]], own: Iterable[str]) -> list[str]:
    """Приглашённые, кроме меня и ботов. Я — с пометкой `self` или под своим именем из Настроек."""
    own = [name for name in own if name]
    result: list[str] = []
    for item in attendees:
        name = item["name"]
        if item.get("self") or is_bot(name) or any(name.casefold() == me.casefold() for me in own):
            continue
        result.append(name)
    # Своё имя в другом написании («Anton Petrov», почта) — только когда кто-то ещё остаётся:
    # единственный приглашённый с моим именем — скорее тёзка, чем я.
    rest = [name for name in result if not any(timeline.same_person(display(name), me) for me in own)]
    return rest or result


# --- событие -------------------------------------------------------------------------------

def _time(value: Any) -> _dt.datetime | None:
    try:
        moment = _dt.datetime.fromisoformat(str(value).replace("Z", "+00:00"))
    except ValueError:
        return None
    return moment.astimezone()


def doubt(manifest: dict[str, Any] | None) -> str:
    """Почему событию нельзя верить; пусто — можно. Сомнения бывают только у найденного по времени."""
    calendar = (manifest or {}).get("calendar")
    if not isinstance(calendar, dict) or calendar.get("match") in STRONG_MATCHES:
        return ""
    rivals = calendar.get("rivals")
    if isinstance(rivals, int) and rivals > 0:
        return "rivals"  # в это же время шло другое событие: которое из них — неизвестно
    begun, start = _time((manifest or {}).get("started")), _time(calendar.get("start"))
    if begun and start:
        late = (begun - start).total_seconds()
        if late < -EARLY_S or late > LATE_S:
            return "off_time"
    return ""


def _seen(events: list[dict[str, Any]], own: Iterable[str]) -> tuple[list[str], bool]:
    """Кого видно в окне звонка за всю встречу, кроме меня, и узнано ли, кто из них я."""
    mine = [*own, *(name for event in events for name in event.get("self") or [])]
    found: dict[str, str] = {}
    known = False
    for event in events:
        for name in [*(event.get("present") or []), *(event.get("active") or [])]:
            if timeline._is_mine(name, mine):
                known = True
            else:
                found.setdefault(timeline._key(name), name)
    return list(found.values()), known or any(event.get("self") for event in events)


def read_event(attendees: list[dict[str, Any]], manifest: dict[str, Any] | None,
               events: list[dict[str, Any]], own: Iterable[str]) -> Event:
    own = list(own)
    others = [display(name) for name in invited(attendees, own)]
    if not others:
        return Event()
    reason = doubt(manifest)
    calendar = (manifest or {}).get("calendar")
    weak = isinstance(calendar, dict) and calendar.get("match") == "time"
    seen, self_known = _seen(events, own)
    if any(same_human(person, name) for person in others for name in seen):
        return Event(others)  # приглашённый виден в окне звонка — событие то самое
    if reason:
        return Event(others, False, reason)
    if weak and self_known and len(seen) == 1 and timeline._name_like(seen[0]):
        return Event(others, False, "other_person")  # в окне один собеседник, и он не из события
    return Event(others)


# --- решение -------------------------------------------------------------------------------

def _voices(turns: list[dict[str, Any]]) -> dict[str, float]:
    result: dict[str, float] = {}
    for turn in turns:
        if turn.get("source") != "system" or not turn.get("label"):
            continue
        for part in str(turn["label"]).split(" + "):
            result[part] = result.get(part, 0.0) + max(0.0, float(turn["end"]) - float(turn["start"]))
    return result


def decide(turns: list[dict[str, Any]], event: Event, events: list[dict[str, Any]], *,
           own: Iterable[str] = (), named: dict[str, str] | None = None) -> Decision:
    """Имя или подсказка для меток без имени. `named` — что уже поставили окно звонка и субтитры."""
    named = named or {}
    voices = _voices(turns)
    free = [label for label in voices if label not in named]
    if not free or not event.others:
        return Decision()
    left = [name for name in event.others if not any(same_human(name, taken) for taken in named.values())]
    if len(left) != 1 or is_list(left[0]):
        return Decision(reason="not_one_invited")
    person = left[0]
    if len(event.others) > 1:
        # Группа, где остался один голос и один приглашённый: вероятно, он, но мог прийти и гость.
        if event.trusted and len(free) == 1 and len(event.others) == len(named) + 1:
            return Decision(hints={free[0]: [person]}, reason="last_one_left")
        return Decision(reason="group")
    main = max(free, key=lambda label: voices[label])
    hint = {main: [person]}
    if not event.trusted:
        return Decision(hints=hint, reason=event.reason)
    if named:
        return Decision(reason="call_window_named")  # приглашён один, а окно уже назвало другого
    if len(voices) != 1:
        return Decision(hints=hint, reason="many_voices")
    if timeline.max_count(events) > 2:
        return Decision(hints=hint, reason="many_people")
    seen, self_known = _seen(events, own)
    matching = [name for name in seen if same_human(name, person)]
    if len(seen) > 1 and (self_known or len(seen) > 2 or not matching):
        return Decision(hints=hint, reason="many_people")
    if seen and not matching and self_known:
        return Decision(hints=hint, reason="other_person")
    return Decision(names={main: person}, reason="one_on_one")
