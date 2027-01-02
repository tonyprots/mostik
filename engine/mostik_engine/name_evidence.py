"""Подсказки имён из разных источников → одно имя у метки или честное «Собеседник N».

Каждый способ узнать говорящего (окно звонка, видео, календарь, разговор, голос) сам имён не ставит,
а отдаёт подсказки `NameEvidence`: чей голос, какое имя, откуда, насколько уверенно. Решает `decide`.

Правило. Неверное имя хуже, чем «Собеседник 1»:
1. Имя, которое поставил человек (`manual`), и «Я» не меняются. Отклонённое человеком не возвращается.
2. Увиденное (говорящий подписан в окне, субтитрах, на видео) главнее догадок (календарь, состав,
   разговор, голос). Два увиденных спорят без явного перевеса — имени нет.
3. Независимые догадки об одном имени складываются, из одной семьи берётся сильнейшая.
   Догадка ставит имя при уверенности от `APPLY` и перевесе `LEAD` над другим именем.
4. Голос в одиночку имени не ставит никогда: только вместе с другим источником.
5. Если приглашённые известны, догадка об имени не из списка остаётся подсказкой.
6. Отказ («это точно не он») снимает догадку, а увиденное — только при уверенности от `APPLY`.
7. Одно имя у двух меток оставляем источникам, которые видят весь звонок. Догадку по разговору
   или голосу получает более уверенная метка, при равенстве — никто.
Всё, что имени не поставило, уходит в `speaker_hints` («возможно, это …»).

Расшифровка ещё собирается — `meeting.py` зовёт `decide`; готова — источник зовёт `submit(folder, …)`.
"""
from __future__ import annotations

from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any, Iterable

from .speaker_timeline import same_person

ME = "Я"
APPLY = 0.85
LEAD = 0.25
HINT = 0.3
VOICE_ALONE = 0.7
# Уверенность источников, которые не считают её сами.
DEFAULT = {"captions": 0.95, "video": 0.95, "window": 0.95, "roster": 0.9, "calendar": 0.85,
           "context": 0.85, "voice": VOICE_ALONE}
SEEN = {"window", "captions", "video"}
# Одно имя на нескольких метках допустимо: источник видит, что собеседник один.
WHOLE_CALL = SEEN | {"roster", "calendar"}
FINAL = {"manual", "owner_voice"}
# Словами вместо числа: high ставит имя само, medium и low — только подсказка или вклад в общую уверенность.
LEVELS = {"high": APPLY, "medium": 0.6, "low": 0.35}


@dataclass(frozen=True)
class NameEvidence:
    """Одна подсказка. `label` — метка диаризации («Собеседник 2»), не показанное имя."""
    label: str
    name: str
    source: str  # как в `speaker_name_sources`: zoom, video:meet, calendar, context, voice, …
    confidence: float  # 0…1 — вероятность, что имя верное
    why: str = ""  # коротко, почему: «обращение и ответ, 3 раза»
    denies: bool = False  # источник уверен, что это НЕ этот человек

    def to_dict(self) -> dict[str, Any]:
        item = asdict(self)
        item["confidence"] = round(self.confidence, 2)
        for key in ("why", "denies"):
            if not item[key]:
                del item[key]
        return item


@dataclass
class Decision:
    named: dict[str, NameEvidence] = field(default_factory=dict)
    hints: dict[str, list[str]] = field(default_factory=dict)


def family(source: str) -> str:
    """Семья источника: внутри неё подсказки зависимы и друг друга не усиливают."""
    source = source.casefold()
    method = source.split(":", 1)[1] if ":" in source else source
    if source.startswith("captions"):
        return "captions"
    if source.startswith("video"):
        return "video"
    for name in ("context", "voice"):
        if source.startswith(name):
            return name
    if "calendar" in method or "title" in method:
        return "calendar"
    if "roster" in method or "count" in method:
        return "roster"
    return "window"


def evidence(label: str, name: str, source: str, confidence: float | str | None = None, why: str = "",
             *, denies: bool = False) -> NameEvidence:
    """Подсказка: уверенность числом, словом (`LEVELS`) или по умолчанию для семьи источника."""
    value = DEFAULT[family(source)] if confidence is None else LEVELS.get(confidence, confidence)  # type: ignore[arg-type]
    return NameEvidence(label, " ".join(str(name).split()), source, max(0.0, min(1.0, float(value))), why, denies)


def _key(name: str) -> str:
    return " ".join(name.split()).casefold()


def _same(a: str, b: str) -> bool:
    return _key(a) == _key(b) or same_person(a, b)


def _canonical(name: str, attendees: list[str]) -> str | None:
    """Строка календаря для имени, в том числе уменьшительного. Двое подходят — None."""
    from .speaker_context import _canonical as by_diminutive

    exact = [person for person in attendees if _key(person) == _key(name)]
    if exact:
        return exact[0]
    matches = [person for person in attendees if same_person(name, person)]
    if matches:
        return matches[0] if len(matches) == 1 else None
    # Фамилия названа и её в календаре нет — это другой человек, даже если имя то же.
    if len(name.split()) > 1:
        return None
    spoken = by_diminutive(name, attendees)
    same_first = [person for person in attendees if spoken and person.split()[0] == spoken.split()[0]]
    return spoken if len(same_first) == 1 else None


@dataclass
class _Candidate:
    name: str
    items: list[NameEvidence]
    invited: bool

    @property
    def seen(self) -> bool:
        return any(family(item.source) in SEEN for item in self.items)

    @property
    def score(self) -> float:
        best: dict[str, float] = {}
        for item in self.items:
            kind = family(item.source)
            best[kind] = max(best.get(kind, 0.0), item.confidence)
        if set(best) == {"voice"}:
            return min(VOICE_ALONE, best["voice"])
        miss = 1.0
        for value in best.values():
            miss *= 1.0 - value
        return 1.0 - miss

    @property
    def lead(self) -> NameEvidence:
        """Подсказка, от имени которой ставим: увиденное, затем сильнейшая; голос — последним."""
        return max(self.items, key=lambda item: (family(item.source) in SEEN, family(item.source) != "voice",
                                                 item.confidence))


def decide(items: Iterable[NameEvidence], *, attendees: Iterable[str] = (), own: Iterable[str] = (),
           rejected: Iterable[tuple[str, str]] = ()) -> Decision:
    """Подсказки всех источников → имена и кандидаты. `attendees` — приглашённые, кроме меня."""
    people = [" ".join(name.split()) for name in attendees if name and name.strip()]
    mine = [name for name in own if name and name.strip()]
    refused = list(rejected)
    by_label: dict[str, list[_Candidate]] = {}
    denied: list[NameEvidence] = []
    for item in items:
        if item.denies:
            denied.append(item)
            continue
        if not item.label or item.label == ME or not item.name or item.name == ME or item.confidence <= 0:
            continue
        canonical = _canonical(item.name, people) if people else None
        name = canonical or item.name
        if canonical is None and any(_same(item.name, me) for me in mine):
            continue
        if any(label == item.label and _same(name, other) for label, other in refused):
            continue
        group = by_label.setdefault(item.label, [])
        known = next((c for c in group if _key(c.name) == _key(name)), None) or next(
            (c for c in group if _same(c.name, name)), None)
        if known:
            known.items.append(item)
        else:
            group.append(_Candidate(name, [item], canonical is not None or not people))

    winners: dict[str, _Candidate] = {}
    for label, group in by_label.items():
        # Сортировка устойчивая: порядок подсказок — порядок источников.
        ranked = sorted(group, key=lambda c: (c.seen, c.score), reverse=True)
        best, rivals = ranked[0], ranked[1:]
        if best.score < APPLY or not (best.seen or best.invited):
            continue
        against = max((item.confidence for item in denied if item.label == label and (
            _same(item.name, best.name) or (people and _canonical(item.name, people) == best.name))), default=0.0)
        if against >= (APPLY if best.seen else 0.5):
            continue
        # Догадка увиденному не соперник.
        if any(rival.seen == best.seen and best.score - rival.score < LEAD for rival in rivals):
            continue
        winners[label] = best

    for label, best in list(winners.items()):
        if label not in winners or any(family(i.source) in WHOLE_CALL for i in best.items):
            continue
        twins = [(other, c) for other, c in winners.items() if other != label and _same(c.name, best.name)]
        if any(c.seen or any(family(i.source) in WHOLE_CALL for i in c.items) or best.score - c.score < LEAD
               for _, c in twins):
            weak = [other for other, c in twins
                    if not any(family(i.source) in WHOLE_CALL for i in c.items) and c.score - best.score < LEAD]
            for other in [label, *weak]:
                winners.pop(other, None)

    decision = Decision()
    for label, group in by_label.items():
        winner = winners.get(label)
        if winner:
            lead = winner.lead
            decision.named[label] = NameEvidence(label, winner.name, lead.source, winner.score, lead.why)
        names = [c.name for c in sorted(group, key=lambda c: -c.score) if c is not winner and c.score >= HINT]
        if names:
            decision.hints[label] = names
    return decision


# --- готовая расшифровка --------------------------------------------------------------------

def stored(document: dict[str, Any]) -> list[NameEvidence]:
    """Подсказки из `speaker_evidence`; имена старых расшифровок — подсказки своего источника."""
    result = []
    for item in document.get("speaker_evidence") or []:
        try:
            result.append(NameEvidence(str(item["label"]), str(item["name"]), str(item["source"]),
                                       float(item["confidence"]), str(item.get("why") or ""), bool(item.get("denies"))))
        except (KeyError, TypeError, ValueError):
            continue
    sources = document.get("speaker_name_sources") or {}
    for label, name in (document.get("speaker_names") or {}).items():
        source = sources.get(label)
        if source and source not in FINAL and not any(i.label == label and _same(i.name, name) for i in result):
            result.append(evidence(label, name, source))
    return result


def reject(document: dict[str, Any], label: str, name: str) -> None:
    """Человек убрал имя или ответил «Не он»: для этой метки его больше не ставим."""
    items = document.setdefault("speaker_names_rejected", [])
    entry = {"label": label, "name": name}
    if name and entry not in items:
        items.append(entry)


def submit(folder: Path, items: Iterable[NameEvidence], *, attendees: Iterable[str] | None = None,
           own: Iterable[str] = ()) -> Decision:
    """Добавить подсказки к готовой расшифровке и пересчитать имена. Новые подсказки источника
    по метке заменяют его прежние. Возвращает решение по меткам, которые можно менять."""
    from . import meeting_folder, meeting_speakers, speaker_context

    folder = Path(folder)
    fresh = list(items)
    with meeting_folder.transcript_lock(folder):
        document = meeting_speakers.load(folder)
        invited, own_names = speaker_context.people(document, meeting_folder.read_manifest(folder) or {})
        people = list(attendees) if attendees is not None else invited
        labels = set(meeting_speakers._labels_in_order(document))
        fresh = [item for item in fresh if item.label in labels]
        replaced = {(item.label, item.source) for item in fresh}
        every = [item for item in stored(document)
                 if item.label in labels and (item.label, item.source) not in replaced] + fresh
        names = document.get("speaker_names") or {}
        sources = document.get("speaker_name_sources") or {}
        # Имя без источника — из старой расшифровки, его мог поставить человек: не трогаем.
        final = {label for label, name in names.items() if name == ME or sources.get(label) in FINAL or not sources.get(label)}
        refused = [(str(item.get("label")), str(item.get("name"))) for item in document.get("speaker_names_rejected") or []]
        decision = decide([item for item in every if item.label not in final], attendees=people,
                          own=[*own, *own_names], rejected=refused)
        # Имя уже у метки, которую назвал человек: догадка второй метке его не отдаёт.
        for label, chosen in list(decision.named.items()):
            if family(chosen.source) not in SEEN and any(_same(names[other], chosen.name) for other in final if other in names):
                del decision.named[label]
                decision.hints.setdefault(label, []).insert(0, chosen.name)
        document["speaker_evidence"] = [item.to_dict() for item in every]
        document["speaker_hints"] = {**{label: value for label, value in (document.get("speaker_hints") or {}).items()
                                        if label not in {item.label for item in every}}, **decision.hints}
        if not document["speaker_hints"]:
            del document["speaker_hints"]
        # Имена ставим все разом и без слияния меток (`rename` слил бы тёзок): решение можно пересмотреть.
        names = dict(names)
        voices = document.get("voices") if isinstance(document.get("voices"), dict) else {}
        for label in sorted({item.label for item in every} - final):
            chosen = decision.named.get(label)
            if chosen:
                names[label] = chosen.name
                if voices.get("suggestions"):
                    voices["suggestions"] = [s for s in voices["suggestions"] if s.get("label") != label]
            else:
                names.pop(label, None)
            document["speaker_names"] = names
            meeting_speakers._set_name_source(document, label, chosen.source if chosen else None)
            meeting_speakers._redisplay(document, label)
        meeting_speakers.save(folder, document)
    return decision
