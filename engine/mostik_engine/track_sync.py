"""Выравнивание дорожек встречи по меткам синхронизации (REC-2).

Приложение раз в 10 с на каждую дорожку пишет в `sync.jsonl` папки встречи строку
`{track, sample, host_time, rate, session, file}`: какой сэмпл дорожки (на её общей шкале —
смещение сегмента плюс сэмплы внутри него, как их склеивает `meeting.join_segments`) пришёлся
на какой момент монотонных часов Мака. Часы микрофона и устройства вывода расходятся на
0,07–0,36 с в час, и счёт сэмплов этого не видит.

Здесь — чистая математика: пары «секунда микрофона ↔ секунда системной дорожки в один и тот же
момент часов Мака» и линейная регрессия `system = slope * mic + offset` с отсевом выбросов.
Шкала системной дорожки остаётся опорной: по ней размечены голоса (диаризация, лента говорящих),
а реплики микрофона переносятся на неё до слияния дорожек. Прямая своя у каждой записи (старт и
каждое продолжение): при продолжении обе дорожки начинают с одного смещения, и отношение сбрасывается.
Нет файла или пар мало — всё как раньше.
"""

from __future__ import annotations

import json
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Iterable

FILE_NAME = "sync.jsonl"

# Соседние метки одной дорожки дальше этого по часам Мака — между ними пауза записи или перезапуск:
# по такой паре положение дорожки не интерполируем.
MAX_BRACKET_SECONDS = 25.0
# Между соседними метками дорожка должна идти с часами Мака почти один в один: 1 % — с огромным
# запасом на реальный уход (0,01 %), но пауза, разрыв или отброшенный буфер внутри пары дают больше.
MAX_RATE_ERROR = 0.01
# Сколько пар нужно и на каком отрезке записи, чтобы регрессии верить.
MIN_PAIRS = 3
MIN_SPAN_SECONDS = 30.0
# Правдоподобные пределы: уход больше 0,2 % (7 с в час) или сдвиг больше 10 с — сбой данных,
# а не часы; такую поправку не применяем.
MAX_DRIFT = 0.002
MAX_OFFSET_SECONDS = 10.0
# Выброс — пара дальше этого от прямой (отброшенные буферы, перезапуск дорожки посреди окна).
OUTLIER_SECONDS = 0.25
# Поправка меньше этого на всей встрече ничего не меняет в репликах — не трогаем.
NEGLIGIBLE_SECONDS = 0.02


@dataclass(frozen=True)
class Mark:
    track: str
    position: float  # секунды на шкале дорожки
    host_time: float
    session: str


@dataclass(frozen=True)
class Alignment:
    """`system = slope * mic + offset` — перенос секунды микрофона на шкалу системной дорожки."""

    slope: float
    offset: float
    pairs: int
    span: float

    def map(self, seconds: float) -> float:
        return self.slope * seconds + self.offset

    def max_shift(self, duration: float, start: float = 0.0) -> float:
        """Наибольшая поправка на отрезке [start, duration] — по краям, прямая."""
        return max(abs(self.map(start) - start), abs(self.map(duration) - duration))

    def to_dict(self) -> dict[str, Any]:
        return {
            "drift_ppm": round((self.slope - 1.0) * 1_000_000, 1),
            "offset_seconds": round(self.offset, 4),
            "pairs": self.pairs,
            "span_seconds": round(self.span, 1),
        }


def parse(lines: Iterable[str]) -> list[Mark]:
    """Строки `sync.jsonl` → метки; битые строки (обрыв на падении) пропускаются."""
    marks: list[Mark] = []
    for line in lines:
        line = line.strip()
        if not line:
            continue
        try:
            item = json.loads(line)
            track = item["track"]
            rate = float(item.get("rate") or 16_000)
            sample = float(item["sample"])
            host = float(item["host_time"])
        except (ValueError, KeyError, TypeError):
            continue
        if track not in ("mic", "system") or rate <= 0 or host <= 0 or sample < 0:
            continue
        marks.append(Mark(track, sample / rate, host, str(item.get("session") or "")))
    return marks


def read(folder: Path) -> list[Mark]:
    path = Path(folder) / FILE_NAME
    try:
        with path.open(encoding="utf-8", errors="replace") as handle:
            return parse(handle)
    except OSError:
        return []


def _position_at(marks: list[Mark], host: float) -> float | None:
    """Положение дорожки в момент `host` по двум соседним меткам вокруг него; None — не по чему."""
    for left, right in zip(marks, marks[1:]):
        if left.host_time <= host <= right.host_time:
            span = right.host_time - left.host_time
            if span <= 0 or span > MAX_BRACKET_SECONDS:
                return None
            rate = (right.position - left.position) / span
            if abs(rate - 1.0) > MAX_RATE_ERROR:
                return None
            return left.position + (host - left.host_time) * rate
    return None


def _session_pairs(marks: list[Mark], session: str) -> list[tuple[float, float]]:
    """Пары (секунда микрофона, секунда системной дорожки) в один момент часов Мака внутри одной записи."""
    mic = sorted((m for m in marks if m.session == session and m.track == "mic"), key=lambda m: m.host_time)
    system = sorted((m for m in marks if m.session == session and m.track == "system"), key=lambda m: m.host_time)
    result: list[tuple[float, float]] = []
    for mark in mic:
        position = _position_at(system, mark.host_time)
        if position is not None:
            result.append((mark.position, position))
    return result


def pairs(marks: list[Mark]) -> list[tuple[float, float]]:
    """Пары всех записей подряд (для сводок и проверок); прямая строится по каждой записи отдельно."""
    result: list[tuple[float, float]] = []
    for session in sorted({mark.session for mark in marks}):
        result.extend(_session_pairs(marks, session))
    return result


def _fit(points: list[tuple[float, float]]) -> tuple[float, float] | None:
    n = len(points)
    if n < 2:
        return None
    mean_x = sum(x for x, _ in points) / n
    mean_y = sum(y for _, y in points) / n
    var = sum((x - mean_x) ** 2 for x, _ in points)
    if var <= 0:
        return None
    slope = sum((x - mean_x) * (y - mean_y) for x, y in points) / var
    return slope, mean_y - slope * mean_x


def fit(points: list[tuple[float, float]]) -> Alignment | None:
    """Прямая по парам с одним проходом отсева выбросов; None — пар мало или поправка неправдоподобна."""
    if len(points) < MIN_PAIRS:
        return None
    line = _fit(points)
    if line is None:
        return None
    slope, offset = line
    kept = [(x, y) for x, y in points if abs(slope * x + offset - y) <= OUTLIER_SECONDS]
    if len(kept) != len(points):
        refit = _fit(kept) if len(kept) >= MIN_PAIRS else None
        if refit is None:
            return None
        slope, offset = refit
        points = kept
    span = max(x for x, _ in points) - min(x for x, _ in points)
    if span < MIN_SPAN_SECONDS or abs(slope - 1.0) > MAX_DRIFT or abs(offset) > MAX_OFFSET_SECONDS:
        return None
    return Alignment(slope=slope, offset=offset, pairs=len(points), span=span)


@dataclass(frozen=True)
class Piece:
    """Одна запись встречи (старт или продолжение) на шкале микрофона: с `start` и до начала следующей.

    При продолжении обе дорожки начинают с одного смещения, и отношение «микрофон → система»
    сбрасывается: на всей встрече это пила, а не прямая. Поэтому прямая своя у каждой записи;
    `align` None — у записи мало пар, её реплики не трогаем.
    """

    start: float
    align: Alignment | None

    def to_dict(self) -> dict[str, Any]:
        item: dict[str, Any] = {"mic_from": round(self.start, 3)}
        if self.align is None:
            item["applied"] = False
        else:
            item.update(self.align.to_dict())
        return item


def pieces(marks: list[Mark]) -> list[Piece]:
    """Записи встречи по возрастанию начала на шкале микрофона. Начало — первая метка микрофона
    записи: она ставится на первом же буфере, то есть ровно на смещении сегмента."""
    result: list[Piece] = []
    for session in {mark.session for mark in marks}:
        mic = [m.position for m in marks if m.session == session and m.track == "mic"]
        if not mic:
            continue
        result.append(Piece(start=min(mic), align=fit(_session_pairs(marks, session))))
    return sorted(result, key=lambda piece: piece.start)


def _piece_for(items: list[Piece], seconds: float) -> Piece | None:
    """Запись, в которую попадает секунда микрофона; раньше первой — первая."""
    chosen = items[0] if items else None
    for piece in items:
        if piece.start <= seconds:
            chosen = piece
    return chosen


def alignment(folder: Path) -> Alignment | None:
    """Выравнивание записи с наибольшим числом пар по `sync.jsonl` папки; None — верить нечему.
    У встречи из одной записи это и есть её выравнивание."""
    found = [piece.align for piece in pieces(read(folder)) if piece.align is not None]
    return max(found, key=lambda align: align.pairs, default=None)


def shift_segments(segments: list[dict[str, Any]], align: Alignment | list[Piece]) -> list[dict[str, Any]]:
    """Сегменты микрофона на шкале системной дорожки (начало, конец и слова, если есть). Сегмент и его
    слова переносятся прямой той записи, в которую попадает начало сегмента."""
    items = [Piece(0.0, align)] if isinstance(align, Alignment) else align
    shifted: list[dict[str, Any]] = []
    for segment in segments:
        piece = _piece_for(items, float(segment["start"]))
        line = piece.align if piece else None
        if line is None:
            shifted.append(segment)
            continue
        item = dict(segment)
        start = max(0.0, line.map(float(segment["start"])))
        end = max(start, line.map(float(segment["end"])))
        item["start"], item["end"] = round(start, 3), round(end, 3)
        words = segment.get("words")
        if isinstance(words, list):
            item["words"] = [
                {**word, "start": round(max(0.0, line.map(float(word["start"]))), 3),
                 "end": round(max(0.0, line.map(float(word["end"]))), 3)}
                if isinstance(word, dict) and "start" in word and "end" in word else word
                for word in words
            ]
        shifted.append(item)
    return shifted


def apply(folder: Path, mic_segments: list[dict[str, Any]], duration: float) -> tuple[list[dict[str, Any]], dict[str, Any] | None]:
    """Перенести реплики микрофона на шкалу системной дорожки, если `sync.jsonl` это позволяет.

    Возвращает сегменты и сводку для `transcript.json` (`track_sync`); файла нет — сводки нет.
    В сводке `sessions` — прямая каждой записи с её началом на шкале микрофона (`mic_from`): по ним
    приложение возвращает время реплики «Я» на шкалу `mic.wav`, чтобы проиграть её с нужного места.
    Верхние `drift_ppm`, `offset_seconds`, `pairs`, `span_seconds` — записи с наибольшим числом пар.
    """
    path = Path(folder) / FILE_NAME
    if not path.is_file():
        return mic_segments, None
    items = pieces(read(folder))
    fitted = [piece.align for piece in items if piece.align is not None]
    if not fitted:
        return mic_segments, {"applied": False, "reason": "not_enough_marks"}
    main = max(fitted, key=lambda align: align.pairs)
    summary: dict[str, Any] = {"applied": False, **main.to_dict()}
    ends = [piece.start for piece in items[1:]] + [max(duration, items[-1].start)]
    shift = max((piece.align.max_shift(end, piece.start) if piece.align else 0.0
                 for piece, end in zip(items, ends)), default=0.0)
    if shift < NEGLIGIBLE_SECONDS:
        summary["reason"] = "negligible"
        return mic_segments, summary
    summary["applied"] = True
    summary["sessions"] = [piece.to_dict() for piece in items]
    return shift_segments(mic_segments, items), summary
