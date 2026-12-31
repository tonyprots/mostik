"""Автоопределение языка диктовки только из списка пользователя (L5).

Список приходит от приложения (`start.languages`): по умолчанию это языки Mac из
`Locale.preferredLanguages`, пересечённые со списком `languages.SUPPORTED`. Если в нём
один язык — определять нечего. Иначе первые секунды речи уходят Whisper (тот же процесс,
что проверяет русский): он даёт вероятности языков, и из них берётся лучший
среди разрешённых. Меньше `MIN_SPEECH_S` речи не спрашиваем, пока запись идёт: по фразе
в секунду Whisper принимает русский за английский, а потом «расшифровывает» русскую речь
переводом (язык выбирается один раз на всю диктовку). Не ответил вовремя или не уверен — язык по умолчанию из Настроек;
опоздавший ответ всё равно применяется: уже распознанные окна распознаются заново
(`Session._apply_late_language`), а в `final.language_detect` остаётся причина отката.
"""
from __future__ import annotations

from typing import Iterable, Mapping

from . import languages

DETECT_SECONDS = 8.0
# Столько речи нужно, чтобы верить ответу. До этого окна идут на языке по умолчанию, а сменится
# язык — распознаются заново.
MIN_SPEECH_S = 3.0
TIMEOUT_S = 3.0
# После `stop` срок ответа считается от готовности процесса Whisper: он гасится через 3 мин простоя
# и на `start` только поднимается (живой замер: загрузка 4,5–5,2 с, само определение 1,7–2,5 с).
# Всё ожидание вместе — не дольше этого.
COLD_WAIT_S = 15.0
# Ниже этой доли среди разрешённых языков — не уверен, остаётся язык по умолчанию.
MIN_SHARE = 0.6
# Вся диктовка короче `MIN_SPEECH_S`: ждать больше нечего, и уйти с языка по умолчанию можно, только
# если Whisper почти уверен (на русских фразах до 1,5 с он ошибался с долей до 0,97).
SHORT_MIN_SHARE = 0.98


def allowed_languages(raw: Iterable[object] | None) -> list[str]:
    """Коды из списка приложения: «ru-RU» → «ru», только поддерживаемые, без повторов."""
    picked: list[str] = []
    for item in raw or []:
        code = languages.normalize(item)
        if code and code not in picked:
            picked.append(code)
    return picked


def pick_language(probs: Mapping[str, float] | None, allowed: list[str], default: str,
                  min_share: float = MIN_SHARE) -> tuple[str, float]:
    """Лучший язык среди разрешённых и его доля; при неуверенности (доля ниже `min_share`) — `default`."""
    if not allowed:
        return default, 0.0
    scores = {code: max(0.0, float((probs or {}).get(code, 0.0))) for code in allowed}
    total = sum(scores.values())
    if total <= 0:
        return (default if default in allowed else allowed[0]), 0.0
    best = max(allowed, key=lambda code: scores[code])
    share = scores[best] / total
    if share < min_share and default in allowed:
        return default, round(share, 3)
    return best, round(share, 3)
