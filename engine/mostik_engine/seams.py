"""Склейка окон распознавания без ложных точек, вопросов и заглавных на стыках.

Основная модель, услышав окно речи отдельно, закрывает его точкой, а следующее начинает с
заглавной. Поэтому новое окно сессия даёт ей вместе с последними секундами прошлого, и
`split_heard` берёт знак и букву на стыке из этого ответа: так решает сама модель, по звуку и
смыслу, на любом языке — имена и немецкие существительные остаются с заглавной.

Дальше — запасной путь `join_seam` для стыков, которые вместе не услышаны (модель расслышала
конец прошлого окна иначе, машина не успевает): «Только у Acme. И у Globex. Его есть
достаточно». Здесь точка снимается, только если фраза явно продолжается:
следующее окно начинается с союза или местоимения или предыдущий обрывок —
одно слово, а следующее — обычное словарное. Предлоги в список служебных слов не
входят: с них новое предложение начинается часто. Знаки «?» и «!» и точки
внутри окна не трогаются.

Окна режутся по паузам, а пауза — чаще всего и есть конец фразы. Поэтому слов, с которых
предложения начинаются часто («если», «как», «когда», «то», «такой»), в списке нет, а
законченный ответ из одного слова («Хорошо.», «Okay.») обрывком не считается.

С местоимения («его», «их», «ему») новое предложение начинается не реже, чем продолжается
старое: «Я отправил отчёт. Его посмотрит Маша.» Точку перед ним снимаем, только если слева
нет сказуемого — «Только у Acme. И у Globex. Его есть достаточно»: там фраза ещё не закончена.
Сказуемое узнаём по окончанию слова, без морфологии; ошибка в сторону «сказуемое есть» лишь
оставляет точку модели на месте.
"""
from __future__ import annotations

import re
from collections.abc import Iterable, Sequence
from difflib import SequenceMatcher

from . import languages
from .wordlists import is_natural_word

# Слова, с которых новое предложение начинается редко, а продолжение фразы — часто.
CONTINUE_RU = frozenset("""
и а но или либо что чтобы который которая которое которые которого которой которых котором которым
потому поэтому тоже также его ее её их ему ей им него нее неё них ли же бы чем
""".split())
CONTINUE_EN = frozenset("""
and or but that which who whom than because
""".split())
CONTINUE = CONTINUE_RU | CONTINUE_EN
# Местоимения: продолжают фразу, только если слева ещё нет сказуемого (`_has_predicate`).
PRONOUNS = frozenset("его ее её их ему ей им него нее неё них".split())
# Перед этими союзами вместо снятой точки нужна запятая: «Я думаю, что это правильно».
COMMA_BEFORE = frozenset("""
а но что чтобы который которая которое которые которого которой которых котором которым потому чем
""".split())
# Одно слово, но законченная реплика: точка после него настоящая.
COMPLETE = frozenset("""
да нет хорошо ладно ок окей понятно ясно спасибо привет отлично конечно согласен согласна точно верно
okay ok yes no yeah sure right thanks hello hi fine great
""".split())

_FIRST_WORD = re.compile(r"[A-Za-zА-Яа-яЁё]+")
_WORD = re.compile(r"[0-9A-Za-zА-Яа-яЁё]+")
# Начало последнего предложения левой части: после «.», «?», «!» или «…» с пробелом.
_SENTENCE_START = re.compile(r".*[.?!…]\s+", re.S)
# Сказуемое без глагольного окончания: связки, модальные и краткие прилагательные.
_PREDICATIVES = frozenset("""
есть нет надо нужно можно нельзя пора жаль был дал шёл шел ждёт ждет идёт идет
готов готова готово готовы должен должна должно должны нужен нужна нужны рад рада рады
могу хочу буду знаю думаю вижу прошу жду
""".split())
# Личные формы, прошедшее время и инфинитив. Сюда попадают и существительные («бюджет», «канал») —
# это только оставляет точку.
_VERB_END = re.compile(
    r"(?:л|ла|ло|ли|лся|лась|лось|лись|ет|ёт|ит|ют|ут|ат|ят|ем|ём|им|ешь|ёшь|ишь|ете|ёте|ите|тся|ть|ться|ти|чь)$"
)
# Обрывок из стольких слов и короче — не предложение, а кусок, отрезанный паузой.
SHORT_FRAGMENT_WORDS = 1


def _last_sentence(text: str) -> str:
    match = _SENTENCE_START.match(text[:-1])
    return text[match.end():-1] if match else text[:-1]


def _has_predicate(words: list[str]) -> bool:
    """В предложении слева есть сказуемое — оно закончено, и точка после него настоящая."""
    for word in words:
        word = word.casefold()
        if word in _PREDICATIVES or (len(word) >= 4 and word not in CONTINUE and _VERB_END.search(word)):
            return True
    return False


def _lower_first(text: str, word: str) -> str:
    """Первое слово текста — со строчной; аббревиатуру и английское «I» не трогаем."""
    if (len(word) > 1 and word.isupper()) or word == "I":
        return text
    return word[0].lower() + text[1:]


def join_seam(left: str, right: str, language: str | None = None) -> str:
    """Соединить два соседних окна; точку на стыке снять, если фраза продолжается.

    Слова продолжения знаем на русском и английском, поэтому в других языках точка остаётся."""
    left, right = left.rstrip(), right.lstrip()
    if not left:
        return right
    if not right:
        return left
    if language is not None and not languages.ruled(language):
        return languages.glue(left, right)
    first = _FIRST_WORD.match(right)
    if first is not None and left[-1].isalnum() and is_natural_word(first.group(0)):
        # Знака в конце окна нет — фраза не кончилась, и заглавная у обычного слова лишняя.
        return f"{left} {_lower_first(right, first.group(0))}"
    if not left.endswith(".") or left.endswith("..") or first is None:
        return f"{left} {right}"
    word = first.group(0)
    connector = word.casefold() in CONTINUE
    last = _WORD.findall(_last_sentence(left))
    if connector and word.casefold() in PRONOUNS and _has_predicate(last):
        connector = False
    fragment = len(last) <= SHORT_FRAGMENT_WORDS and not (last and last[0].casefold() in COMPLETE)
    # После обрывка строчной пишем только словарное слово: имя или аббревиатура оставляют точку.
    if not (connector or (fragment and is_natural_word(word))):
        return f"{left} {right}"
    right = _lower_first(right, word)
    comma = "," if connector and word.casefold() in COMMA_BEFORE else ""
    return f"{left[:-1]}{comma} {right}"


def join_windows(texts: Iterable[str], language: str | None = None, heard: Sequence[bool] | None = None) -> str:
    """Склейка окон подряд. `heard[i]` — стык перед окном `i` уже расставила модель (`split_heard`):
    там только пробел."""
    joined = ""
    for index, text in enumerate(texts):
        if text and text.strip():
            if heard is not None and heard[index]:
                joined = languages.glue(joined.rstrip(), text.strip())
            else:
                joined = join_seam(joined, text, language)
    return joined.strip()


# --- стык, услышанный целиком ---------------------------------------------

# Слово вместе с дефисом, апострофом и точкой внутри: «one-on-one», «don't», «podlodka.io», «3,5».
_TOKEN = re.compile(r"[^\W_]+(?:[-'’.,][^\W_]+)*")
_MARKS = ".,!?…:;"
# Сколько последних слов левого окна ищем в совместном ответе и насколько похожим должно быть слово
# на самом стыке: модель может расслышать его чуть иначе («войст» — «воист»).
TAIL_WORDS = 12
SAME_WORD = 0.6


def _similar(a: str, b: str) -> float:
    a, b = (word.casefold().replace("ё", "е") for word in (a, b))
    return 1.0 if a == b else SequenceMatcher(None, a, b, autojunk=False).ratio()


def _seam_at(tail: list[str], words: list[str]) -> int | None:
    """Номер слова в `words`, на котором кончается `tail`, или None.

    Выравнивание слово к слову: начало хвоста могло не попасть в звук (край контекста режет и слова),
    а за его концом в `words` идёт новая речь — и то и другое бесплатно."""
    # cost[j], matched[j] — цена и сходство последней пары, если хвост кончился перед words[j].
    cost = [0.0] * (len(words) + 1)
    matched = [0.0] * (len(words) + 1)
    for row, word in enumerate(tail, 1):
        previous, cost = cost, [0.5 * row] + [0.0] * len(words)
        matched = [0.0] * (len(words) + 1)
        for j, other in enumerate(words, 1):
            same = _similar(word, other)
            pair = previous[j - 1] + (1.0 - same if same >= SAME_WORD else 1.5)
            cost[j], matched[j] = min((pair, -same), (previous[j] + 1.0, 0.0), (cost[j - 1] + 1.0, 0.0))
            matched[j] = -matched[j]
    best = min(range(1, len(words) + 1), key=lambda j: (cost[j], j), default=None)
    if best is None or matched[best] < SAME_WORD:
        return None
    # Хвост из нескольких слов должен совпасть и перед стыком, иначе это случайное «и» в новой речи.
    if len(tail) > 1 and best > 1 and _similar(tail[-2], words[best - 2]) < SAME_WORD:
        return None
    return best - 1


def split_heard(left: str, together: str, earlier: str = "") -> tuple[str, str] | None:
    """Разделить ответ модели на «конец прошлого окна + новое окно» по прошлому тексту `left`.

    Возвращает `left` со знаком, который модель поставила на стыке, услышав обе стороны, и текст
    нового окна. `earlier` — текст окон перед `left`, чей звук модель тоже слышала: без него в
    «Да. Да. Конечно.» не понять, после какого «Да» стык. None — стык не нашёлся или нового текста нет: окно надо распознать отдельно."""
    spoken = list(_TOKEN.finditer(left))
    answer = list(_TOKEN.finditer(together))
    if not spoken or not answer:
        return None
    tail = _TOKEN.findall(earlier) + [match.group(0) for match in spoken]
    at = _seam_at(tail[-TAIL_WORDS:], [match.group(0) for match in answer])
    if at is None or at + 1 >= len(answer):
        return None
    rest = together[answer[at].end():]
    if not rest[:1].strip():
        mark, right = "", rest
    else:
        mark, _, right = rest.partition(" ")
    if _TOKEN.search(mark):  # стык без пробела («слово/слово»): делить нечего
        return None
    end = spoken[-1].end()
    # Закрывающую кавычку или скобку прошлого окна оставляем, знаки берём из нового ответа.
    closing = "".join(char for char in left[end:] if char not in _MARKS).rstrip()
    return left[:end] + closing + "".join(char for char in mark if char in _MARKS), right.strip()
