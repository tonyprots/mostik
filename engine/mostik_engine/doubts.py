"""Отбор сомнений диктовки: только расхождения на терминах, не больше N.

Цепочка по §12.4: гипотезы основной и проверяющей по окнам →
`find_review_items` → `take_verifier_canonicals` (правки словаря) → отброс
мелких видов → фильтр терминов (§3) → ранжирование → top-N. Очередь проверки
transcriber на диктовках давала десятки мест (61 в среднем) — агенту нужно
пять, и только там, где ошибка меняет смысл: названия, имена, код.
"""
from __future__ import annotations

import re
from dataclasses import asdict, dataclass, field, replace
from typing import Iterable

from . import paths  # noqa: F401 — кладёт transcriber в sys.path
from .speech_rules import is_number_word
from .wordlists import is_natural_word, is_plain_english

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
    _equivalent,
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
_LATIN_OR_DIGIT = re.compile(r"[A-Za-z0-9]")
_DIGIT = re.compile(r"\d")
_LATIN_LETTER_ANY = re.compile(r"[A-Za-z]")
_HAS_CYRILLIC = re.compile(r"[А-Яа-яЁё]")
# Термин проекта — обычное английское слово (`wordlists.is_plain_english`: «video», «slides»):
# русское «видео» звучит так же, но это не опечатка термина, а перевод. «launchd» — термин.
_SENTENCE_END = ".!?…"
_MAX_NGRAM = 3
MIN_ALIAS_LETTERS = 3
MAX_SPAN_WORDS = 5
# Знаки на краях фрагмента — запись, а не сказанное: «два, три,» в подсказке — это «два, три».
_EDGE_PUNCTUATION = ".,;:!?…»«\"'()[]—–-"
# «Раз, два, три» — счёт: «раз» здесь значит «один», и Whisper пишет «1, 2, 3».
_COUNTING_ONE = re.compile(r"(?<!\w)раз(?=\s+(?:два|2)(?!\w))")


@dataclass(frozen=True)
class Doubt:
    heard: str
    suggestion: str
    context: str
    # Почему место — сомнение: project / personal / latin / proper.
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


def _proper_noun(item: ReviewItem) -> bool:
    """Проверяющая написала имя собственное, а основная — нет.

    Заглавная в начале предложения не считается: позиция берётся по контексту
    проверяющей (слова до расхождения взяты из текста основной, с её точками).
    """

    def capitals(span: str, context: str) -> list[str]:
        found: list[str] = []
        at = context.find(span) if span else -1
        for index, word in enumerate(span.split()):
            letters = word.lstrip("«\"'(")
            if not letters or not letters[0].isupper():
                continue
            if index == 0:
                before = context[:at].rstrip() if at >= 0 else ""
                before = before.removeprefix("…").strip()
                if not before or before[-1] in _SENTENCE_END:
                    continue
            elif span.split()[index - 1][-1:] in _SENTENCE_END:
                continue
            found.append(letters)
        return found

    verifier = capitals(item.verifier_span, item.comparison_text)
    if not verifier:
        return False
    written = capitals(item.primary_span, item.readable_text)
    if len(item.primary_span.split()) > 1 and len(written) >= len(verifier):
        # Основная уже написала имена на этом месте («Лиссабон, Оренбург» против «Лиссабонс, Арендук»):
        # проверяющая спорит о форме, а не находит имя. Отдельное слово всё равно проверяем.
        return False
    primary = {normalize_text(word) for word in written}
    return any(normalize_text(word) not in primary for word in verifier)


def _writes_canonical(span: str, canonical: str) -> bool:
    """Фрагмент уже содержит канон словом целиком («Искра.» → Искра)."""
    words = normalize_text(span).split()
    target = normalize_text(canonical).split()
    size = len(target)
    return bool(size) and any(words[i : i + size] == target for i in range(len(words) - size + 1))


def _same_time(left: str, right: str) -> bool:
    """«8:00» и «8» — одно и то же время, спорить не о чем."""
    def strip(text: str) -> str:
        return normalize_text(re.sub(r"(?<=\d)[:.,]00\b", "", text)).replace(" ", "")

    return bool(strip(left)) and strip(left) == strip(right)


def _same_numbers(left: str, right: str) -> bool:
    """«Раз, два, три» и «1, 2, 3» — один и тот же счёт, записанный по-разному."""
    def counted(text: str) -> str:
        return _COUNTING_ONE.sub("один", normalize_text(text))

    return bool(_LATIN_OR_DIGIT.search(left + right)) and _equivalent(counted(left), counted(right))


# Сколько «услышано» и «вариант» должны быть похожи по звучанию, чтобы спор был о слове, а не
# о разных кусках речи. Замер на диктовке 2026-10-20: сбой проверяющей и сдвиг пары — ниже 0,5
# (сбой проверяющей: «Сначала я проверяю, ты» → «Дверь открывали»; сдвиг: «Нормально» → «Загородного шоссе нормальным»),
# настоящие места — от 0,5 («коле» → «Толе», «клон» → Claude) и выше («Fix by Glocy» 0,73).
# Сдвиг пары около 0,5 («минут. Потом» → «на ветку ореху. Про Dashboard») отсекает
# второе условие: длина сторон расходится больше чем на `LATIN_EXTRA_WORDS` слова.
SOUND_SIMILARITY = 0.5
SAME_SCRIPT_SIMILARITY = 0.7


def _cyrillic_only(text: str) -> bool:
    return bool(_HAS_CYRILLIC.search(text)) and not _LATIN_LETTER_ANY.search(text)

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


def _plain_phrase(piece: str) -> bool:
    """Кусок из одних обычных слов языка: «у тебя» — речь, а не искажённый термин."""
    words = [word for word in normalize_text(piece).split() if word]
    return bool(words) and all(is_natural_word(word) for word in words)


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


def _same_word(left: str, right: str) -> bool:
    """Одно слово в разных формах: «Итерациях» и «Миграция» — общая основа, разные окончания."""
    a, b = normalize_text(left), normalize_text(right)
    if not a or not b or " " in a or " " in b:
        return False
    common = 0
    for x, y in zip(a, b):
        if x != y:
            break
        common += 1
    return common >= 4 and common >= max(len(a), len(b)) - 2


def classify(item: ReviewItem, terms: TermIndex) -> tuple[str, TermHit | None] | None:
    """Вид сомнения или None, если расхождение не на термине.

    У найденного термина `piece` — кусок основной, который он заменяет; если термин нашёлся
    только у проверяющей, места в основной нет и `piece` пуст.
    """
    if item.kind in EXCLUDED_KINDS:
        return None
    if _same_numbers(item.primary_span, item.verifier_span):
        return None
    longest = max(len(item.primary_span.split()), len(item.verifier_span.split()))
    primary_hit = verifier_hit = None
    if len(terms):
        primary_hit = terms.match(item.primary_span)
        verifier_hit = terms.match(item.verifier_span)
    if primary_hit is not None and normalize_text(primary_hit.piece) == normalize_text(primary_hit.canonical):
        # Основная уже написала термин словом целиком («…CRM. Короче, CRM API…» → «Короче»):
        # спор в этом месте не о нём.
        primary_hit = None
    hits = [found for found in (primary_hit, verifier_hit) if found is not None]
    if hits:
        hit = max(hits, key=lambda found: (SOURCE_FACTOR[found.source], found.score))
        if primary_hit is not None and hit.canonical == primary_hit.canonical:
            # Тот же термин нашёлся и у основной: у неё известен кусок, заменяем только его.
            hit = primary_hit
        russian_heard = (
            _HAS_CYRILLIC.search(hit.piece if hit is primary_hit else item.primary_span)
            and not _HAS_CYRILLIC.search(hit.canonical)
        )
        if russian_heard and (
            (hit.source == "project" and (hit.plain or not _LATIN_OR_DIGIT.search(item.verifier_span)))
            # Личный словарь — только похожее на слух, а не алиас: «ноушн» Антон завёл сам,
            # «продукте» → product совпало по звучанию, а обе модели слышали русское слово.
            or (hit.source == "personal" and hit.score < 1.0 and not _LATIN_OR_DIGIT.search(item.verifier_span))
        ):
            # Основная написала русское слово, термин проекта — латиницей. Обе модели слышали русское
            # («истории» → History) или термин — обычное английское слово («видео» → video):
            # это не ошибка распознавания, а перевод.
            return None
        if hit is not primary_hit:
            # Термин нашёлся только у проверяющей: заменять пришлось бы весь фрагмент основной.
            # Это честно, только если фрагмент не длиннее самого термина на слово:
            # «не вар четыре» → WorkSpace съедает «четыре», «истории про отпуск» → History — полфразы.
            primary_words = len(item.primary_span.split())
            if primary_words > len(hit.canonical.split()) + 1:
                return None
            hit = replace(hit, piece="")
        # Основная уже написала канон, а у проверяющей ни термина, ни латиницы:
        # права основная («Искра» против «искрит»), спрашивать нечего.
        if (
            (verifier_hit is None or verifier_hit.canonical == hit.canonical)
            and _writes_canonical(item.primary_span, hit.canonical)
            and not _LATIN_OR_DIGIT.search(item.verifier_span)
        ):
            return None
        return hit.source, hit
    if longest > MAX_SPAN_WORDS:
        # Длинный фрагмент без термина — срыв одной из моделей (Whisper
        # дописывает фразу в паузу), а не спорное название.
        return None
    if not without_fillers(normalize_text(item.primary_span)) and longest > 2:
        return None
    if _same_time(item.primary_span, item.verifier_span):
        return None
    if _LATIN_OR_DIGIT.search(item.primary_span) or _LATIN_OR_DIGIT.search(item.verifier_span):
        return "latin", None
    if _proper_noun(item):
        return "proper", None
    return None


def rejected_keys(pairs: Iterable[tuple[str, str]]) -> frozenset[tuple[str, str]]:
    """Отклонённые пользователем пары «услышано → вариант» в виде ключей отбора."""
    return frozenset((normalize_text(heard), normalize_text(suggestion)) for heard, suggestion in pairs)


def select_doubts(
    items: Iterable[ReviewItem],
    terms: TermIndex,
    limit: int = DEFAULT_LIMIT,
    rejected: frozenset[tuple[str, str]] = frozenset(),
) -> tuple[list[Doubt], int]:
    """Фильтр терминов, ранжирование, обрезка. Возвращает (top-N, всего кандидатов).

    `rejected` — ключи `rejected_keys`: пары, которые пользователь отклонил, не предлагаются.
    """
    ranked: list[tuple[tuple, Doubt]] = []
    seen: set[tuple[str, str]] = set()
    for item in items:
        primary_span, verifier_span = _strip_fillers(item.primary_span), _strip_fillers(item.verifier_span)
        if not _trim(primary_span) or not _trim(verifier_span):
            # Пустое услышанное заменять нечем (вставка проверяющей), пустой вариант — не вопрос.
            continue
        if not _without_numbers(primary_span) and not _without_numbers(verifier_span):
            # Число против числа («шестидесятый» → «шести тысяч»): решает правило чисел, не словарь.
            continue
        item = replace(item, primary_span=primary_span, verifier_span=verifier_span)
        verdict = classify(item, terms)
        if verdict is None:
            continue
        kind, hit = verdict
        # Канон словаря — только если основная написала не его: иначе спорить
        # не о чем, а предлагать стоит написание проверяющей.
        heard = item.primary_span.strip()
        suggestion = item.verifier_span.strip()
        if hit is not None:
            # Заменяем только кусок с термином, а не весь фрагмент расхождения:
            # «два, три» → канон, а не «Раз, два, … десять» → канон.
            piece = _trim(hit.piece)
            if piece and normalize_text(hit.canonical) != normalize_text(piece):
                heard, suggestion = piece, hit.canonical
            elif normalize_text(hit.canonical) != normalize_text(heard):
                suggestion = hit.canonical
        if not suggestion or normalize_text(suggestion) == normalize_text(heard):
            continue
        if hit is not None and not hit.piece and sounds_alike(heard, hit.canonical) < (
            SAME_SCRIPT_SIMILARITY if _cyrillic_only(heard) and _cyrillic_only(hit.canonical) else SOUND_SIMILARITY
        ):
            # Термин только у проверяющей, а на слух не похож («История» → «Искра»): пара сдвинута.
            # Кириллица против кириллицы сравнивается без транслита — и порог выше: «клон» → Claude
            # даёт 0,5 через транслит, «История» → «Искра» — 0,57 напрямую.
            continue
        if kind == "proper" and _plain_phrase(heard):
            # Заглавная у служебного слова («но» → «На») — не имя.
            continue
        piece_hit = hit is not None and bool(_trim(hit.piece)) and heard == _trim(hit.piece)
        if piece_hit:
            # Совпадение со словарём по звучанию на куске из обычных слов («у тебя» ≈ «ютубе» → YouTube):
            # обе модели слышали речь. Точный алиас (score 1) сюда не попадает.
            if hit.score < 1.0 and _plain_phrase(heard):
                continue
        else:
            # Кроме термина на куске основной (его звучание уже сверил словарь), спор должен быть
            # о похожем на слух: иначе в пару попали разные куски речи или сбой проверяющей.
            # Имя у проверяющей — замена слова словом: лишние слова вокруг значат, что пара сдвинута
            # («подрядчика нормально.» → «подрядчики нормальные. Про Риту.»). Английской фразе — запас.
            extra = 1 if kind == "proper" else LATIN_EXTRA_WORDS
            if abs(len(heard.split()) - len(suggestion.split())) > extra:
                continue
            if _DIGIT.search(heard + suggestion):
                # Цифры против слов — не вопрос пользователю: как писать число, решает правило
                # «числа цифрами» (`speech_rules`), а не словарь. Цифры без числа напротив
                # («Ну Настраницей.» → «на странице 7») сверяются по остальным словам.
                heard_rest, suggestion_rest = _without_numbers(heard), _without_numbers(suggestion)
                # Число с обеих сторон («Тринадцатый нормально» → «13 нормальный») — спор о числе.
                both_numbers = heard_rest != _trim_words(heard) and suggestion_rest != _trim_words(suggestion)
                if not heard_rest or not suggestion_rest or both_numbers or _same_word(heard_rest, suggestion_rest):
                    continue
                similarity = sounds_alike(heard_rest, suggestion_rest)
            else:
                similarity = sounds_alike(heard, suggestion)
            if similarity < SOUND_SIMILARITY:
                continue
            # Латиница основной против кириллицы проверяющей («Cloud Storage» → «клауд-сторадж»,
            # «CRM» → «ЦРМ»): термин латиницей на транслит не меняем, как и в `take_verifier_latin`.
            if _latin_words(heard) > _latin_words(suggestion) and _HAS_CYRILLIC.search(suggestion):
                continue
        key = (normalize_text(heard), normalize_text(suggestion))
        if key in seen or key in rejected:
            continue
        seen.add(key)
        doubt = Doubt(
            heard=heard,
            suggestion=suggestion,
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
