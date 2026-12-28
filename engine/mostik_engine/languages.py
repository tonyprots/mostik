"""Языки диктовки и встреч: один список для распознавания, причёсывания и сводок.

Русский распознаёт GigaAM, десять европейских — Parakeet, все остальные — Whisper Turbo (`models.primary_entry`). В списке те языки
Whisper, для которых OpenAI заявляла ошибку ниже 50 % слов; остальные он знает слишком плохо, чтобы
предлагать их человеку. Тот же список в том же порядке — `DictationLanguages` в MostikCore
(`tests/test_languages.py` сверяет их).

Правила речи, поиск сомнений и подсказки моделям написаны для русского и английского. У других
языков инструкции модели английские с приказом отвечать на языке текста (`output_rule`), а правила,
завязанные на слова, не применяются: немецкое «um» и португальское «um» — не английская заминка.
"""
from __future__ import annotations

import re

# Код Whisper → английское название (его читает модель).
NAMES = {
    "ru": "Russian", "en": "English",
    "af": "Afrikaans", "ar": "Arabic", "az": "Azerbaijani", "be": "Belarusian", "bg": "Bulgarian",
    "bs": "Bosnian", "ca": "Catalan", "cs": "Czech", "cy": "Welsh", "da": "Danish", "de": "German",
    "el": "Greek", "es": "Spanish", "et": "Estonian", "fa": "Persian", "fi": "Finnish", "fr": "French",
    "gl": "Galician", "he": "Hebrew", "hi": "Hindi", "hr": "Croatian", "hu": "Hungarian", "hy": "Armenian",
    "id": "Indonesian", "is": "Icelandic", "it": "Italian", "ja": "Japanese", "kk": "Kazakh",
    "kn": "Kannada", "ko": "Korean", "lt": "Lithuanian", "lv": "Latvian", "mi": "Maori",
    "mk": "Macedonian", "mr": "Marathi", "ms": "Malay", "ne": "Nepali", "nl": "Dutch", "no": "Norwegian",
    "pl": "Polish", "pt": "Portuguese", "ro": "Romanian", "sk": "Slovak", "sl": "Slovenian",
    "sr": "Serbian", "sv": "Swedish", "sw": "Swahili", "ta": "Tamil", "th": "Thai", "tl": "Tagalog",
    "tr": "Turkish", "uk": "Ukrainian", "ur": "Urdu", "vi": "Vietnamese", "zh": "Chinese",
}
SUPPORTED = tuple(NAMES)
# macOS и Whisper зовут один язык по-разному.
ALIASES = {"nb": "no", "nn": "no", "iw": "he", "fil": "tl", "in": "id", "cmn": "zh"}


def normalize(code: object) -> str | None:
    """«de-DE» → «de», «nb_NO» → «no»; язык не из списка — None."""
    base = str(code or "").strip().lower().replace("_", "-").split("-")[0]
    base = ALIASES.get(base, base)
    return base if base in NAMES else None


def prompt_language(language: str | None) -> str:
    """Язык инструкции модели и заголовков файлов: русский — для русского (и когда язык не указан,
    как у старых встреч), для остальных — английский."""
    return "ru" if language in (None, "", "auto", "ru") else "en"


def ruled(language: str | None) -> bool:
    """Есть ли у языка свои правила речи, филлеры и слова-поправки."""
    return language in ("ru", "en")


def output_rule(language: str | None) -> str:
    """Приказ отвечать на языке текста; у русского и английского он уже в самой инструкции."""
    if language in (None, "ru", "en") or language not in NAMES:
        return ""
    name = NAMES[language]
    return (f"\n\nLanguage: the source text is in {name}. Write every piece of text you produce in {name}, even though "
            f"these instructions and examples are in English. Apply the rules about filler words and self-corrections "
            f"to their {name} equivalents. Do not translate. Keep JSON keys, tags and speaker labels exactly as specified.")


def localize(prompt: str, language: str | None) -> str:
    """Английская инструкция для языка без своей: «Write in English.» → на языке текста."""
    rule = output_rule(language)
    if not rule:
        return prompt
    return prompt.replace("Write in English.", f"Write in {NAMES[language]}.") + rule


# Китайское и японское письмо вместе с их знаками препинания. Тайское сюда не входит: слова в нём
# слитны, но между фразами пробел ставят.
_CJK = re.compile(r"[\u3000-\u30ff\u3400-\u4dbf\u4e00-\u9fff\uff00-\uffef]")


_HAN = re.compile(r"[\u3400-\u4dbf\u4e00-\u9fff]")
_SYLLABIC = re.compile(r"[\u3040-\u30ff\uac00-\ud7af]")


def alphabetic_length(text: str) -> int:
    """Длина текста в буквах алфавита: иероглиф заменяет около четырёх букв, знак каны или хангыля — двух.
    Нужна, чтобы сравнивать длину текста с его переводом."""
    return len(text) + 3 * len(_HAN.findall(text)) + len(_SYLLABIC.findall(text))


def glue(left: str, right: str) -> str:
    """Склейка соседних кусков речи: через пробел, а китайский и японский — встык."""
    if not left or not right:
        return left + right
    return left + ("" if _CJK.match(left[-1]) or _CJK.match(right[0]) else " ") + right
