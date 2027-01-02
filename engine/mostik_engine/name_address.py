"""Кто есть кто по обращениям: «Ксюш, а у тебя что по срокам?» — и отвечает Ксения. Без модели.

Правила кодом находят обращения («Ксюш, …», «спасибо, Пётр», «Hi, Michelle!») и самопредставления,
а дальше считается вероятность: за обращением с вопросом обычно говорит тот, к кому обратились,
за «спасибо, Пётр» — он только что говорил, а сам себя по имени не зовёт никто. Доли в `NEXT` и `PREV`
измерены на интервью и пьесах с подписанными репликами (docs/bench-meetings.md, «Имена по обращениям»).

Имена — приглашённые из календаря; список неизвестен — частые русские и английские имена.
Упоминание в третьем лице («Егор говорил…», «у Ксюши») обращением не считается.
"""
from __future__ import annotations

from dataclasses import dataclass
import math
import re
import unicodedata
from typing import Any, Iterable

from .name_evidence import NameEvidence, evidence
from .speaker_timeline import _skeleton

ME = "Я"
SEPARATOR = " + "

# Полное имя → домашние (именительный падеж). Обращение без окончания («Ксюш», «Кать») выводится само.
NAMES_RU: dict[str, tuple[str, ...]] = {
    "Александр": ("Саша", "Сашка", "Саня", "Шура"), "Александра": ("Саша", "Шура"), "Алексей": ("Лёша", "Лёха", "Алёша"),
    "Алина": (), "Алиса": (), "Алла": (), "Анастасия": ("Настя", "Настюша"), "Анатолий": ("Толя", "Толик"),
    "Ангелина": ("Лина",), "Андрей": ("Андрюша", "Андрюха"), "Анна": ("Аня", "Анечка", "Анюта"),
    "Антон": ("Тоша", "Антоша", "Антоха"), "Арина": ("Ариша",), "Аркадий": ("Аркаша",), "Арсений": ("Сеня", "Арс"),
    "Артём": ("Тёма", "Артёмка"), "Артур": (), "Борис": ("Боря",), "Вадим": ("Вадик",), "Валентина": ("Валя",),
    "Валентин": ("Валя",), "Валерий": ("Валера",), "Валерия": ("Лера",), "Варвара": ("Варя",), "Василий": ("Вася",),
    "Вероника": ("Ника",), "Виктор": ("Витя",), "Виктория": ("Вика",), "Виталий": ("Виталик",),
    "Владимир": ("Вова", "Володя", "Вовка"), "Владислав": ("Влад",), "Вячеслав": ("Слава",), "Галина": ("Галя",),
    "Геннадий": ("Гена",), "Георгий": ("Гоша", "Жора"), "Глеб": (), "Григорий": ("Гриша",), "Даниил": ("Даня", "Данила"),
    "Дарья": ("Даша", "Дашуля"), "Денис": ("Дэн",), "Диана": (), "Дмитрий": ("Дима", "Митя", "Димон"),
    "Евгений": ("Женя",), "Евгения": ("Женя",), "Егор": (), "Екатерина": ("Катя", "Катюша"), "Елена": ("Лена",),
    "Елизавета": ("Лиза",), "Иван": ("Ваня",), "Игорь": ("Игорёк",), "Илья": ("Илюша", "Илюха"), "Инна": (), "Ирина": ("Ира", "Ириша"),
    "Карина": (), "Кирилл": (), "Константин": ("Костя",), "Кристина": (), "Ксения": ("Ксюша", "Ксюня"), "Лариса": (),
    "Леонид": ("Лёня",), "Лилия": ("Лиля",), "Людмила": ("Люда", "Мила"), "Маргарита": ("Рита",), "Марина": (),
    "Мария": ("Маша", "Маруся"), "Марья": ("Маша",), "Максим": ("Макс",), "Михаил": ("Миша", "Мишаня"), "Надежда": ("Надя",),
    "Наталья": ("Наташа",), "Наталия": ("Наташа",), "Никита": (), "Николай": ("Коля",), "Оксана": (), "Олег": (),
    "Олеся": (), "Ольга": ("Оля",), "Павел": ("Паша",), "Пётр": ("Петя",), "Полина": ("Поля",), "Руслан": (),
    "Светлана": ("Света",), "Семён": ("Сёма",), "Сергей": ("Серёжа", "Серёга", "Серж"), "Софья": ("Соня",), "София": ("Соня",),
    "Станислав": ("Стас",), "Степан": ("Стёпа",), "Тамара": ("Тома",), "Татьяна": ("Таня",), "Тимофей": ("Тима",),
    "Тимур": ("Тима",), "Фёдор": ("Федя",), "Эдуард": ("Эдик",), "Эльвира": ("Эля",), "Юлия": ("Юля",), "Юрий": ("Юра",),
    "Яна": (), "Ярослав": ("Ярик", "Слава"), "Зоя": (), "Вера": (), "Роман": ("Рома",), "Лев": ("Лёва",), "Марк": (), "Матвей": (),
}
NAMES_EN: dict[str, tuple[str, ...]] = {
    "Alexander": ("Alex",), "Andrew": ("Andy", "Drew"), "Anthony": ("Tony",), "Benjamin": ("Ben",), "Charles": ("Charlie", "Chuck"),
    "Christopher": ("Chris",), "Christine": ("Chris",), "Daniel": ("Dan", "Danny"), "David": ("Dave",), "Deborah": ("Debbie", "Deb"),
    "Edward": ("Ed", "Eddie"), "Elizabeth": ("Liz", "Beth", "Lisa"), "Gregory": ("Greg",), "James": ("Jim", "Jimmy"),
    "Jeffrey": ("Jeff",), "Jennifer": ("Jen", "Jenny"), "Jessica": ("Jess",), "John": ("Johnny",), "Jonathan": ("Jon",),
    "Joseph": ("Joe", "Joey"), "Joshua": ("Josh",), "Katherine": ("Kate", "Katie", "Kathy"), "Kenneth": ("Ken",), "Kimberly": ("Kim",),
    "Lawrence": ("Larry",), "Margaret": ("Maggie", "Meg", "Peggy"), "Matthew": ("Matt",), "Michael": ("Mike",),
    "Nicholas": ("Nick",), "Pamela": ("Pam",), "Patricia": ("Pat", "Trish"), "Patrick": ("Pat",), "Peter": ("Pete",),
    "Richard": ("Rick", "Dick", "Rich"), "Robert": ("Bob", "Rob", "Bobby"), "Ronald": ("Ron",), "Samuel": ("Sam",), "Samantha": ("Sam",),
    "Stephen": ("Steve",), "Steven": ("Steve",), "Susan": ("Sue",), "Theodore": ("Ted",), "Thomas": ("Tom",), "Timothy": ("Tim",),
    "Victoria": ("Vicky",), "Vincent": ("Vince",), "William": ("Bill", "Will", "Billy"), "Zachary": ("Zach",),
    "Amanda": (), "Amy": (), "Anna": (), "Anne": ("Annie",), "Ann": (), "Ashley": (), "Barbara": (), "Brian": (), "Carol": (), "Catherine": ("Cathy",),
    "Cynthia": (), "Diana": (), "Donna": (), "Emily": (), "Emma": (), "Eric": (), "Gary": (), "George": (), "Hannah": (), "Helen": (),
    "Jack": (), "Jacob": ("Jake",), "Jason": (), "Julia": ("Julie",), "Justin": (), "Karen": (), "Kevin": (), "Laura": (), "Linda": (),
    "Lisa": (), "Maria": (), "Mary": (), "Melissa": (), "Michelle": (), "Nancy": (), "Nicole": (), "Olivia": (), "Oliver": (),
    "Paul": (), "Rachel": (), "Rebecca": ("Becky",), "Ryan": (), "Sandra": (), "Sarah": (), "Scott": (), "Sharon": (), "Simon": (),
    "Sophia": ("Sophie",), "Stephanie": (),
}
# В списке по умолчанию без них: в начале фразы это чаще обычное слово.
_WORDS = {"вера", "надежда", "лев", "роман", "марк", "света", "свет", "ром", "слава", "слав", "поля", "поль", "мила", "мил",
          "тома", "том", "ника", "ник", "лина", "will", "rich", "pat", "drew", "dick", "chuck", "sue"}

_LEAD = {"ну", "а", "и", "да", "нет", "так", "вот", "но", "слушай", "слушайте", "смотри", "смотрите", "скажи", "скажите", "окей", "ок",
         "хорошо", "ладно", "угу", "ага", "конечно", "понятно", "супер", "отлично", "кстати", "извини", "извините", "прости", "простите",
         "дорогой", "дорогая", "милый", "милая", "уважаемый", "уважаемая", "коллеги", "подожди", "погоди", "давай", "всё", "все", "ой", "эй", "о", "ах",
         "so", "well", "okay", "ok", "and", "but", "yes", "yeah", "no", "now", "right", "alright", "all", "listen", "look",
         "sorry", "dear", "oh", "great", "sure", "hey", "mr", "ms", "mrs", "dr", "professor", "senator", "good", "let", "me", "ask", "you"}
_GREET = {"привет", "приветствую", "здравствуй", "здравствуйте", "здорово", "доброе", "добрый", "утро", "день", "вечер", "hi", "hello", "hey",
          "welcome", "morning", "afternoon", "evening", "good"}
_THANKS = {"спасибо", "благодарю", "большое", "огромное", "thanks", "thank", "you", "very", "much", "so", "again", "пока", "bye", "goodbye"}
_THANKS_KEY = {"спасибо", "благодарю", "thanks", "thank", "пока", "bye", "goodbye"}
_TAIL = {"пожалуйста", "please", "привет", "спасибо", "да", "ты", "вы", "там", "here", "there"}
_RELATIVE = {"который", "которая", "которого", "которой", "who", "whose", "which", "whom"}

# Доля обращений, после которых говорит названный (`NEXT`) и перед которыми говорил он же (`PREV`).
NEXT = {"ask": 0.86, "end": 0.74, "greet": 0.72, "thanks": 0.30, "start": 0.50, "mid": 0.45}
PREV = {"ask": 0.08, "end": 0.14, "greet": 0.10, "thanks": 0.58, "start": 0.38, "mid": 0.30}
_STRENGTH = {"intro": 2.0, **{kind: max(NEXT[kind], PREV[kind]) for kind in NEXT}}
ABSENT = 0.04  # названного среди голосов нет: пересказ чужой речи, человек промолчал
SELF = 0.004  # назвал по имени сам себя (или метка голоса неверна)
INTRO = 0.9
INTRO_OTHER = 0.02
CAP = 0.95
OUTSIDER = 0.88
OUTSIDER_ONCE = 0.65
# В группе одно обращение — только подсказка: метка соседней реплики ошибается слишком часто.
GROUP_ONCE = 0.75
SOURCE = "context:address"


@dataclass(frozen=True)
class Event:
    turn: int
    speaker: str
    person: str
    kind: str  # ask, end, greet, thanks, start, mid, intro


def _plain(word: str) -> str:
    return unicodedata.normalize("NFKC", word).casefold().replace("ё", "е")


def _vocatives(name: str) -> set[str]:
    word = _plain(name)
    result = {word}
    if len(word) >= 4 and word[-1] == "а" and word[-2] not in "аеиоуыэюя":
        result.add(word[:-1])
    if len(word) >= 3 and word[-1] == "я" and word[-2] not in "аеиоуыэюяь":
        result.add(word[:-1] + "ь")
    return result


_HOME = {_skeleton(full): [home for home in homes] for table in (NAMES_EN, NAMES_RU) for full, homes in table.items()}


class People:
    """Кого можно узнать: слово обращения → один человек. Слово подходит двоим — никого."""

    def __init__(self, invited: Iterable[str]) -> None:
        self.known = [" ".join(name.split()) for name in invited if name and name.strip()]
        self.words: dict[str, set[str]] = {}
        self.parts: dict[str, set[str]] = {}
        if self.known:
            for person in self.known:
                parts = [part for part in re.split(r"[\s,.]+", person) if len(part) > 1]
                self.parts[person] = {_skeleton(part) for part in parts}
                for part in parts:
                    forms = _vocatives(part)
                    for home in _HOME.get(_skeleton(part), []):
                        forms |= _vocatives(home)
                    for form in forms:
                        self.words.setdefault(_skeleton(form), set()).add(person)
        else:
            for table in (NAMES_RU, NAMES_EN):
                for full, homes in table.items():
                    # Домашнее имя может быть от разных полных («Саша») — показываем как назвали.
                    for shown in (full, *homes):
                        for form in _vocatives(shown):
                            if form not in _WORDS:
                                self.words.setdefault(form, set()).add(shown)

    def find(self, tokens: list[str]) -> str | None:
        """Токены обращения целиком → человек: «Ксюш», «Иван Петрович», «Ann Kiremidjian»."""
        if not 1 <= len(tokens) <= 3 or not all(token[:1].isupper() for token in tokens):
            return None
        if not self.known:
            if len(tokens) == 2 and not re.search(r"(вич|вна|ич|чна)$", tokens[1].casefold()):
                return None
            found = self.words.get(_plain(tokens[0]), set())
            return next(iter(found)) if len(found) == 1 else None
        hits = [self.words.get(_skeleton(token)) or self.words.get(_skeleton(_plain(token))) for token in tokens]
        named = [hit for hit in hits if hit]
        if not named:
            return None
        both = set.intersection(*named)
        if len(both) != 1:
            return None
        person = next(iter(both))
        # Лишнее слово — только отчество: «Мария Смирнова» не Мария Иванова.
        for token, hit in zip(tokens, hits):
            if not hit and not re.search(r"(вич|вна|ич|чна)$", token.casefold()):
                return None
        return person


_SENTENCE = re.compile(r"[^.!?…\n]+[.!?…]*")
_WORD = re.compile(r"[^\W\d_]+(?:[-’'][^\W\d_]+)*")
_INTRO = re.compile(
    r"\b(?:меня\s+зовут|зовут\s+меня|моё\s+имя|мое\s+имя|my\s+name\s+is|i\s+am|i['’]m)\s+((?:[A-ZА-ЯЁ][\w’'-]+\s*){1,3})"
    r"|(?:^|[.!?,]\s*)(?:это|this\s+is)\s+((?:[A-ZА-ЯЁ][\w’'-]+\s*){1,3})\s*(?=,?\s*(?:из|на\s+связи|from|here|speaking)\b)",
    re.IGNORECASE)


def _segment(tokens: list[str], people: People) -> tuple[str | None, str]:
    """Кусок между запятыми — обращение? (человек, вид: greet / thanks / «»)."""
    lowered = [_plain(token) for token in tokens]
    start, end = 0, len(tokens)
    while start < end and (lowered[start] in _LEAD or lowered[start] in _GREET or lowered[start] in _THANKS):
        start += 1
    while end > start and lowered[end - 1] in _TAIL:
        end -= 1
    if start == end:
        return None, ""
    person = people.find(tokens[start:end])
    around = set(lowered[:start]) | set(lowered[end:])
    kind = "thanks" if around & _THANKS_KEY else "greet" if around & _GREET else ""
    return person, kind


def events(turns: list[dict[str, Any]], people: People) -> list[Event]:
    result: list[Event] = []
    for index, turn in enumerate(turns):
        speaker = str(turn.get("label") or turn.get("speaker") or "")
        text = str(turn.get("text") or "")
        for match in _INTRO.finditer(text):
            words = _WORD.findall(match.group(1) or match.group(2) or "")
            # «I am» и «это» пишут и перед обычным словом: имя — только заглавные подряд.
            words = [word for word in words if word[:1].isupper()]
            person = next((found for size in range(len(words), 0, -1) if (found := people.find(words[:size]))), None)
            if person:
                result.append(Event(index, speaker, person, "intro"))
        sentences = [part.strip() for part in _SENTENCE.findall(text) if _WORD.search(part)]
        for number, sentence in enumerate(sentences):
            last = number == len(sentences) - 1
            asks = sentence.endswith("?")
            segments = [_WORD.findall(part) for part in re.split(r"[,:;]|\s[-–—]\s", sentence)]
            segments = [part for part in segments if part]
            found = [_segment(part, people) for part in segments]
            named = {person for person, _ in found if person}
            if len(named) != 1:
                continue  # перечисление людей — не обращение
            for place, (person, kind) in enumerate(found):
                if not person:
                    continue
                following = _plain(segments[place + 1][0]) if place + 1 < len(segments) else ""
                if following in _RELATIVE or place + 1 < len(segments) and people.find(segments[place + 1][:1]) not in (None, person):
                    break  # «Ксюша, которая…», «Тимур, Ксюша и я…» — речь о людях, а не к ним
                alone = len(segments) == 1
                if alone and not kind and not asks:
                    break  # «Ксюша.» — ответ на вопрос «кто?», а не обращение
                opening = all(all(_plain(w) in _LEAD | _GREET | _THANKS for w in part) for part in segments[:place])
                closing = place == len(segments) - 1
                # «…наш эксперт, Ann Kiremidjian.» — представление третьего лица.
                if closing and not opening and not asks and not kind and len(segments[place]) > 1:
                    break
                if not kind and place and opening:
                    before = {_plain(w) for part in segments[:place] for w in part}
                    kind = "thanks" if before & _THANKS_KEY else "greet" if before & _GREET - {"good"} else ""
                if kind:
                    pass
                elif last and asks:
                    kind = "ask"
                elif last:
                    kind = "end"
                elif opening and number == 0:
                    kind = "start"
                else:
                    kind = "ask" if text.rstrip().endswith("?") and number >= len(sentences) - 3 else "mid"
                if not opening and not closing and kind not in ("greet", "thanks"):
                    kind = "mid"
                result.append(Event(index, speaker, person, kind))
                break
    # Дважды в одной реплике — одно обращение: соседи у них общие, и ошибка тоже общая.
    best: dict[tuple[int, str], Event] = {}
    for event in result:
        key = (event.turn, event.person)
        if key not in best or _STRENGTH[event.kind] > _STRENGTH[best[key].kind]:
            best[key] = event
    return list(best.values())


def _neighbour(turns: list[dict[str, Any]], index: int, step: int) -> str | None:
    speaker = str(turns[index].get("label") or turns[index].get("speaker") or "")
    at = index + step
    while 0 <= at < len(turns):
        other = str(turns[at].get("label") or turns[at].get("speaker") or "")
        if other != speaker:
            return None if SEPARATOR in other else other
        at += step
    return None


def posterior(turns: list[dict[str, Any]], found: list[Event]) -> dict[str, dict[str, float]]:
    """Человек → {метка: вероятность, что это он}. Ключ «» — его среди голосов нет."""
    labels: list[str] = []
    for turn in turns:
        for part in str(turn.get("label") or turn.get("speaker") or "").split(SEPARATOR):
            if part and part not in labels:
                labels.append(part)
    result: dict[str, dict[str, float]] = {}
    for person in dict.fromkeys(event.person for event in found):
        scores = {label: 0.0 for label in [*labels, ""]}
        for event in found:
            if event.person != person or event.speaker not in scores:
                continue
            if event.kind == "intro":
                chance = {label: INTRO if label == event.speaker else INTRO_OTHER for label in scores}
            else:
                after, before = _neighbour(turns, event.turn, 1), _neighbour(turns, event.turn, -1)
                rest = max(ABSENT, 1 - NEXT[event.kind] - PREV[event.kind])
                spread = rest / max(1, len(scores) - 1)
                chance = {label: spread for label in scores}
                if after in chance:
                    chance[after] += NEXT[event.kind]
                if before in chance:
                    chance[before] += PREV[event.kind]
                chance[event.speaker] = SELF
                chance[""] = max(ABSENT, spread)
            for label in scores:
                scores[label] += math.log(chance[label])
        top = max(scores.values())
        weights = {label: math.exp(score - top) for label, score in scores.items()}
        total = sum(weights.values())
        result[person] = {label: weight / total for label, weight in weights.items()}
    return result


def clues(turns: list[dict[str, Any]], *, invited: Iterable[str] = (), own: Iterable[str] = ()) -> list[NameEvidence]:
    """Подсказки для общего правила имён (`name_evidence.decide`).

    Приглашённый узнаётся с посчитанной вероятностью. Имя не из календаря берётся из списка частых:
    одного обращения мало, с двух уверенность не выше `OUTSIDER` — приглашённому оно соперник
    («в календаре Пётр, а зовут Верой»), а без календаря — имя.
    """
    invited, own = [*invited], [*own]
    guests = People([*invited, *own]) if invited else None
    rounds = [(events(turns, guests), False)] if guests else []
    anyone = People([])
    mine = People(own) if own else None
    heard = []
    for event in events(turns, anyone):
        if mine and mine.find([event.person]) or guests and guests.find([event.person]):
            continue
        heard.append(event)
    rounds.append((heard, True))
    result: list[NameEvidence] = []
    for found, outsider in rounds:
        for person, chances in posterior(turns, found).items():
            label, chance = max(chances.items(), key=lambda item: item[1])
            if label in ("", ME) or person in own:
                continue
            count = sum(1 for event in found if event.person == person)
            if count == 1 and len({*chances} - {"", ME}) > 1:
                chance = min(chance, GROUP_ONCE)
            if outsider:
                chance = min(chance, OUTSIDER if count > 1 else OUTSIDER_ONCE)
            result.append(evidence(label, person, SOURCE, min(CAP, chance), f"address:{count}"))
    return result
