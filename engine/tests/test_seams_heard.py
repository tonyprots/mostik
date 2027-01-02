"""Стык окон, услышанный целиком: знак и заглавную ставит модель, а не граница окна."""
from __future__ import annotations

import numpy as np
import pytest
from conftest import SR, FakePool, pcm16, silence, tone

from mostik_engine import session as session_mod
from mostik_engine.seams import join_seam, join_windows, split_heard
from mostik_engine.session import Session


@pytest.mark.parametrize("left, together, expected", [
    # Точки и вопроса посреди фразы нет, заглавная уходит.
    ("Надо заказать краску и.", "Надо заказать краску и новые кисти.", ("Надо заказать краску и", "новые кисти.")),
    ("Открой список задач?", "Открой список задач на неделю.", ("Открой список задач", "на неделю.")),
    # Настоящие конец фразы, вопрос и имя остаются.
    ("Стены высохли.", "Стены высохли. Когда приедет мастер?", ("Стены высохли.", "Когда приедет мастер?")),
    ("Кто поедет", "Кто поедет? Сергей не ответил.", ("Кто поедет?", "Сергей не ответил.")),
    ("Напиши письмо.", "Напиши письмо Ольге.", ("Напиши письмо", "Ольге.")),
    # Знак появляется там, где его не было.
    ("Я думаю", "Я думаю, что успеем.", ("Я думаю,", "что успеем.")),
    ("Это наш склад.", "Это наш склад — самый большой.", ("Это наш склад", "— самый большой.")),
    # Начало контекста обрезано по звуку, слово на стыке расслышано чуть иначе.
    ("Утром мы открыли большой персептрон.", "рыли большой перцептрон и проверили.", ("Утром мы открыли большой персептрон", "и проверили.")),
    ("Он сказал «готово».", "Он сказал «готово», и ушёл.", ("Он сказал «готово»,", "и ушёл.")),
    # Другие языки: существительное с заглавной, артикль без неё.
    ("Wir brauchen neue.", "Wir brauchen neue Farbe.", ("Wir brauchen neue", "Farbe.")),
    ("Öffne die Einstellungen.", "Öffne die Einstellungen und suche.", ("Öffne die Einstellungen", "und suche.")),
    ("I think that.", "I think that I can't come.", ("I think that", "I can't come.")),
])
def test_seam_comes_from_the_joint_answer(left, together, expected):
    assert split_heard(left, together) == expected


@pytest.mark.parametrize("left, together", [
    ("Стены высохли.", "Стены высохли."),               # нового текста нет
    ("Стены высохли.", "Совсем другая фраза."),         # стык не нашёлся
    ("Бери кисти и", "Краску и лак тоже."),             # «и» случайное: перед ним другое слово
    ("", "Стены высохли."), ("Стены высохли.", ""), ("…", "Да."),
    ("今天天气很好。", "今天天气很好我们去公园。"),          # письмо без пробелов: стык не разделить
])
def test_no_seam_means_separate_recognition(left, together):
    assert split_heard(left, together) is None


def test_repeated_words_are_not_lost():
    assert split_heard("Ну да.", "Ну да, да, конечно.") == ("Ну да,", "да, конечно.")


def test_same_short_answers_in_a_row_are_not_doubled():
    assert split_heard("Да.", "Да. Да. Конечно.", "Да.") == ("Да.", "Конечно.")
    pool = ScriptPool("Да.", "Да. Да.", "Да. Да. Конечно.")
    assert _dictate(pool, 1, 1, 1)[1]["text"] == "Да. Да. Конечно."


def test_heard_seam_is_final():
    # Модель услышала обе стороны и оставила точку перед «И» — правило её больше не снимает.
    assert join_windows(["Это всё.", "И это важно."], "ru") == "Это всё и это важно."
    assert join_windows(["Это всё.", "И это важно."], "ru", [False, True]) == "Это всё. И это важно."


def test_fallback_lowers_a_capital_after_an_unfinished_window():
    assert join_seam("Позвони", "Сегодня вечером.", "ru") == "Позвони сегодня вечером."
    assert join_seam("Напиши", "Сергею.", "ru") == "Напиши Сергею."
    assert join_seam("Открой", "API.", "ru") == "Открой API."
    assert join_seam("Wir brauchen", "Farbe.", "de") == "Wir brauchen Farbe."


class ScriptPool(FakePool):
    """Отвечает по очереди; помнит длину звука каждого вызова."""

    def __init__(self, *answers: str) -> None:
        super().__init__()
        self.answers = list(answers)

    def recognize(self, waveform, language, **kwargs):
        self.recognized.append(len(waveform) / SR)
        return self.answers.pop(0)


def _dictate(pool, *spans: float, language: str = "ru", **attrs) -> tuple[Session, dict, list[str]]:
    events: list[dict] = []
    session = Session("s", language, pool=pool, emit=events.append)
    for name, value in attrs.items():
        setattr(session, name, value)
    for seconds in spans:
        session.append(pcm16(np.concatenate([tone(seconds), silence(0.6)])))
        session.step()
    result = session.finish()
    return session, result, [event["text"] for event in events if event["event"] == "partial"]


def test_dictation_has_no_false_sentence_ends():
    pool = ScriptPool("Поставь на страницу?", "Поставь на страницу большую кнопку.", "большую кнопку. Кто её проверит?")
    session, result, live = _dictate(pool, 2, 7, 3)
    assert result["text"] == "Поставь на страницу большую кнопку. Кто её проверит?"
    assert live[-1] == result["text"] == result["raw_text"], "живой текст и итог совпадают"
    assert pool.recognized[1] > 9 and pool.recognized[2] == pytest.approx(8.4, abs=0.3), "контекст — не больше 5 с"


def test_unmatched_seam_falls_back_to_the_window_alone():
    pool = ScriptPool("Поставь на страницу.", "Совсем иное.", "Большую кнопку.")
    _, result, _ = _dictate(pool, 2, 2)
    assert result["text"] == "Поставь на страницу. Большую кнопку." and len(pool.recognized) == 3


def test_no_context_when_recognition_lags_or_stop_would_wait():
    pool = ScriptPool("Раз.", "Два.")
    session = Session("s", "ru", pool=pool)
    session.append(pcm16(np.concatenate([tone(2), silence(0.6)])))
    session.step()
    session.append(pcm16(np.concatenate([tone(2), silence(0.6)])))
    original = pool.speech_spans

    def slow(waveform, **kwargs):  # пока работал VAD, пришло ещё пять секунд
        spans = original(waveform, **kwargs)
        session.append(pcm16(silence(5)))
        return spans

    pool.speech_spans = slow
    session.step()
    assert pool.recognized[1] < 3

    pool = ScriptPool("Раз.", "Два.")
    session = Session("s", "ru", pool=pool)
    session.append(pcm16(np.concatenate([tone(2), silence(0.6), tone(2)])))
    session.step()
    session.asr_rate = 0.5  # пять секунд контекста — ещё 2,5 с ожидания после отпускания клавиши
    session.begin_stop()
    session.finish()
    assert len(pool.recognized) == 2 and pool.recognized[1] < 3


def test_failed_or_foreign_window_is_not_a_context():
    # «Okay.» из шума в итог не идёт, и стык с ним ничего не решает.
    pool = ScriptPool("Отправь отчёт.", "Okay.", "Отправь отчёт завтра.")
    pool.answers.insert(1, "Отправь отчёт.")  # вместе с прошлым окном нового текста нет — спросили отдельно
    session, result, _ = _dictate(pool, 2, 2, 2)
    assert result["text"] == "Отправь отчёт завтра."
    assert session.windows[2].heard_after == 0


def test_polish_stream_gets_settled_windows():
    class Stream:
        def __init__(self):
            self.fed = []

        def feed(self, text):
            self.fed.append(text)

    stream = Stream()
    pool = ScriptPool("Поставь.", "Поставь большую кнопку.", "большую кнопку сюда.")
    _, result, _ = _dictate(pool, 2, 2, 2, polish_stream=stream)
    assert " ".join(stream.fed) == result["text"] == "Поставь большую кнопку сюда."


def test_language_switch_hears_windows_again():
    pool = ScriptPool("One.", "One two.", "Раз.", "Раз, два.")
    session = Session("s", "en", pool=pool)
    for _ in range(2):
        session.append(pcm16(np.concatenate([tone(2), silence(0.6)])))
        session.step()
    session.language_info = {}
    session.language = "ru"
    session._redo_windows()
    assert session.finish()["text"] == "Раз, два." and session_mod.CONTEXT_S == 5.0
