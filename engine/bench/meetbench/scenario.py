"""План синтетической встречи — без звука, детерминированно по зерну.

Здесь решается всё, что потом станет звуком и эталоном: состав встречи, голоса из датасетов,
имена, очередь реплик с паузами, наложениями и перебиваниями, короткие реплики, искажения
звонка (кодек, АРУ, эхо, уход часов), лента активного говорящего и календарь.

Все случайности — из `random.Random`, засеянного строкой: одинаковое зерно и одинаковые
клипы дают тот же план байт в байт (это проверяет тест).
"""
from __future__ import annotations

import random
from dataclasses import asdict, dataclass, field
from typing import Any, Sequence

OWNER = "owner"

# Состав корпуса по умолчанию: (участников вместе со мной, минут, эхо, лента окна звонка).
# Лента: zoom / meet — пометка «говорит» с именами; telemost-desktop — только счётчик и
# название окна; none — ленты нет, имена только из календаря.
LAYOUT: tuple[tuple[int, float, bool, str], ...] = (
    (2, 3.5, False, "zoom"),
    (2, 3.5, True, "telemost-desktop"),
    (2, 4.0, False, "none"),
    (2, 3.5, True, "meet"),
    (3, 4.0, False, "zoom"),
    (3, 4.5, True, "meet"),
    (3, 4.0, False, "telemost-desktop"),
    (3, 5.0, True, "zoom"),
    (5, 5.0, False, "zoom"),
    (5, 5.5, True, "meet"),
    (5, 6.0, False, "telemost-desktop"),
    (5, 5.0, True, "none"),
)

APPS = {"zoom": "Zoom", "meet": "Google Meet", "telemost-desktop": "Телемост", "none": "Телемост"}

# Выдуманные имена (частые, без отсылок к настоящим людям): (имя, фамилия, пол).
FIRST_MALE = ("Алексей", "Дмитрий", "Сергей", "Михаил", "Николай", "Павел", "Игорь", "Роман",
              "Виктор", "Олег", "Григорий", "Степан", "Тимофей", "Фёдор", "Глеб", "Аркадий")
FIRST_FEMALE = ("Мария", "Елена", "Ольга", "Наталья", "Ирина", "Татьяна", "Светлана", "Дарья",
                "Ксения", "Полина", "Вероника", "Алиса", "Валерия", "Лидия", "Юлия", "Галина")
LAST_MALE = ("Соколов", "Морозов", "Волков", "Лебедев", "Козлов", "Новиков", "Зайцев", "Павлов",
             "Семёнов", "Голубев", "Виноградов", "Богданов", "Воробьёв", "Фролов", "Белов", "Крылов")
TOPICS = ("Синк по бюджету", "Планирование спринта", "Обзор релиза", "Ретро команды", "Разбор метрик",
          "Демо прототипа", "Обсуждение найма", "Подготовка к запуску")


def _last(last_male: str, gender: str) -> str:
    if gender != "female":
        return last_male
    return last_male[:-1] + "а" if last_male.endswith("й") else last_male + "а"


@dataclass(frozen=True)
class ClipRef:
    """Клип для плана: только то, что нужно для времени и эталона."""

    key: str
    duration: float
    text: str
    short: bool


@dataclass
class Spec:
    index: int
    participants: int
    minutes: float
    echo: bool
    ribbon: str
    app: str
    codec_kbps: int
    agc_db: float  # наибольшее усиление АРУ
    drift_s_per_hour: float  # со знаком: часы микрофона быстрее (+) или медленнее (−)
    mic_offset_s: float  # микрофон стартовал позже системной дорожки
    echo_delay_ms: float
    echo_atten_db: float
    echo_rt60_s: float
    calendar_quirk: str  # exact | extra | missing

    @property
    def meeting_id(self) -> str:
        return f"2026-12-{1 + self.index % 28:02d}-{10 + self.index % 9:02d}{(7 * self.index) % 60:02d}00"


@dataclass
class Person:
    pid: str  # owner | r1 | r2 …
    name: str  # полное имя (как в календаре)
    ribbon_name: str  # как подписана плитка в окне звонка
    voice: str  # идентификатор голоса датасета (speaker_tag) или fleurs+cv для «Я»
    gender: str
    role: str  # owner | remote


@dataclass
class Placement:
    clip: str  # ключ клипа
    start: float
    duration: float
    text: str

    @property
    def end(self) -> float:
        return self.start + self.duration


@dataclass
class Turn:
    speaker: str  # pid
    placements: list[Placement]
    kind: str  # long | short | backchannel

    @property
    def start(self) -> float:
        return self.placements[0].start

    @property
    def end(self) -> float:
        return max(p.end for p in self.placements)

    @property
    def text(self) -> str:
        return " ".join(p.text for p in self.placements)


@dataclass
class Plan:
    spec: Spec
    people: list[Person]
    turns: list[Turn]
    length: float
    title: str
    attendees: list[dict[str, Any]]
    ribbon: list[dict[str, Any]] = field(default_factory=list)

    def to_dict(self) -> dict[str, Any]:
        return {
            "spec": asdict(self.spec),
            "people": [asdict(p) for p in self.people],
            "turns": [{"speaker": t.speaker, "kind": t.kind,
                       "placements": [asdict(p) for p in t.placements]} for t in self.turns],
            "length": self.length,
            "title": self.title,
            "attendees": self.attendees,
            "ribbon": self.ribbon,
        }


def rng_for(seed: int | str, *parts: Any) -> random.Random:
    return random.Random(":".join(str(p) for p in (seed, *parts)))


def specs(seed: int | str, count: int | None = None) -> list[Spec]:
    layout = LAYOUT if count is None else tuple(LAYOUT[i % len(LAYOUT)] for i in range(count))
    out = []
    for index, (participants, minutes, echo, ribbon) in enumerate(layout):
        r = rng_for(seed, "spec", index)
        out.append(Spec(
            index=index, participants=participants, minutes=minutes, echo=echo, ribbon=ribbon,
            app=APPS[ribbon], codec_kbps=r.choice((16, 20, 24)), agc_db=round(r.uniform(4.0, 10.0), 1),
            drift_s_per_hour=round(r.choice((-1, 1)) * r.uniform(0.1, 0.4), 3),
            mic_offset_s=round(r.uniform(0.0, 0.08), 3),
            echo_delay_ms=round(r.uniform(20, 200), 1), echo_atten_db=round(r.uniform(10, 26), 1),
            echo_rt60_s=round(r.uniform(0.15, 0.35), 2),
            calendar_quirk=r.choices(("exact", "extra", "missing"), weights=(6, 2, 2))[0]))
    return out


# --- голоса ----------------------------------------------------------------------------------


def eligible_voices(by_voice: dict[str, list[ClipRef]], *, min_clips: int = 10) -> list[str]:
    """Голоса, у которых хватит речи и есть хоть одна короткая реплика."""
    return sorted(v for v, clips in by_voice.items()
                  if len(clips) >= min_clips and any(c.short for c in clips))


def assign_voices(all_specs: Sequence[Spec], voices: Sequence[str], genders: dict[str, str],
                  seed: int | str, sizes: dict[str, int] | None = None) -> list[list[str]]:
    """Голоса на встречу: первый — «Я», дальше собеседники; во всём корпусе голос не повторяется.

    Во встрече вдвоём собеседник говорит половину времени — ему берутся голоса с большим
    числом записей (`sizes`, от `RICH_CLIPS`), иначе речь кончится раньше встречи.
    """
    pool = list(voices)
    rng_for(seed, "voices").shuffle(pool)
    sizes = sizes or {}
    need = sum(s.participants for s in all_specs)
    if len(pool) < need:
        raise ValueError(f"голосов {len(pool)}, нужно {need}")
    out = []
    for spec in all_specs:
        # «Я» — голос с известным полом: под него подбирается добивка FLEURS того же пола.
        owner = next(v for v in pool if genders.get(v))
        pool.remove(owner)
        remotes = []
        for _ in range(spec.participants - 1):
            rich = [v for v in pool if sizes.get(v, 0) >= RICH_CLIPS] if spec.participants == 2 else []
            pick = (rich or pool)[0]
            pool.remove(pick)
            remotes.append(pick)
        out.append([owner, *remotes])
    return out


RICH_CLIPS = 14


def name_people(spec: Spec, voices: Sequence[str], genders: dict[str, str], seed: int | str) -> list[Person]:
    r = rng_for(seed, "names", spec.index)
    males, females, lasts = list(FIRST_MALE), list(FIRST_FEMALE), list(LAST_MALE)
    r.shuffle(males)
    r.shuffle(females)
    r.shuffle(lasts)
    people = []
    for i, voice in enumerate(voices):
        gender = genders.get(voice) or r.choice(("male", "female"))
        first = (females if gender == "female" else males).pop()
        name = f"{first} {_last(lasts.pop(), gender)}"
        # Плитка в окне звонка: у четверти — только имя, как люди подписываются в Zoom.
        ribbon_name = first if (i > 0 and r.random() < 0.25) else name
        people.append(Person(OWNER if i == 0 else f"r{i}", name, ribbon_name, voice, gender,
                             "owner" if i == 0 else "remote"))
    return people


# --- реплики ---------------------------------------------------------------------------------


class _Pool:
    """Клипы голоса по кругу: каждый не больше `max_uses` раз за встречу."""

    def __init__(self, clips: Sequence[ClipRef], rng: random.Random, max_uses: int = 2) -> None:
        self.long = [c for c in clips if not c.short]
        self.short = [c for c in clips if c.short]
        rng.shuffle(self.long)
        rng.shuffle(self.short)
        self.uses: dict[str, int] = {}
        self.max_uses = max_uses
        self.cursor = {"long": 0, "short": 0}

    def take(self, kind: str) -> ClipRef | None:
        items = self.long if kind == "long" else self.short
        for _ in range(len(items)):
            clip = items[self.cursor[kind] % len(items)]
            self.cursor[kind] += 1
            if self.uses.get(clip.key, 0) < self.limit(kind):
                self.uses[clip.key] = self.uses.get(clip.key, 0) + 1
                return clip
        return None

    def has(self, kind: str) -> bool:
        items = self.long if kind == "long" else self.short
        return any(self.uses.get(c.key, 0) < self.limit(kind) for c in items)

    def limit(self, kind: str) -> int:
        # Короткие «да», «нет» в жизни повторяются — им на один повтор больше.
        return self.max_uses + 1 if kind == "short" else self.max_uses


OWNER_SHARE = {2: 0.5, 3: 0.36, 5: 0.24}
LEAD_S = 1.0


def plan_turns(spec: Spec, clips: dict[str, Sequence[ClipRef]], seed: int | str) -> list[Turn]:
    """Очередь реплик. `clips` — pid → клипы этого участника (у «Я» — свои CV и добивка FLEURS)."""
    r = rng_for(seed, "turns", spec.index)
    pids = sorted(clips, key=lambda p: (p != OWNER, p))
    pools = {pid: _Pool(clips[pid], r) for pid in pids}
    speech_target = spec.minutes * 60 * 0.88
    owner_share = OWNER_SHARE.get(spec.participants, 1 / spec.participants)
    weights = [r.uniform(0.7, 1.3) for _ in pids[1:]]
    total_w = sum(weights)
    budget = {OWNER: speech_target * owner_share}
    budget.update({pid: speech_target * (1 - owner_share) * w / total_w for pid, w in zip(pids[1:], weights)})

    turns: list[Turn] = []
    last_end = {pid: -1.0 for pid in pids}
    floor_end = LEAD_S
    prev: Turn | None = None
    spent = 0.0
    while spent < speech_target:
        # Исчерпавший долю может говорить дальше, только реже (вес по остатку доли).
        candidates = [pid for pid in pids if (prev is None or pid != prev.speaker)
                      and (pools[pid].has("long") or pools[pid].has("short"))]
        if not candidates:
            break
        pid = r.choices(candidates, weights=[max(budget[p], 2.0) for p in candidates])[0]
        pool = pools[pid]
        short = pool.has("short") and (r.random() < 0.3 or not pool.has("long"))
        if short:
            chosen = [pool.take("short")]
        else:
            count = r.choices((1, 2, 3), weights=(5, 3.5, 1.5))[0]
            chosen = [c for c in (pool.take("long") for _ in range(count)) if c is not None]
        chosen = [c for c in chosen if c is not None]
        if not chosen:
            continue
        kind = "short" if short else "long"
        # Время начала: обычная пауза, наложение, перебивание, долгая пауза; короткое «угу» —
        # иногда поддакивание поверх чужой длинной реплики.
        if short and prev is not None and prev.kind == "long" and prev.end - prev.start >= 3.0 and r.random() < 0.35:
            start = prev.start + r.uniform(0.35, 0.75) * (prev.end - prev.start)
            kind = "backchannel"
        else:
            roll = r.random()
            if roll < 0.10:
                start = floor_end - r.uniform(0.3, 1.0)
            elif roll < 0.16:
                start = floor_end - r.uniform(1.0, 2.0)
            elif roll < 0.21:
                start = floor_end + r.uniform(2.0, 4.0)
            else:
                start = floor_end + r.uniform(0.15, 1.1)
            if prev is not None:
                start = max(start, prev.start + 0.8)
        start = max(start, last_end[pid] + 0.2, LEAD_S)
        placements = []
        cursor = start
        for clip in chosen:
            placements.append(Placement(clip.key, round(cursor, 3), clip.duration, clip.text))
            cursor += clip.duration + r.uniform(0.12, 0.35)
        turn = Turn(pid, placements, kind)
        turns.append(turn)
        speech = sum(p.duration for p in placements)
        budget[pid] -= speech
        spent += speech
        last_end[pid] = turn.end
        if kind != "backchannel":
            floor_end = max(floor_end, turn.end)
            prev = turn
    turns.sort(key=lambda t: (t.start, t.speaker))
    return turns


# --- лента окна звонка и календарь -------------------------------------------------------------


def speech_spans(turns: Sequence[Turn], pid: str, bridge: float = 0.6) -> list[tuple[float, float]]:
    spans: list[list[float]] = []
    for p in sorted((p for t in turns if t.speaker == pid for p in t.placements), key=lambda p: p.start):
        if spans and p.start - spans[-1][1] <= bridge:
            spans[-1][1] = max(spans[-1][1], p.end)
        else:
            spans.append([p.start, p.end])
    return [(a, b) for a, b in spans]


def plan_ribbon(spec: Spec, people: Sequence[Person], turns: Sequence[Turn], length: float, title: str,
                seed: int | str) -> list[dict[str, Any]]:
    """Строки `speaker-timeline.jsonl` так, как их пишет приложение (docs/meeting-folder.md)."""
    if spec.ribbon == "none":
        return []
    r = rng_for(seed, "ribbon", spec.index)
    owner = next(p for p in people if p.role == "owner")
    remotes = [p for p in people if p.role == "remote"]
    if spec.ribbon == "telemost-desktop":
        # Десктопный Телемост имён не отдаёт: только счётчик людей и название окна.
        events, at = [], 0.5
        while at < length:
            events.append({"at": round(at, 2), "active": [], "unmuted": [], "present": [], "self": [],
                           "count": spec.participants, "title": title, "source": spec.ribbon})
            at += 15.0
        return events
    lag = (0.3, 0.9) if spec.ribbon == "zoom" else (0.2, 0.6)
    shown: list[tuple[float, float, str]] = []
    for person in people:
        for start, end in speech_spans(turns, person.pid):
            roll = r.random()
            if roll < 0.05:
                continue  # пометка «говорит» не загорелась
            name = person.ribbon_name
            if roll < 0.11 and len(remotes) > 1 and person.role == "remote":
                name = r.choice([p.ribbon_name for p in remotes if p.pid != person.pid])  # не та плитка
            # Границы округляются сразу: точки разреза и проверка «живой ли» должны видеть
            # одни и те же числа, иначе пометка теряет начало или получает ложный хвост.
            shown.append((round(start + r.uniform(*lag), 2), round(end + r.uniform(0.4, 1.2), 2), name))
    cuts = sorted({x for a, b, _ in shown for x in (a, b)} | {0.5})
    present = [p.ribbon_name for p in people]
    events, last = [], None
    for at in cuts:
        live = [(a, name) for a, b, name in shown if a <= at < b]
        if spec.ribbon == "zoom":
            # Zoom подсвечивает одну плитку — того, кто заговорил последним.
            active = [max(live)[1]] if live else []
        else:
            active = sorted({name for _, name in live})
        if active == last:
            continue
        last = active
        events.append({"at": at, "active": active, "unmuted": [], "present": present,
                       "self": [owner.ribbon_name], "source": spec.ribbon})
    return events


def plan_calendar(spec: Spec, people: Sequence[Person], seed: int | str) -> tuple[str, list[dict[str, Any]]]:
    r = rng_for(seed, "calendar", spec.index)
    owner = people[0]
    remotes = list(people[1:])
    if spec.participants == 2 and r.random() < 0.6:
        title = f"{owner.name.split()[0]} х {remotes[0].name.split()[0]}"
    else:
        title = r.choice(TOPICS)
    attendees = [{"name": owner.name, "self": True}] + [{"name": p.name, "self": False} for p in remotes]
    if spec.calendar_quirk == "extra":
        attendees.append({"name": "Валентин Комаров", "self": False})  # приглашён, но не пришёл
    elif spec.calendar_quirk == "missing" and len(remotes) > 1:
        attendees.pop(1 + r.randrange(len(remotes)))  # пришёл без приглашения
    return title, attendees


def plan(spec: Spec, people: list[Person], clips: dict[str, Sequence[ClipRef]], seed: int | str) -> Plan:
    turns = plan_turns(spec, clips, seed)
    length = round((max(t.end for t in turns) if turns else 0.0) + 1.5, 3)
    title, attendees = plan_calendar(spec, people, seed)
    ribbon = plan_ribbon(spec, people, turns, length, title, seed)
    return Plan(spec, people, turns, length, title, attendees, ribbon)
