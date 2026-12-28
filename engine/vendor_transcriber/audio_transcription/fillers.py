"""Удаление филлеров из читаемой расшифровки.

Дословная гипотеза остаётся как есть; из readable убираются «э-э-э», «а-а»,
«хмм», «ам», «um» и подобные звуки, которые модель честно распознала, но
которые в читаемом тексте только мешают. Слово после убранного филлера в
начале предложения получает заглавную букву. Заодно расставляются пробелы,
которые GigaAM теряет у тире и кавычек.

В русской речи GigaAM слышит в паузах, вздохах и шуме английские междометия: «Mhm.»,
«Okay.», «Yeah.» — чаще всего последним предложением окна. Для `language="ru"` они
снимаются тоже (`strip_foreign_interjections`), в английской речи остаются.
"""
from __future__ import annotations

import re

from .models import Segment

_TOKEN = re.compile(
    r"(?<![\w-])(?:э(?:-э)*|а(?:-а)+|и(?:-и)+|м(?:-м)+|м{2,}|х+м+|ам|эм+|uh+|um+|erm|hmm+)(?![\w-])",
    re.IGNORECASE,
)
# В других языках «um», «am», «ам» и «и» бывают словами (немецкое «um 8 Uhr», португальское «um dia»):
# снимаются только звуки, которые словом не бывают.
_TOKEN_OTHER = re.compile(r"(?<![\w-])(?:uh+m*|h?m{3,}|hmm+|э(?:-э)+|а(?:-а)+|м(?:-м)+)(?![\w-])", re.IGNORECASE)
_RULED = (None, "ru", "en")
_SENTENCE_END = '.!?…»"'
# Эти звуки бывают и словами: «5 мм», «размера эм», «вариант Э». «Эм», «ам» и «мм» внутри фразы
# снимаются, только если отделены запятой или многоточием; после числа «мм» — миллиметры;
# заглавная «Э» внутри фразы — название буквы.
_AMBIGUOUS = frozenset({"э", "эм", "ам", "мм"})
_AFTER_NUMBER = re.compile(r"\d\s?$")


def _is_word(text: str, start: int, end: int) -> bool:
    """Совпадение — не филлер, а слово: единица после числа, название буквы или размера."""
    token = text[start:end]
    if token.lower() not in _AMBIGUOUS:
        return False
    before = text[:start].rstrip(" \t")
    if token.lower() == "мм" and _AFTER_NUMBER.search(text[:start]):
        return True
    if not before or before[-1] in _SENTENCE_END:
        return False
    if len(token) == 1:
        return token.isupper()
    return before[-1] not in ",;…" and not re.match(r"\s*(?:[,;…]|\.{2,})", text[end:])


# Звуки латиницей и «мхм» — не слова: в русской речи снимаются где угодно.
_FOREIGN_SOUND = re.compile(
    r"(?<![\w-])(?:m+-?h+-?m+|uh-?h?uh|u+h-?hu+h|mm-?hm+|a+h{2,}|м+-?[хг]-?м+|мх[ыу]м)(?![\w-])", re.IGNORECASE
)
# Английские слова-паразиты: снимаются только отдельным предложением рядом с русским текстом
# («Отправь отчёт. Okay.») или последним словом после запятой. «Yes», «no» и «thanks» сюда не входят:
# это ответы. «OK» прописными — подпись кнопки, «окей» кириллицей — сказанное слово.
_FOREIGN_NEVER_RUSSIAN = frozenset({"yeah", "yep", "yup", "huh", "oh", "ah", "uh", "um"})
_FOREIGN_WORDS = _FOREIGN_NEVER_RUSSIAN | {"okay", "okey", "ok", "alright", "right", "so", "well"}
# Точка внутри «2.0», «ok.ru» и имени файла предложение не кончает: после знака нужен пробел или конец.
_SENTENCE = re.compile(r".*?(?:[.!?…]+[»\")]*(?=\s|$)|$)\s*", re.S)
_LAST_AFTER_COMMA = re.compile(r",\s*(okay|okey|yeah|yep|yup|huh)(?=[.…]*$)", re.IGNORECASE)
_CYRILLIC = re.compile(r"[А-Яа-яЁё]")


# GigaAM E2E приклеивает тире и кавычки к слову: «пункт— про», «этап—2»,
# «раздела«Отчёты»». Между
# двумя цифрами тире остаётся: «30—50%» — диапазон.
_DASH = re.compile("—")
_GLUED_QUOTES = (
    (re.compile(r"(?<=\w)«"), " «"),
    (re.compile(r"»(?=\w)"), "» "),
)


def _space_dash(match: re.Match[str]) -> str:
    text, at = match.string, match.start()
    left = text[at - 1] if at > 0 else ""
    right = text[at + 1] if at + 1 < len(text) else ""
    if left.isdigit() and right.isdigit():
        return "—"
    return f"{' ' if left.isalnum() else ''}—{' ' if right.isalnum() else ''}"


def fix_punctuation_spacing(text: str, language: str | None = None) -> str:
    """Отделяет пробелами тире и кавычки-ёлочки, приклеенные к слову. Только для русского и английского:
    у немецких кавычек »…« стороны обратные, а в китайском тире пробелами не отделяют."""
    if language not in _RULED:
        return text
    out = _DASH.sub(_space_dash, text)
    for pattern, replacement in _GLUED_QUOTES:
        out = pattern.sub(replacement, out)
    return out


def _is_foreign(sentence: str, words: frozenset[str] = _FOREIGN_WORDS) -> bool:
    """Предложение целиком из английских слов-паразитов; вопрос («Okay?») и «OK» — не они."""
    if "?" in sentence:
        return False
    found = re.findall(r"[^\W_]+", sentence)
    return bool(found) and all(word.lower() in words and word != "OK" for word in found)


def foreign_only(parts: list[str], words: frozenset[str] = _FOREIGN_WORDS) -> list[bool]:
    """Какие куски речи подряд — одни английские паразиты среди русского текста.

    Соседи (ближайшие куски, которые сами не паразиты) должны быть русскими: внутри английской
    цитаты «Okay.» остаётся, как и диктовка, где кроме него ничего нет.
    """
    parts = [_strip_tokens(part, _FOREIGN_SOUND)[0] for part in parts]  # «Mhm. Okay.» — тоже паразиты
    junk = [_is_foreign(part, words) for part in parts]
    # Сосед из одних звуков или паразитов ничего о языке речи не говорит — смотрим дальше него.
    solid = [bool(part) and not _is_foreign(part) for part in parts]
    result = []
    for index, flag in enumerate(junk):
        around = [next((parts[i] for i in order if solid[i]), None)
                  for order in (range(index - 1, -1, -1), range(index + 1, len(parts)))]
        near = [part for part in around if part is not None]
        result.append(flag and bool(near) and all(_CYRILLIC.search(part) for part in near))
    return result


def strip_foreign_interjections(text: str) -> tuple[str, int]:
    """Русский текст без английских звуков и слов-паразитов, которые модель услышала в паузе или шуме."""
    text, sounds = _strip_tokens(text, _FOREIGN_SOUND)
    sentences = [match.group(0) for match in _SENTENCE.finditer(text) if match.group(0)]
    junk = foreign_only(sentences)
    removed = sum(junk)
    out = "".join(part for part, flag in zip(sentences, junk) if not flag).rstrip() if removed else text
    # «Отправь отчёт, okay.» — русским должно быть само последнее предложение.
    last = _LAST_AFTER_COMMA.search(out)
    if last and _CYRILLIC.search(re.split(r"[.!?…]", out[:last.start()])[-1]):
        out, removed = out[:last.start()] + out[last.end():], removed + 1
    return out, removed + sounds


def strip_fillers(text: str, language: str | None = None) -> tuple[str, int]:
    """Возвращает текст без филлеров и число убранных; для `ru` — и без английских паразитов."""
    out, removed = _strip_tokens(text, _TOKEN if language in _RULED else _TOKEN_OTHER)
    if language != "ru":
        return out, removed
    out, foreign = strip_foreign_interjections(out)
    return out, removed + foreign


def _strip_tokens(text: str, pattern: re.Pattern[str]) -> tuple[str, int]:
    out = text
    removed = 0
    position = 0
    while True:
        match = pattern.search(out, position)
        if match is None:
            break
        start, end = match.span()
        if _is_word(out, start, end):
            position = end
            continue
        removed += 1
        own_sentence = re.match(r"[.!?…]+\s*", out[end:])
        tail = own_sentence or re.match(r"[,;:]?\s*", out[end:])
        before = out[:start].rstrip()
        after = out[end + tail.end():]
        at_sentence_start = not before or before[-1] in _SENTENCE_END
        if at_sentence_start and after and after[0].islower():
            after = after[0].upper() + after[1:]
        out = f"{before} {after}" if before and after else before + after
        position = len(before)
    return out.strip(), removed


def strip_filler_segments(segments: list[Segment], language: str | None = None) -> tuple[list[Segment], int]:
    """Убирает филлеры из сегментов; окно, состоявшее из одних филлеров, выпадает.

    Для `ru` выпадает и окно из одних «Yeah.» среди русских; «Okay.» отдельным окном остаётся:
    на встрече это может быть ответ собеседника.

    Пробелы у тире и кавычек чинятся здесь же: это единственная точка, через
    которую идут и ранний текст для буфера, и readable.md.
    """
    result: list[Segment] = []
    total = 0
    alone = (foreign_only([segment.text for segment in segments], _FOREIGN_NEVER_RUSSIAN)
             if language == "ru" else [False] * len(segments))
    for segment, junk in zip(segments, alone):
        if junk:
            total += 1
            continue
        text, removed = strip_fillers(segment.text, language)
        total += removed
        text = fix_punctuation_spacing(text, language)
        if not text:
            continue
        result.append(
            Segment(segment.start, segment.end, text, segment.confidence, segment.speakers)
            if text != segment.text
            else segment
        )
    return result, total
