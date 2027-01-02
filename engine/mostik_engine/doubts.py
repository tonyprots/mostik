"""Отбор сомнений диктовки: только расхождения на терминах, не больше N.

Цепочка по §12.4: гипотезы основной и проверяющей по окнам →
`find_review_items` → `take_verifier_canonicals` (правки словаря) → отброс
мелких видов → `worth_asking` (три правила) → ранжирование → top-N. Очередь проверки
transcriber на диктовках давала десятки мест (61 в среднем) — агенту нужно
пять, и только там, где ошибка меняет смысл: названия, имена, код.
"""
from __future__ import annotations

import re
from dataclasses import asdict, dataclass, field, replace
from typing import Iterable

from . import paths  # noqa: F401 — кладёт transcriber в sys.path
from .speech_rules import is_number_word
from .wordlists import is_natural_word, is_plain_english, is_russian_word

from audio_transcription import phonetic  # noqa: E402
from audio_transcription.glossary import (  # noqa: E402
    MIN_PHONETIC_LETTERS,
    VERIFIER_CANONICAL_KINDS,
    GlossaryEntry,
    replace_at,
    take_verifier_canonicals,
)
from audio_transcription.models import Correction, Hypothesis, ReviewItem, Segment  # noqa: E402
from audio_transcription.reconcile import (  # noqa: E402
    find_review_items,
    normalize_text,
    without_fillers,
)

DEFAULT_LIMIT = 5
TERM_SIMILARITY = 0.8
# Виды, которые не работа для человека (§12.4), плюс «window»: у окна нет
# пары от проверяющей — спорить не с кем, это не сомнение, а опоздание.
EXCLUDED_KINDS = frozenset(
    {"filler", "equivalent", "disfluency", "verifier_artifact", "verifier_canonical", "verifier_latin", "window"}
)
SOURCE_FACTOR = {"project": 3, "personal": 2}
_DIGIT = re.compile(r"\d")
_LATIN_LETTER_ANY = re.compile(r"[A-Za-z]")
_HAS_CYRILLIC = re.compile(r"[А-Яа-яЁё]")
# Термин проекта — обычное английское слово (`wordlists.is_plain_english`: «video», «slides»):
# русское «видео» звучит так же, но это не опечатка термина, а перевод. «launchd» — термин.
_MAX_NGRAM = 3
MIN_ALIAS_LETTERS = 3
MAX_SPAN_WORDS = 5
# Совет человеку — одно название, а не фраза.
MAX_ADVICE_WORDS = 3
_INNER_PAUSE = re.compile(r"[.,;:!?…—–]\s")
# Знаки на краях фрагмента — запись, а не сказанное: «два, три,» в подсказке — это «два, три».
_EDGE_PUNCTUATION = ".,;:!?…»«\"'()[]—–-"


@dataclass(frozen=True)
class Doubt:
    heard: str
    suggestion: str
    context: str
    # Почему место — сомнение: project / personal / latin.
    kind: str
    weight: int
    similarity: float
    start: float
    diff: str

    def to_dict(self) -> dict:
        data = asdict(self)
        data["similarity"] = round(self.similarity, 3)
        data["start"] = round(self.start, 2)
        return data


@dataclass(frozen=True)
class TermHit:
    canonical: str
    source: str
    score: float
    # Кусок текста (до трёх слов), на котором совпал термин; пусто — место не известно.
    piece: str = ""
    # Термин проекта — обычное английское слово (`is_plain_english`).
    plain: bool = False


def _letters(text: str) -> int:
    return sum(1 for char in text if char.isalpha())


class TermIndex:
    """Термины проекта и личного словаря с заранее посчитанными чтениями.

    Фонетика на 2 000 терминов против каждого спорного слова — сотни тысяч
    расстояний Левенштейна на чистом Python. Поэтому коды считаются один раз,
    а сравниваются только чтения с той же первой буквой и близкой длиной:
    при пороге 0,8 длины не могут расходиться больше чем на пятую часть.
    """

    def __init__(
        self,
        project_terms: Iterable[str] = (),
        personal: Iterable[GlossaryEntry] = (),
    ) -> None:
        self.exact: dict[str, TermHit] = {}
        self._buckets: dict[str, list[tuple[str, str, str, str, bool]]] = {}
        for term in project_terms:
            self._add(term, term, "project")
        for entry in personal:
            for spelling in (entry.canonical, *entry.aliases):
                # Алиас из одной-двух букв («e», «sm») совпадает с чем угодно.
                if spelling != entry.canonical and _letters(spelling) < MIN_ALIAS_LETTERS:
                    continue
                self._add(spelling, entry.canonical, "personal")

    def __len__(self) -> int:
        return len(self.exact)

    def _add(self, spelling: str, canonical: str, source: str) -> None:
        key = normalize_text(spelling)
        if not key:
            return
        current = self.exact.get(key)
        plain = source == "project" and is_plain_english(spelling)
        if current is None or SOURCE_FACTOR[source] > SOURCE_FACTOR[current.source]:
            self.exact[key] = TermHit(canonical, source, 1.0, plain=plain)
        if _letters(spelling) < MIN_PHONETIC_LETTERS:
            return
        for code in phonetic.phonetic_codes(spelling):
            self._buckets.setdefault(code[:1], []).append(
                (code, phonetic._skeleton(code), canonical, source, plain)
            )

    def match(self, text: str, threshold: float = TERM_SIMILARITY) -> TermHit | None:
        """Лучший термин для куска текста (n-граммы до трёх слов)."""
        words = [word for word in text.split() if normalize_text(word)]
        best: TermHit | None = None
        for size in range(1, min(_MAX_NGRAM, len(words)) + 1):
            for start in range(len(words) - size + 1):
                piece = " ".join(words[start : start + size])
                hit = self._match_piece(piece, threshold)
                if hit:
                    hit = replace(hit, piece=piece)
                if hit and (
                    best is None
                    or (SOURCE_FACTOR[hit.source], hit.score)
                    > (SOURCE_FACTOR[best.source], best.score)
                ):
                    best = hit
        return best

    def _match_piece(self, piece: str, threshold: float) -> TermHit | None:
        key = normalize_text(piece)
        if key in self.exact:
            return self.exact[key]
        if _letters(piece) < MIN_PHONETIC_LETTERS - 1:
            return None
        best: TermHit | None = None
        cyrillic = bool(_HAS_CYRILLIC.search(piece))
        for code in phonetic.phonetic_codes(piece):
            skeleton = phonetic._skeleton(code)
            for other, other_skeleton, canonical, source, plain in self._buckets.get(code[:1], ()):
                if cyrillic and plain:
                    continue
                longest = max(len(code), len(other))
                if abs(len(code) - len(other)) > (1 - threshold) * longest:
                    continue
                score = min(
                    phonetic._ratio(skeleton, other_skeleton), phonetic._ratio(code, other)
                )
                if score >= threshold and (
                    best is None
                    or (SOURCE_FACTOR[source], score) > (SOURCE_FACTOR[best.source], best.score)
                ):
                    best = TermHit(canonical, source, score, plain=plain)
        return best


# Насколько «услышано» и «вариант» должны быть похожи по звучанию, чтобы спор был о слове, а не о разных
# кусках речи: сбой второй модели и сдвиг пары дают ниже 0,5, настоящие места — от 0,5 («клон» → Claude).
SOUND_SIMILARITY = 0.5


def sounds_alike(left: str, right: str) -> float:
    """Фонетическое сходство двух кусков (лучшее по вариантам чтения), 0…1."""
    best = 0.0
    for one in phonetic.phonetic_codes(normalize_text(left)):
        for other in phonetic.phonetic_codes(normalize_text(right)):
            score = min(phonetic._ratio(phonetic._skeleton(one), phonetic._skeleton(other)),
                        phonetic._ratio(one, other))
            best = max(best, score)
    return best


def _without_numbers(text: str) -> str:
    """Фраза без чисел цифрами и словами: «Тринадцатый нормально» → «нормально», «до 2-3» → «до»."""
    words = []
    for word in text.split():
        bare = word.strip(_EDGE_PUNCTUATION).lower()
        if not bare or _DIGIT.search(bare) or bare == "раз" or is_number_word(bare):
            continue
        words.append(word)
    return " ".join(words)


def _trim_words(text: str) -> str:
    """Те же слова, что вернёт `_without_numbers`, только без вычеркивания чисел."""
    return " ".join(word for word in text.split() if word.strip(_EDGE_PUNCTUATION))


def _latin_words(text: str) -> int:
    return sum(1 for word in text.split() if _LATIN_LETTER_ANY.search(word))


def _trim(text: str) -> str:
    return text.strip().strip(_EDGE_PUNCTUATION).strip()


# Междометия, которых нет в списке слов-паразитов: «Мммм...», «Ээ», «Хмм».
_INTERJECTION = re.compile(r"(?:м{2,}|э{2,}|а{2,}|х+м+)")


def _filler_word(word: str) -> bool:
    bare = normalize_text(word)
    return not bare or not without_fillers(bare) or bool(_INTERJECTION.fullmatch(bare))


def _strip_fillers(span: str) -> str:
    """Слова-паразиты на краях фрагмента — не часть спора: «Мммм... JP Norton» → «JP Norton»,
    «Сноумен. Угу» → «Сноумен.». Середина не трогается: услышанное должно найтись в тексте как есть."""
    words = span.split()
    while words and _filler_word(words[0]):
        words.pop(0)
    while words and _filler_word(words[-1]):
        words.pop()
    return " ".join(words)


def _ordinary(word: str) -> bool:
    """Обычное слово русского или английского: такие распознавание пишет верно."""
    return is_natural_word(word) or is_russian_word(word) or is_plain_english(word.casefold())


def worth_asking(heard: str, suggestion: str, name: TermHit | None) -> bool:
    """Стоит ли показать человеку совет «услышано → вариант». `name` — вариант есть в словарях.

    Правила выведены из 124 отклонённых советов (docs/bench.md, «Советы к словам»):

    1. Вариант — английское слово или название, которое Mostik знает: из словаря человека,
       из проекта или обычное английское. Русские слова, другие формы того же слова и
       написания, придуманные второй моделью, не советуем.
    2. В услышанном нет ни одного обычного слова: «редис», «ворон» — речь, а не ошибка.
       Написанное латиницей меняем только на название из словарей.
    3. Это одно место: до трёх слов с каждой стороны, без точки или запятой внутри, похоже на слух.
    """
    heard_words, words = normalize_text(heard).split(), normalize_text(suggestion).split()
    if not (0 < len(heard_words) <= MAX_ADVICE_WORDS and 0 < len(words) <= MAX_ADVICE_WORDS):
        return False
    if _INNER_PAUSE.search(heard) or _INNER_PAUSE.search(suggestion) or _DIGIT.search(heard):
        return False
    if _HAS_CYRILLIC.search(suggestion) or not _LATIN_LETTER_ANY.search(suggestion):
        return False
    if name is None and (_LATIN_LETTER_ANY.search(heard) or not all(
        is_natural_word(word) or is_plain_english(word) for word in words
    )):
        return False
    if any(_ordinary(word) for word in heard_words):
        return False
    return sounds_alike(heard, suggestion) >= SOUND_SIMILARITY


def _advice(primary: str, verifier: str, terms: TermIndex) -> tuple[str, str, TermHit | None]:
    """Что на что предлагается заменить: «услышано», «вариант» и термин словаря, если вариант — он."""
    def find(text: str) -> TermHit | None:
        hit = terms.match(text) if len(terms) else None
        # Термин проекта из обычного английского слова («row», «scale») — не название.
        return None if hit is None or hit.plain else hit

    mine = find(primary)
    if mine is not None:
        piece = _trim(mine.piece)
        if normalize_text(piece) == normalize_text(mine.canonical):
            return primary, primary, None  # основная уже написала термин — спорить не о чем
        # Обе модели написали кириллицей: слышали русское слово («продукте» — не product).
        # Точное написание из словаря человека — исключение: он завёл его сам.
        if mine.score == 1.0 or _LATIN_LETTER_ANY.search(verifier):
            return piece, mine.canonical, mine
        return primary, primary, None
    other = find(verifier)
    return (primary, other.canonical, other) if other is not None else (primary, verifier, None)


def rejected_keys(pairs: Iterable[tuple[str, str]]) -> frozenset[tuple[str, str]]:
    """Отклонённые пользователем пары «услышано → вариант» в виде ключей отбора."""
    return frozenset((normalize_text(heard), normalize_text(suggestion)) for heard, suggestion in pairs)


def select_doubts(
    items: Iterable[ReviewItem],
    terms: TermIndex,
    limit: int = DEFAULT_LIMIT,
    rejected: frozenset[tuple[str, str]] = frozenset(),
) -> tuple[list[Doubt], int]:
    """Отбор советов, ранжирование, обрезка. Возвращает (top-N, всего кандидатов).

    `rejected` — ключи `rejected_keys`: пары, которые пользователь отклонил, не предлагаются.
    """
    ranked: list[tuple[tuple, Doubt]] = []
    seen: set[tuple[str, str]] = set()
    for item in items:
        if item.kind in EXCLUDED_KINDS:
            continue
        primary, verifier = _strip_fillers(item.primary_span), _strip_fillers(item.verifier_span)
        if not _trim(primary) or not _trim(verifier):
            # Пустое услышанное заменять нечем (вставка проверяющей), пустой вариант — не вопрос.
            continue
        heard, suggestion, hit = _advice(primary, verifier, terms)
        key = (normalize_text(heard), normalize_text(suggestion))
        if key[0] == key[1] or key in seen or key in rejected:
            continue
        if not worth_asking(_trim(heard), _trim(suggestion), hit):
            continue
        seen.add(key)
        kind = hit.source if hit is not None else "latin"
        doubt = Doubt(
            heard=heard.strip(),
            suggestion=suggestion.strip(),
            context=item.readable_text,
            kind=kind,
            weight=item.weight,
            similarity=item.similarity,
            start=item.start,
            diff=item.kind,
        )
        factor = SOURCE_FACTOR.get(kind, 1)
        ranked.append(((-factor, -item.weight, item.similarity, item.start), doubt))
    ranked.sort(key=lambda pair: pair[0])
    # Один вариант — один вопрос на диктовку: «JP Norton» в двух местах решается одним ответом.
    unique: list[Doubt] = []
    asked: set[str] = set()
    for _, doubt in ranked:
        if normalize_text(doubt.suggestion) not in asked:
            asked.add(normalize_text(doubt.suggestion))
            unique.append(doubt)
    return unique[: max(0, limit)], len(unique)


_CYRILLIC = re.compile(r"[А-Яа-яЁё]")
_LATIN_LETTER = re.compile(r"[A-Za-z]")
# Насколько фраза проверяющей может быть длиннее: «Hookan Musis Miting» — «Who can use this meeting».
LATIN_EXTRA_WORDS = 2


def _english_only(span: str) -> bool:
    return bool(_LATIN_LETTER.search(span)) and not _CYRILLIC.search(span)


# Что Whisper дописывает в тишину по-английски: в текст это не подставляется никогда.
_ENGLISH_ARTIFACTS = re.compile(r"thanks? (?:you )?for watching|subscribe|subtitles by|amara org")


def _trusted_english(heard: str, written: str) -> bool:
    """Проверяющей можно верить: она слышала то же место и написала обычные английские слова.

    Без сходства на слух подставлялось чужое: «Slack» → «Jira», «release candidate» →
    «Thanks for watching». Имена и термины («Cubernetes» вместо «Kubernetes»), как и то же
    слово, записанное иначе («GitHub» → «Git Hub»), остаются сомнением, а не автозаменой.
    """
    if sounds_alike(heard, written) < SOUND_SIMILARITY:
        return False
    if "".join(normalize_text(heard).split()) == "".join(normalize_text(written).split()):
        return False
    if _ENGLISH_ARTIFACTS.search(normalize_text(written)):
        return False
    known = set(normalize_text(heard).split())
    return all(word in known or is_natural_word(word) or is_plain_english(word)
               for word in normalize_text(written).split())


def take_verifier_latin(
    segments: list[Segment], items: list[ReviewItem], terms: TermIndex
) -> tuple[list[Segment], list[ReviewItem], list[Correction]]:
    """Английское «на слух» у русской основной заменяется английским проверяющей.

    GigaAM пишет английскую речь латиницей по звуку: «Fixed by glossary» → «Fix by Glocy».
    Whisper многоязычный и слышит такие фразы как английские. Текст проверяющей вообще
    не подставляется (на eval40 это удвоило ошибку), но здесь узкий случай: обе стороны —
    одна латиница без кириллицы, фрагмент короткий, и основная не написала термин словаря.
    Решение автора. Закрытое место уходит из сомнений с видом `verifier_latin`.
    """
    texts = [segment.text for segment in segments]
    taken: list[Correction] = []
    kept: list[ReviewItem] = []
    for item in items:
        # Знаки по краям — запись проверяющей, а не сказанное: меняются слова, знак остаётся основной.
        heard, written = _trim(item.primary_span), _trim(item.verifier_span)
        words, other = len(heard.split()), len(written.split())
        index = None
        if (
            item.kind in VERIFIER_CANONICAL_KINDS
            and _english_only(heard) and _english_only(written)
            and words <= MAX_SPAN_WORDS and 0 < other <= words + LATIN_EXTRA_WORDS
            and normalize_text(heard) != normalize_text(written)
            and (not len(terms) or terms.match(heard) is None)
            and _trusted_english(heard, written)
        ):
            pattern = rf"(?<!\w){re.escape(heard)}(?!\w)"
            index = next((i for i, segment in enumerate(segments)
                          if segment.start <= item.start < segment.end and re.search(pattern, texts[i])), None)
        if index is None:
            kept.append(item)
            continue
        texts[index] = replace_at(pattern, written, texts[index], segments[index], item.start)
        taken.append(Correction(start=segments[index].start, end=segments[index].end, before=heard,
                                after=written, canonical=written, rule="verifier_latin", automatic=True))
        kept.append(replace(item, kind="verifier_latin"))
    corrected = [segment if text == segment.text else replace(segment, text=text)
                 for segment, text in zip(segments, texts)]
    return corrected, kept, taken


# Сколько спорных мест отдаётся полировщику и какой длины: длиннее — срыв одной из моделей, а не спор о слове.
DISPUTES_LIMIT = 8
DISPUTE_WORDS = 4


def spot(text: str) -> str:
    """Фрагмент без знаков по краям и регистра: сомнение хранит «маше.», а спорное место — «маше»."""
    return normalize_text(_trim(text))


def _names_number(text: str) -> bool:
    return _without_numbers(text) != _trim_words(text)


def select_disputes(
    items: Iterable[ReviewItem],
    text: str,
    limit: int = DISPUTES_LIMIT,
    rejected: frozenset[tuple[str, str]] = frozenset(),
) -> list[tuple[str, str]]:
    """Места, где модели услышали разные слова: пары «основная, проверяющая» — их рассудит полировщик.

    В отличие от сомнений, сюда идут и обычные слова («отчилкой» или «точилкой», решает только смысл фразы),
    но человеку они не показываются. Вариант — ровно то, что услышала проверяющая: слова из словарей,
    которых никто не произносил, сюда не попадают, потому что полировщик может быть облачным.
    """
    found: list[tuple[str, str]] = []
    for item in sorted(items, key=lambda entry: entry.start):
        if item.kind in EXCLUDED_KINDS:
            continue
        heard, variant = _trim(_strip_fillers(item.primary_span)), _trim(_strip_fillers(item.verifier_span))
        if not heard or not variant or _names_number(heard) or _names_number(variant):
            # «Девять» или «десять» смысл не решит, а ошибка меняет время или сумму.
            continue
        words, other = len(heard.split()), len(variant.split())
        if max(words, other) > DISPUTE_WORDS or abs(words - other) > LATIN_EXTRA_WORDS:
            continue
        key = (normalize_text(heard), normalize_text(variant))
        # «ё» и слитное написание — не разные слова.
        if key[0].replace(" ", "") == key[1].replace(" ", "") or key in rejected:
            continue
        # Латиницу основной на транслит не меняем, как и в сомнениях.
        if _latin_words(heard) > _latin_words(variant) and _HAS_CYRILLIC.search(variant):
            continue
        if sounds_alike(heard, variant) < SOUND_SIMILARITY:
            continue
        # Место должно находиться однозначно: два одинаковых слова модель не различит.
        if len(re.findall(rf"(?<!\w){re.escape(heard)}(?!\w)", text, re.I)) != 1 or (heard, variant) in found:
            continue
        found.append((heard, variant))
        if len(found) >= limit:
            break
    return found


@dataclass
class Analysis:
    segments: list[Segment]
    doubts: list[Doubt]
    corrections: list[Correction]
    candidates: int
    review_items: int
    # Места, где модели услышали разные слова (`select_disputes`): для полировщика, не для человека.
    disputes: list[tuple[str, str]] = field(default_factory=list)


def analyze(
    primary: list[Segment],
    verifier: list[Segment] | None,
    *,
    language: str,
    project_terms: Iterable[str] = (),
    personal: list[GlossaryEntry] | None = None,
    limit: int = DEFAULT_LIMIT,
    terms: TermIndex | None = None,
    rejected: frozenset[tuple[str, str]] = frozenset(),
) -> Analysis:
    """Пары окон основная/проверяющая → исправленные сегменты, сомнения, правки."""
    personal = personal or []
    if verifier is None or not primary:
        return Analysis(list(primary), [], [], 0, 0)
    readable = Hypothesis("primary", language, 0.0, list(primary))
    lexical = Hypothesis("verifier", language, 0.0, list(verifier))
    items = find_review_items(readable, lexical, comparison_label="Whisper")
    corrected, items, taken = take_verifier_canonicals(list(primary), items, personal)
    index = terms if terms is not None else TermIndex(project_terms, personal)
    if language == "ru":
        corrected, items, latin = take_verifier_latin(corrected, items, index)
        taken = [*taken, *latin]
    doubts, candidates = select_doubts(items, index, limit, rejected)
    disputes = select_disputes(items, " ".join(segment.text for segment in corrected), rejected=rejected)
    return Analysis(corrected, doubts, taken, candidates, len(items), disputes)
