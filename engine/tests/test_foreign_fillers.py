"""Английские слова-паразиты, которые GigaAM слышит в паузах и шуме русской речи."""
from __future__ import annotations

import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from mostik_engine import session as S  # noqa: E402 — добавляет vendor_transcriber в путь
from audio_transcription.fillers import strip_filler_segments, strip_fillers  # noqa: E402
from audio_transcription.models import Segment  # noqa: E402


@pytest.mark.parametrize("raw, expected", [
    ("Отправь отчёт завтра. Okay.", "Отправь отчёт завтра."),
    ("Отправь отчёт завтра. Mhm.", "Отправь отчёт завтра."),
    ("Отправь отчёт завтра. Mm-hmm. Yeah.", "Отправь отчёт завтра."),
    ("Отправь отчёт завтра, okay.", "Отправь отчёт завтра."),
    ("Отправь отчёт завтра mhm", "Отправь отчёт завтра"),
    ("Готово? Yeah.", "Готово?"),
    ("Okay. Отправь отчёт.", "Отправь отчёт."),
    ("Первое. Okay. Второе.", "Первое. Второе."),
    ("Mhm, отправь отчёт.", "Отправь отчёт."),
    ("Так, мхм, ладно.", "Так, ладно."),
    ("Mhm.", ""),
])
def test_junk_is_removed_from_russian(raw, expected):
    assert strip_fillers(raw, "ru")[0] == expected


@pytest.mark.parametrize("raw", [
    "Okay.", "Окей, отправляй.", "Отправляй. Окей.", "Угу. Ага.", "Нажми OK.", "Нажми кнопку. OK.",
    "Напиши слово okay в заголовке.", "Отправим завтра. Okay?", "Отправим завтра, okay?",
    "Он ответил. Yes.", "Он ответил. Thanks.", "Открой so.py и right.css.", "Версия 2.0. Файл well.txt.", "Зайди на сайт. ok.ru. Потом закрой.",
    "Проверь https://example.com/ok. Потом закрой.",
    "Он сказал так. We are done. Okay. Let's go. И ушёл.",
])
def test_real_words_stay_in_russian(raw):
    assert strip_fillers(raw, "ru") == (raw, 0)


@pytest.mark.parametrize("language", ["en", None])
def test_english_speech_is_untouched(language):
    raw = "We are done. Okay. Mhm. Yeah."
    assert strip_fillers(raw, language) == (raw, 0)


def _segments(*texts: str) -> list[Segment]:
    return [Segment(float(i), i + 1.0, text) for i, text in enumerate(texts)]


def test_meeting_windows():
    kept, removed = strip_filler_segments(
        _segments("Отправим завтра. Okay.", "Mhm.", "Yeah.", "Okay.", "Да, согласен."), "ru")
    # «Okay.» отдельной репликой может быть ответом собеседника.
    assert [segment.text for segment in kept] == ["Отправим завтра.", "Okay.", "Да, согласен."]
    assert removed == 3
    english = _segments("We are done.", "Yeah.")
    assert strip_filler_segments(english, "en") == (english, 0)


class _Pool:
    def __init__(self, texts):
        self.texts = iter(texts)

    def speech_spans(self, waveform):
        # Окна по 12 с: в одно окно (до 20 с) они не пакуются.
        rate = S.SAMPLE_RATE
        return [(at, at + 11 * rate) for at in range(0, len(waveform), 12 * rate)]

    def recognize(self, waveform, language, hotwords=None):
        return next(self.texts)


def _dictate(texts, language="ru"):
    session = S.Session("s", language, pool=_Pool(texts))
    session.append(b"\0\0" * S.SAMPLE_RATE * 12 * len(texts))
    return session.finish()


@pytest.mark.parametrize("texts, expected", [
    (["Отправь отчёт завтра.", "Okay."], "Отправь отчёт завтра."),
    (["Завтра.", "Okay."], "Завтра."),  # склейка окон не прячет паразита внутрь фразы
    (["Отправь отчёт. Mhm.", "Потом позвони."], "Отправь отчёт. Потом позвони."),
    (["Отправь отчёт.", "Mhm.", "Okay."], "Отправь отчёт."),
    (["Завтра.", "Mhm. Okay."], "Завтра."),
    (["Длина 5", "мм."], "Длина 5 мм."),  # единицу защищает число из прошлого окна
    (["Вариант", "Э лучше."], "Вариант Э лучше."),
    (["Okay."], "Okay."),  # кроме него ничего не сказано — это и есть диктовка
])
def test_dictation(texts, expected, windows_apart):
    final = _dictate(texts)
    assert final["text"] == expected
    assert final["raw_text"] == " ".join(texts)


def test_english_dictation_keeps_okay(windows_apart):
    assert _dictate(["We are done.", "Okay."], "en")["text"] == "We are done. Okay."
