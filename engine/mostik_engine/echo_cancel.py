"""Офлайн-подавление эха собеседников в дорожке микрофона (REC-4).

Без наушников голос собеседников из колонок попадает в микрофон и распознаётся как «Я».
`system.wav` — точная копия того, что играло, поэтому эхо можно вычесть по сигналу до
распознавания, а не только по тексту после (`meeting.split_echo`).

Шаги:
1. Опора на шкале микрофона. Секунда микрофона переносится на шкалу системной дорожки прямой
   своей записи из `sync.jsonl` (REC-2, `track_sync`), системный звук берётся в этих точках
   интерполяцией. У записи без прямой (мало меток) шкалы считаются совпадающими, как в
   `track_sync.shift_segments`, и задержка для неё ищется отдельно.
2. Задержка «колонки → микрофон». GCC-PHAT по окнам 4 с, где системная дорожка звучит;
   окно с уверенным пиком даёт свою задержку. Уверенных окон мало — эха нет (наушники), дорожка
   не трогается. Задержка кусочная (`DelaySchedule`): если посреди встречи вывод сменился
   (динамики → колонка Bluetooth), у каждого участка своя; запись без прямой и без своих
   уверенных окон не вычитается вовсе.
3. Адаптивный фильтр: блочный NLMS в частотной области с разбиением на части (PBFDAF, как MDF у
   speex) с двумя фильтрами: рабочий берёт коэффициенты фонового, только когда тот стабильно лучше.
   Фоновый учится лишь там, где микрофон не громче ожидаемого эха (`gate`): пока говорю я,
   фильтр не учится и моя речь не выедается. Запись проходится дважды — вперёд и назад, — и в
   каждом кадре берётся меньший остаток: фильтр сходится не сразу и заново после смены пути эха,
   а офлайн у нас есть и «будущее». Нелинейного подавления остатка нет: оно режет и мой голос.
4. Маска «микрофон объясняется системной дорожкой»: отрезки, где рабочий фильтр убрал большую часть
   энергии микрофона. Её получает `split_echo` как сигнальный признак эха.
5. Проверка: эхо ослаблено меньше чем на MIN_ERLE_DB — шаг не применён (`low_erle`), микрофон
   распознаётся сырым, а не «очищенным» без пользы.

Только numpy: новая зависимость встроенного Python — решение о продукте. Всё потоково, кусками по
`CHUNK_BLOCKS` блоков: остатки проходов лежат в memmap на диске, выбор между ними и запись
очищенного звука идут теми же кусками, поэтому память не растёт с длиной встречи.
"""

from __future__ import annotations

import math
import wave
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any

import numpy as np

from . import meeting_cancel, track_sync

RATE = 16_000
VERSION = 2

# --- поиск задержки (GCC-PHAT) ---
DELAY_WINDOW_S = 4.0
DELAY_HOP_S = 6.0
# Эхо приходит в микрофон позже, чем звук ушёл в колонки: 0…MAX_DELAY_S. Небольшой запас в минус —
# на неточность прямой из sync.jsonl. Без прямой запас шире: старт микрофона мог отстать (на стенде
# и в приложении — до 80 мс). Дальше в минус не ищем: там мой голос, вернувшийся от собеседника
# без наушников (сеть туда и обратно — 150 мс и больше), и пик GCC-PHAT цеплялся бы за него.
MAX_DELAY_S = 0.6
MIN_DELAY_S = -0.05
MIN_DELAY_NO_SYNC_S = -0.1
# Системная дорожка в окне звучит (RMS выше этого) — иначе в окне нечего искать.
ACTIVE_DBFS = -45.0
# Пик GCC-PHAT во столько раз выше среднего уровня корреляции — окно уверенное.
PEAK_STRENGTH = 7.0
# Эхо есть, если уверенных окон хотя бы столько и это заметная доля звучащих.
MIN_CONFIDENT_WINDOWS = 3
MIN_CONFIDENT_SHARE = 0.25
# Уверенные задержки ближе этого друг к другу — одна группа (один путь эха). Группа из одного окна
# при других группах в той же записи — выброс (пик на собственной речи, повтор фразы).
DELAY_SPREAD_S = 0.02
# Уход часов без прямой (`_drift_line`): прямая по окнам участка, если он длиннее минуты и на прямой
# (±1 мс: пик прыгает между прямым звуком и отражениями) лежат хотя бы пять окон. Уход меньше
# DRIFT_MIN_RATE (5 миллионных, 0,018 с в час) — шум оценки: на синтетике без ухода прямая выходит
# в 0,5–1,3 миллионных и стоит 2–3 дБ ERLE. Встроенные микрофон и динамики обычно на одних часах,
# а у Bluetooth и USB уход — десятки миллионных. Пар окон для перебора — не больше DRIFT_MAX_PAIRS.
DRIFT_MIN_SPAN_S = 60.0
DRIFT_MIN_WINDOWS = 5
DRIFT_INLIER_S = 0.001
DRIFT_MIN_RATE = 5e-6
DRIFT_MAX_PAIRS = 4000

# --- адаптивный фильтр ---
BLOCK = 256  # 16 мс
PARTITIONS = 20  # фильтр 20 × 16 мс = 320 мс — хвост комнаты
# Опора подаётся с опережением: пик отклика оказывается внутри фильтра, даже если задержка
# оценена чуть позже настоящей.
LEAD_S = 0.012
STEP = 0.5
# Регуляризация шага: пока опора тихая (собеседники молчат, говорю я), шаг не растёт — иначе
# фильтр подгоняет мою речь под шум линии и разносится. Пол — доля средней мощности опоры и
# абсолютный уровень REG_DBFS.
REG_SHARE = 0.05
REG_DBFS = -55.0
CHUNK_BLOCKS = 1024  # ≈ 16 с на кусок
# Рабочий фильтр берёт коэффициенты фонового, когда остаток фонового за последние блоки меньше
# на эту долю; фоновый откатывается к рабочему, если остаток в столько раз больше.
COPY_MARGIN = 0.85
RESET_FACTOR = 4.0
COMPARE_DECAY = 0.85

# --- когда учиться (двойной разговор) ---
# Огибающая опоры спадает с хвостом комнаты: ~0,95 на блок 16 мс ≈ −60 дБ за 0,3 с.
ENVELOPE_DECAY = 0.95
NOISE_PERCENTILE = 2
# Усиление «колонки → микрофон» — по квантилю ниже медианы: там, где в микрофоне только эхо.
# Двадцатый квантиль занижал усиление на ~10 дБ, и фильтр учился лишь на трети чистого эха —
# сходился за минуты; сороковой на стенде даёт 13–24 дБ без потерь моей речи (docs/bench-meetings.md).
GAIN_PERCENTILE = 40
# Эхо должно быть заметно над шумом, иначе фильтр учится на шуме.
ECHO_OVER_NOISE = 2.0
# Микрофон громче ожидаемого «эхо + шум» больше чем вчетверо (6 дБ) — говорю я: не учимся.
NEAR_END_RATIO = 4.0
MIN_ADAPT_BLOCKS = 125  # 2 с обучения
# Выбор между прямым и обратным проходом — по кадрам 4 блока (64 мс), шов сглаживается на 16 мс.
PICK_BLOCKS = 4
FADE = BLOCK

# --- маска «объясняется системной дорожкой» ---
FRAME_BLOCKS = 16  # 256 мс
# Фильтр убрал не меньше 75 % энергии микрофона (≥ 6 дБ) — кадр объясняется эхом.
EXPLAINED_RESIDUAL = 0.25
# Кадр звучит: энергия выше шумового пола дорожки во столько раз. Пол — нижний квантиль кадров:
# при громком эхе почти без пауз десятый квантиль уже лежит на эхе.
FRAME_ACTIVE_OVER_FLOOR = 4.0
FRAME_FLOOR_PERCENTILE = 2
MIN_EXPLAINED_S = 0.5

# --- шумовой пол ---
# Точные нули (разрыв дорожки, пауза, цифровая тишина голосовой обработки) — не шум комнаты: пол
# считается без них и не ниже FLOOR_MIN_DBFS. Если собеседник говорит без остановки, нижний квантиль
# ложится на эхо; тогда (блоков, где опора молчит, почти нет) пол не выше FLOOR_FALLBACK_DBFS —
# обычный шум комнаты ниже.
DIGITAL_ZERO = 1e-10
FLOOR_MIN_DBFS = -80.0
FLOOR_FALLBACK_DBFS = -60.0

# --- итог ---
# Шаг ослабил эхо меньше чем на столько — фильтр не нашёл эха (не та задержка, не тот путь):
# очищенный звук не берём, распознаётся сырой микрофон.
MIN_ERLE_DB = 3.0


@dataclass
class Result:
    """Итог для `transcript.json → echo_cancel` и для `split_echo`."""

    applied: bool
    reason: str | None = None
    delay_ms: float | None = None
    windows: int = 0
    confident: int = 0
    erle_db: float | None = None
    # Сколько участков с разной задержкой (смена вывода посреди встречи, продолжение записи).
    delay_segments: int = 0
    # Отрезки (секунды микрофона), где звук микрофона объясняется системной дорожкой.
    explained: list[tuple[float, float]] = field(default_factory=list)
    seconds: float | None = None

    def to_dict(self) -> dict[str, Any]:
        item: dict[str, Any] = {"version": VERSION, "applied": self.applied}
        if self.reason:
            item["reason"] = self.reason
        if self.delay_ms is not None:
            item["delay_ms"] = round(self.delay_ms, 1)
        if self.delay_segments > 1:
            item["delay_segments"] = self.delay_segments
        item["windows"] = self.windows
        item["confident_windows"] = self.confident
        if self.erle_db is not None:
            item["erle_db"] = round(self.erle_db, 1)
        if self.applied:
            item["explained_seconds"] = round(sum(b - a for a, b in self.explained), 1)
        if self.seconds is not None:
            item["seconds"] = round(self.seconds, 1)
        return item


# --------------------------------------------------------------------------
# Звук
# --------------------------------------------------------------------------


class Track:
    """PCM16 моно 16 кГц с произвольным доступом; вне файла — нули."""

    def __init__(self, path: Path):
        self._wave = wave.open(str(path), "rb")
        if (self._wave.getframerate(), self._wave.getnchannels(), self._wave.getsampwidth()) != (RATE, 1, 2):
            self._wave.close()
            raise ValueError("unsupported wav format")
        self.frames = self._wave.getnframes()

    def read(self, start: int, count: int) -> np.ndarray:
        out = np.zeros(max(0, count), dtype=np.float32)
        lo, hi = max(0, start), min(self.frames, start + count)
        if hi > lo:
            self._wave.setpos(lo)
            data = np.frombuffer(self._wave.readframes(hi - lo), dtype="<i2")
            out[lo - start: lo - start + len(data)] = data.astype(np.float32) / 32768.0
        return out

    def close(self) -> None:
        self._wave.close()


@dataclass(frozen=True)
class DelaySchedule:
    """Кусочная задержка эха на шкале микрофона: на `[starts[i], starts[i+1])` — `delays[i]` секунд.

    NaN — на этом участке опоры нет (запись без прямой и без своих уверенных окон): там ничего не
    вычитается. Последний участок длится до конца записи.
    """

    starts: tuple[float, ...]
    delays: tuple[float, ...]  # задержка в начале участка
    # Уход задержки, с/с, на участке (часы микрофона и системы без прямой из sync.jsonl расходятся);
    # пусто — везде 0.
    rates: tuple[float, ...] = ()

    @classmethod
    def constant(cls, delay_s: float) -> "DelaySchedule":
        return cls((0.0,), (float(delay_s),))

    def at(self, t: np.ndarray) -> np.ndarray:
        index = np.clip(np.searchsorted(np.asarray(self.starts), t, side="right") - 1, 0, len(self.delays) - 1)
        out = np.asarray(self.delays, dtype=np.float64)[index]
        if self.rates:
            out = out + np.asarray(self.rates, dtype=np.float64)[index] * (t - np.asarray(self.starts)[index])
        return out

    def shifted(self, seconds: float) -> "DelaySchedule":
        return DelaySchedule(self.starts, tuple(d + seconds for d in self.delays), self.rates)

    @property
    def segments(self) -> int:
        return sum(1 for d in self.delays if not math.isnan(d))


class Reference:
    """Системный звук на шкале микрофона: `ref(t) = system(map(t) - delay(t))`.

    `pieces` — записи из `sync.jsonl` (каждая со своим началом на шкале микрофона и своей прямой);
    у записи без прямой шкалы совпадают, как в `track_sync.shift_segments`. Пусто — шкалы совпадают
    везде, как без синхронизации.
    """

    def __init__(self, system: Track, pieces: list[track_sync.Piece]):
        self.system = system
        self.pieces = list(pieces or [])
        self._starts = np.array([p.start for p in self.pieces], dtype=np.float64)
        self._slope = np.array([p.align.slope if p.align else 1.0 for p in self.pieces], dtype=np.float64)
        self._offset = np.array([p.align.offset if p.align else 0.0 for p in self.pieces], dtype=np.float64)

    def piece_index(self, t: np.ndarray) -> np.ndarray:
        return np.clip(np.searchsorted(self._starts, t, side="right") - 1, 0, max(0, len(self.pieces) - 1))

    def positions(self, start: int, count: int, delay: float | DelaySchedule) -> np.ndarray:
        """Положения (в сэмплах системной дорожки) для сэмплов микрофона [start, start + count)."""
        t = (start + np.arange(count, dtype=np.float64)) / RATE
        shift = delay.at(t) if isinstance(delay, DelaySchedule) else delay
        if self.pieces:
            index = self.piece_index(t)
            t = self._slope[index] * t + self._offset[index]
        return (t - shift) * RATE

    def read(self, start: int, count: int, delay: float | DelaySchedule) -> np.ndarray:
        if count <= 0:
            return np.zeros(0, dtype=np.float32)
        pos = self.positions(start, count, delay)
        valid = ~np.isnan(pos)
        out = np.zeros(count, dtype=np.float32)
        if not valid.any():
            return out
        lo = int(math.floor(pos[valid].min())) - 1
        hi = int(math.ceil(pos[valid].max())) + 2
        raw = self.system.read(lo, hi - lo)
        out[valid] = np.interp(pos[valid] - lo, np.arange(hi - lo, dtype=np.float64), raw)
        return out


def _dbfs(x: np.ndarray) -> float:
    return 10 * math.log10(float(np.mean(x.astype(np.float64) ** 2)) + 1e-20)


# --------------------------------------------------------------------------
# Задержка
# --------------------------------------------------------------------------


def _correlation(mic: np.ndarray, ref: np.ndarray) -> tuple[np.ndarray, int]:
    n = 1 << int(math.ceil(math.log2(len(mic) + len(ref))))
    spec = np.fft.rfft(mic, n) * np.conj(np.fft.rfft(ref, n))
    spec /= np.abs(spec) + 1e-12
    return np.fft.irfft(spec, n), n


def _peak(corr: np.ndarray, n: int, min_lag: int, max_lag: int, floor_lags: np.ndarray) -> tuple[int, float]:
    lags = np.arange(min_lag, max_lag + 1)
    values = np.abs(corr[lags % n])
    best = int(np.argmax(values))
    floor = float(np.mean(np.abs(corr[floor_lags % n]))) + 1e-12
    return int(lags[best]), float(values[best] / floor)


def gcc_phat(mic: np.ndarray, ref: np.ndarray, min_lag: int, max_lag: int) -> tuple[int, float]:
    """Задержка `mic` относительно `ref` в сэмплах (mic[t] ≈ ref[t - lag]) и сила пика.

    Сила — пик, делённый на средний модуль корреляции в допустимом диапазоне задержек. Если
    сильнейший пик отрицательный (дальше запаса `MIN_DELAY_S`), а в неотрицательной области есть
    свой уверенный пик, берётся он: настоящее эхо приходит позже звука в колонках.
    """
    corr, n = _correlation(mic, ref)
    lags = np.arange(min_lag, max_lag + 1)
    lag, strength = _peak(corr, n, min_lag, max_lag, lags)
    near = int(MIN_DELAY_S * RATE)
    if lag < near <= max_lag and min_lag < near:
        late, late_strength = _peak(corr, n, near, max_lag, lags)
        if late_strength >= PEAK_STRENGTH:
            return late, late_strength
    return lag, strength


@dataclass(frozen=True)
class DelayEstimate:
    delay_s: float | None  # самая частая задержка (для отчёта); None — эха нет
    windows: int
    confident: int
    schedule: DelaySchedule | None = None


def _groups(points: list[tuple[float, float]]) -> list[list[tuple[float, float]]]:
    """Уверенные окна одной записи (время, задержка) → участки подряд идущих окон с одной задержкой.

    Задержки делятся на группы: соседние по величине ближе `DELAY_SPREAD_S` — одна группа. Группа
    из одного окна при других группах — выброс. Затем окна идут по времени, и подряд идущие окна
    одной группы — один участок; одиночное окно чужой группы внутри участка его не рвёт.
    """
    if not points:
        return []
    order = sorted(range(len(points)), key=lambda i: points[i][1])
    label = [0] * len(points)
    current = 0
    for prev, index in zip(order, order[1:]):
        if points[index][1] - points[prev][1] > DELAY_SPREAD_S:
            current += 1
        label[index] = current
    sizes: dict[int, int] = {}
    for value in label:
        sizes[value] = sizes.get(value, 0) + 1
    if len(sizes) > 1:
        keep = [i for i in range(len(points)) if sizes[label[i]] > 1]
        if keep:
            points = [points[i] for i in keep]
            label = [label[i] for i in keep]
    by_time = sorted(range(len(points)), key=lambda i: points[i][0])
    runs: list[list[int]] = []
    for index in by_time:
        if runs and label[runs[-1][-1]] == label[index]:
            runs[-1].append(index)
        else:
            runs.append([index])
    # Одиночный участок между двумя участками одной группы — выброс; соседи склеиваются.
    merged: list[list[int]] = []
    for position, run in enumerate(runs):
        if (len(run) == 1 and 0 < position < len(runs) - 1
                and label[runs[position - 1][0]] == label[runs[position + 1][0]] != label[run[0]]):
            continue
        if merged and label[merged[-1][0]] == label[run[0]]:
            merged[-1].extend(run)
        else:
            merged.append(list(run))
    return [[points[i] for i in run] for run in merged]


def _drift_line(points: list[tuple[float, float]], at: float) -> tuple[float, float]:
    """Задержка в момент `at` и её уход (с/с) по окнам участка — для записи без прямой.

    Часы микрофона и системной дорожки расходятся на 0,1–0,4 с в час: без прямой из sync.jsonl
    это десятки миллионных, то есть путь эха сдвигается на сэмпл за несколько секунд, и фильтр
    не успевает за ним. Уход виден по самим окнам GCC-PHAT: задержка растёт или падает по прямой.
    Пик окна прыгает между прямым звуком и отражениями (на миллисекунды), поэтому прямая
    подбирается перебором (RANSAC): та, вдоль которой лежит больше всего окон с точностью
    DRIFT_INLIER_S; при равенстве — с меньшим уходом. Коротко или мало окон — без ухода, медиана.
    """
    times = np.array([t for t, _ in points], dtype=np.float64)
    delays = np.array([d for _, d in points], dtype=np.float64)
    fallback = float(np.median(delays)), 0.0
    if len(points) < DRIFT_MIN_WINDOWS or times.max() - times.min() < DRIFT_MIN_SPAN_S:
        return fallback
    i, j = np.triu_indices(len(points), k=1)
    if len(i) > DRIFT_MAX_PAIRS:
        pick = np.random.default_rng(0).choice(len(i), DRIFT_MAX_PAIRS, replace=False)
        i, j = i[pick], j[pick]
    dt = times[j] - times[i]
    ok = dt > DELAY_HOP_S
    slopes = (delays[j][ok] - delays[i][ok]) / dt[ok]
    starts = delays[i][ok] - slopes * times[i][ok]
    keep = np.abs(slopes) <= track_sync.MAX_DRIFT
    # И горизонтальные прямые через каждое окно — «ухода нет» всегда среди кандидатов.
    slopes = np.concatenate([slopes[keep], np.zeros(len(points))])
    starts = np.concatenate([starts[keep], delays])
    hits = np.abs(starts[:, None] + slopes[:, None] * times[None, :] - delays[None, :]) <= DRIFT_INLIER_S
    counts = hits.sum(axis=1)
    best = int(np.lexsort((np.abs(slopes), -counts))[0])
    inliers = hits[best]
    if counts[best] < DRIFT_MIN_WINDOWS or np.ptp(times[inliers]) < DRIFT_MIN_SPAN_S:
        return fallback
    slope, intercept = np.polyfit(times[inliers], delays[inliers], 1)
    if not DRIFT_MIN_RATE <= abs(slope) <= track_sync.MAX_DRIFT:
        return fallback
    return float(intercept + slope * at), float(slope)


def _schedule(found: list[tuple[float, float, int]], ref: Reference, duration: float) -> DelaySchedule | None:
    """Кусочная задержка по уверенным окнам (время центра, задержка, запись)."""
    bounds = [p.start for p in ref.pieces] or [0.0]
    bounds = [0.0] + bounds[1:] + [max(duration, bounds[-1])]
    aligned = [p.align is not None for p in ref.pieces] or [False]
    plan: list[tuple[float, float, float]] = []  # (начало участка, задержка или NaN, уход)
    pending: list[int] = []  # записи с прямой, но без своих окон: задержка — самая частая
    all_groups: list[list[tuple[float, float]]] = []

    def segment(start: float, group: list[tuple[float, float]], piece: int) -> tuple[float, float, float]:
        if aligned[piece]:  # уход уже снят прямой из sync.jsonl
            return start, float(np.median([d for _, d in group])), 0.0
        delay, rate = _drift_line(group, start)
        return start, delay, rate

    for piece in range(len(bounds) - 1):
        groups = _groups([(t, d) for t, d, p in found if p == piece])
        all_groups.extend(groups)
        if not groups:
            if aligned[piece]:
                pending.append(len(plan))
            plan.append((bounds[piece], math.nan, 0.0))
            continue
        plan.append(segment(bounds[piece], groups[0], piece))
        for before, after in zip(groups, groups[1:]):
            plan.append(segment((before[-1][0] + after[0][0]) / 2, after, piece))
    if not all_groups:
        return None
    main = float(np.median([d for _, d in max(all_groups, key=len)]))
    for index in pending:
        plan[index] = (plan[index][0], main, 0.0)
    # Соседние участки с той же задержкой — один.
    starts: list[float] = []
    delays: list[float] = []
    rates: list[float] = []
    for start, delay, rate in plan:
        if delays and rate == 0.0 == rates[-1] and (
                (math.isnan(delay) and math.isnan(delays[-1])) or abs(delay - delays[-1]) < 1e-9):
            continue
        starts.append(start)
        delays.append(delay)
        rates.append(rate)
    return DelaySchedule(tuple(starts), tuple(delays), tuple(rates) if any(rates) else ())


def estimate_delay(mic: Track, ref: Reference, *, synced: bool | None = None) -> DelayEstimate:
    """Задержка эха по окнам, где системная дорожка звучит; None — уверенных окон мало (эха нет).

    Окно относится к записи, в которую попал его центр; запас в минус — по тому, есть ли у записи
    прямая (`synced` задаёт его для всей дорожки — для проверок).
    """
    win, hop = int(DELAY_WINDOW_S * RATE), int(DELAY_HOP_S * RATE)
    max_lag = int(MAX_DELAY_S * RATE)
    found: list[tuple[float, float, int]] = []
    windows = 0
    for start in range(0, max(0, mic.frames - win) + 1, hop):
        _check_cancelled()
        r = ref.read(start, win, 0.0)
        if _dbfs(r) < ACTIVE_DBFS:
            continue
        m = mic.read(start, win)
        windows += 1
        center = (start + win / 2) / RATE
        piece = int(ref.piece_index(np.array([center]))[0]) if ref.pieces else 0
        has_line = synced if synced is not None else bool(ref.pieces and ref.pieces[piece].align is not None)
        min_lag = int((MIN_DELAY_S if has_line else MIN_DELAY_NO_SYNC_S) * RATE)
        lag, strength = gcc_phat(m, r, min_lag, max_lag)
        if strength >= PEAK_STRENGTH:
            found.append((center, lag / RATE, piece))
    if len(found) < MIN_CONFIDENT_WINDOWS or len(found) < MIN_CONFIDENT_SHARE * windows:
        return DelayEstimate(None, windows, len(found))
    schedule = _schedule(found, ref, mic.frames / RATE)
    if schedule is None or schedule.segments == 0:
        return DelayEstimate(None, windows, len(found))
    # Для отчёта — задержка середины самого длинного участка.
    edges = list(schedule.starts[1:]) + [mic.frames / RATE]
    lengths = [(b - a) if not math.isnan(d) else -1.0 for a, b, d in zip(schedule.starts, edges, schedule.delays)]
    longest = int(np.argmax(lengths))
    main = float(schedule.at(np.array([(schedule.starts[longest] + edges[longest]) / 2]))[0])
    return DelayEstimate(main, windows, len(found), schedule)


# --------------------------------------------------------------------------
# Адаптивный фильтр
# --------------------------------------------------------------------------


class Canceller:
    """PBFDAF (overlap-save, ограничение градиента) с фоновым и рабочим фильтрами."""

    def __init__(self, partitions: int | None = None, block: int = BLOCK, step: float | None = None):
        partitions = partitions or PARTITIONS
        self.n = block
        self.p = partitions
        self.step = STEP if step is None else step
        bins = block + 1
        self.x_hist = np.zeros((partitions, bins), dtype=np.complex128)  # [0] — самый свежий блок
        self.w_bg = np.zeros((partitions, bins), dtype=np.complex128)
        self.w_fg = np.zeros((partitions, bins), dtype=np.complex128)
        self.x_prev = np.zeros(block, dtype=np.float64)
        self.power = np.zeros(bins, dtype=np.float64)
        self.s_fg = 0.0
        self.s_bg = 0.0
        self.mean_power = 0.0
        self.copies = 0

    def process(self, mic_block: np.ndarray, ref_block: np.ndarray, adapt: bool = True) -> tuple[np.ndarray, np.ndarray]:
        """Блок микрофона и опоры → (остаток рабочего фильтра, его оценка эха).

        `adapt` False — фоновый фильтр в этом блоке не учится (говорю я или собеседники молчат).
        """
        n = self.n
        x = np.concatenate([self.x_prev, ref_block])
        self.x_prev = ref_block.astype(np.float64)
        self.x_hist = np.roll(self.x_hist, 1, axis=0)
        self.x_hist[0] = np.fft.rfft(x)
        bin_power = np.abs(self.x_hist[0]) ** 2
        self.power = 0.9 * self.power + 0.1 * bin_power
        self.mean_power = 0.999 * self.mean_power + 0.001 * float(np.mean(bin_power))

        y_fg = np.fft.irfft(np.sum(self.w_fg * self.x_hist, axis=0), 2 * n)[n:]
        y_bg = np.fft.irfft(np.sum(self.w_bg * self.x_hist, axis=0), 2 * n)[n:]
        d = mic_block.astype(np.float64)
        e_fg, e_bg = d - y_fg, d - y_bg

        if adapt:
            self._update(e_bg)

        # Сравнение двух путей по сглаженной энергии остатка.
        ef, eb = float(np.dot(e_fg, e_fg)), float(np.dot(e_bg, e_bg))
        self.s_fg = COMPARE_DECAY * self.s_fg + (1 - COMPARE_DECAY) * ef
        self.s_bg = COMPARE_DECAY * self.s_bg + (1 - COMPARE_DECAY) * eb
        if self.s_bg < COPY_MARGIN * self.s_fg:
            self.w_fg = self.w_bg.copy()
            self.s_fg = self.s_bg
            self.copies += 1
            y_fg, e_fg = y_bg, e_bg
        elif self.s_bg > RESET_FACTOR * self.s_fg and self.s_fg > 0:
            self.w_bg = self.w_fg.copy()
            self.s_bg = self.s_fg
        return e_fg, y_fg

    def _update(self, e_bg: np.ndarray) -> None:
        """Шаг NLMS фонового фильтра; шаг нормирован мощностью опоры по всей длине фильтра."""
        n = self.n
        e_spec = np.fft.rfft(np.concatenate([np.zeros(n), e_bg]))
        norm = self.p * (self.power + max(REG_SHARE * self.mean_power, 10 ** (REG_DBFS / 10) * 2 * n))
        grad = np.conj(self.x_hist) * (e_spec / norm)
        g = np.fft.irfft(grad, 2 * n, axis=1)
        g[:, n:] = 0.0
        self.w_bg += self.step * np.fft.rfft(g, axis=1)



# --------------------------------------------------------------------------
# Маска
# --------------------------------------------------------------------------


def explained_spans(mic_energy: np.ndarray, residual_energy: np.ndarray, frame_s: float,
                    floor: float | None = None) -> list[tuple[float, float]]:
    """Кадры, где фильтр убрал большую часть звучащего микрофона, → склеенные отрезки (секунды).

    `floor` — шумовой пол энергии кадра (из `gate`); без него — нижний квантиль кадров без точных
    нулей, не ниже `FLOOR_MIN_DBFS`.
    """
    if not len(mic_energy):
        return []
    if floor is None:
        floor = _floor(mic_energy / (frame_s * RATE), FRAME_FLOOR_PERCENTILE) * frame_s * RATE
    active = mic_energy > FRAME_ACTIVE_OVER_FLOOR * floor
    explained = active & (residual_energy < EXPLAINED_RESIDUAL * mic_energy)
    spans: list[tuple[float, float]] = []
    start = None
    for index, flag in enumerate(list(explained) + [False]):
        if flag and start is None:
            start = index
        elif not flag and start is not None:
            a, b = start * frame_s, index * frame_s
            if b - a >= MIN_EXPLAINED_S:
                spans.append((round(a, 3), round(b, 3)))
            start = None
    return spans


# --------------------------------------------------------------------------
# Когда учиться
# --------------------------------------------------------------------------


@dataclass(frozen=True)
class Gate:
    """Блоки, на которых фоновый фильтр учится: собеседники звучат, а я молчу.

    Ожидаемая мощность эха — сглаженная мощность опоры, умноженная на усиление «колонки →
    микрофон» `gain`; усиление — квантиль GAIN_PERCENTILE отношения «микрофон / опора» по блокам,
    где опора звучит (там, где говорю я, отношение заметно выше). Блок — «я молчу», если микрофон не громче
    ожидаемого эха с шумом больше чем в NEAR_END_RATIO раз.
    """

    adapt: np.ndarray  # bool на каждый блок
    gain: float
    noise: float


def _block_power(x: np.ndarray) -> np.ndarray:
    blocks = len(x) // BLOCK
    return np.mean(x[: blocks * BLOCK].astype(np.float64).reshape(blocks, BLOCK) ** 2, axis=1)


def _smooth(power: np.ndarray, decay: float) -> np.ndarray:
    """Огибающая с быстрым подъёмом и медленным спадом (хвост комнаты)."""
    out = np.empty_like(power)
    level = 0.0
    for index, value in enumerate(power):
        level = value if value > level else decay * level + (1 - decay) * value
        out[index] = level
    return out


def _floor(power: np.ndarray, percentile: float, cap: float | None = None) -> float:
    """Шумовой пол по средней мощности на сэмпл: квантиль без точных нулей, в пределах [−80 дБFS, cap]."""
    lowest = 10 ** (FLOOR_MIN_DBFS / 10)
    values = power[power > DIGITAL_ZERO]
    level = float(np.percentile(values, percentile)) if len(values) else lowest
    if cap is not None:
        level = min(level, cap)
    return max(level, lowest)


def gate(mic_power: np.ndarray, ref_power: np.ndarray) -> Gate | None:
    """Блоки для обучения по мощностям блоков микрофона и опоры; None — учиться не на чем."""
    ref_env = _smooth(ref_power, ENVELOPE_DECAY)
    active = ref_env > 10 ** (ACTIVE_DBFS / 10)
    # Пол — меньший из двух: по всей записи и по блокам, где опора молчит (если пауз в микрофоне
    # нет, там моя речь). Заниженный пол безопаснее завышенного: завышенный запрещает учиться.
    quiet = ~active & (mic_power > DIGITAL_ZERO)
    noise = _floor(mic_power, NOISE_PERCENTILE)
    if int(quiet.sum()) >= MIN_ADAPT_BLOCKS:
        noise = min(noise, _floor(mic_power[quiet], NOISE_PERCENTILE))
    else:
        noise = max(min(noise, 10 ** (FLOOR_FALLBACK_DBFS / 10)), 10 ** (FLOOR_MIN_DBFS / 10))
    if int(active.sum()) < MIN_ADAPT_BLOCKS:
        return None
    live = active & (mic_power > DIGITAL_ZERO)
    if int(live.sum()) < MIN_ADAPT_BLOCKS:
        return None
    gain = float(np.percentile(mic_power[live] / (ref_env[live] + 1e-12), GAIN_PERCENTILE))
    echo = gain * ref_env
    adapt = live & (echo > ECHO_OVER_NOISE * noise) & (mic_power < NEAR_END_RATIO * (echo + noise))
    if int(adapt.sum()) < MIN_ADAPT_BLOCKS:
        return None
    return Gate(adapt=adapt, gain=gain, noise=noise)


# --------------------------------------------------------------------------
# Весь проход
# --------------------------------------------------------------------------


def _check_cancelled() -> None:
    """Отмена расшифровки (ARCH-4) — между кусками: проход по часу записи идёт минуты."""
    cancel = meeting_cancel.current()
    if cancel is not None:
        cancel.check()


def _chunks(frames: int):
    chunk = CHUNK_BLOCKS * BLOCK
    for start in range(0, frames, chunk):
        _check_cancelled()
        count = min(chunk, frames - start)
        yield start, count, int(math.ceil(count / BLOCK)) * BLOCK


def _cancel_pass(mic: Track, ref: Reference, delay: DelaySchedule, adapt: np.ndarray, out: np.ndarray, *,
                 backward: bool) -> None:
    """Один проход фильтра по всей записи; остаток — в `out` (на шкале микрофона, длина кратна блоку).

    Обратный проход идёт от конца к началу по развёрнутым сигналам. Путь эха во времени наоборот
    — антипричинный, поэтому опора берётся с запаздыванием на длину фильтра: так он снова
    причинный и умещается в тех же частях.
    """
    canceller = Canceller()
    length = canceller.p * canceller.n
    chunks = list(_chunks(mic.frames))
    for start, _, padded in reversed(chunks) if backward else chunks:
        d = mic.read(start, padded)
        x = ref.read(start, padded, delay.shifted((length - 1) / RATE) if backward else delay)
        first = start // BLOCK
        flags = adapt[first:first + padded // BLOCK]
        if backward:
            d, x, flags = d[::-1], x[::-1], flags[::-1]
        e = np.empty(padded, dtype=np.float32)
        for b in range(0, padded, BLOCK):
            index = b // BLOCK
            residual, _ = canceller.process(d[b:b + BLOCK], x[b:b + BLOCK], bool(flags[index]) if index < len(flags) else False)
            e[b:b + BLOCK] = residual
        out[start:start + padded] = e[::-1] if backward else e


def _frame_energy(x: np.ndarray, frame: int) -> np.ndarray:
    frames = len(x) // frame
    return np.sum(x[: frames * frame].astype(np.float64).reshape(frames, frame) ** 2, axis=1)


def _pick(forward: np.ndarray, backward: np.ndarray, total: int) -> np.ndarray:
    """По кадрам PICK_BLOCKS блоков: True — у прямого прохода остаток меньше. Кусками, без копии записи."""
    step = PICK_BLOCKS * BLOCK
    chunk = CHUNK_BLOCKS * BLOCK  # кратно step
    parts = []
    for start in range(0, total, chunk):
        end = min(total, start + chunk)
        parts.append(_frame_energy(forward[start:end], step) <= _frame_energy(backward[start:end], step))
    return np.concatenate(parts) if parts else np.zeros(0, dtype=bool)


def process(mic_path: Path, system_path: Path, folder: Path, out_path: Path) -> Result:
    """Вычесть эхо системной дорожки из микрофона; очищенный звук — в `out_path`, если эхо есть.

    `folder` — папка встречи (для `sync.jsonl`). Без эха, при неподходящем формате или ошибке
    чтения — `applied: False` и файл не пишется. Промежуточные остатки двух проходов лежат рядом
    с `out_path` (на диске, а не в памяти: час встречи — сотни мегабайт) и удаляются в конце.
    """
    import time

    started = time.monotonic()
    try:
        mic = Track(Path(mic_path))
        system = Track(Path(system_path))
    except (OSError, wave.Error, EOFError, ValueError):
        return Result(False, reason="unreadable")
    out_path = Path(out_path)
    scratch = [out_path.with_name(out_path.name + ".fwd"), out_path.with_name(out_path.name + ".bwd")]
    try:
        pieces = track_sync.pieces(track_sync.read(Path(folder)))
        ref = Reference(system, pieces)
        estimate = estimate_delay(mic, ref)
        common = {"windows": estimate.windows, "confident": estimate.confident}
        if estimate.delay_s is None or estimate.schedule is None:
            return Result(False, reason="no_echo", seconds=time.monotonic() - started, **common)
        common["delay_segments"] = estimate.schedule.segments
        delay = estimate.schedule.shifted(-LEAD_S)

        # Проход 0: мощности блоков — когда учиться.
        mic_power: list[np.ndarray] = []
        ref_power: list[np.ndarray] = []
        for start, _, padded in _chunks(mic.frames):
            mic_power.append(_block_power(mic.read(start, padded)))
            ref_power.append(_block_power(ref.read(start, padded, delay)))
        rule = gate(np.concatenate(mic_power), np.concatenate(ref_power))
        if rule is None:
            return Result(False, reason="no_echo_only_speech", delay_ms=estimate.delay_s * 1000,
                          seconds=time.monotonic() - started, **common)

        # Проходы вперёд и назад. Фильтр сходится не сразу и заново — после смены пути эха (сдвинули
        # ноутбук, сменили громкость): прямой проход хорош к концу каждого участка, обратный — к
        # началу. Из двух остатков в каждом кадре берётся меньший; оба фильтра учатся, только пока
        # я молчу, поэтому мою речь ни один из них не вычитает, а меньший остаток — меньше эха.
        total = len(rule.adapt) * BLOCK
        residuals = []
        for path, backward in zip(scratch, (False, True)):
            buffer = np.memmap(path, dtype=np.float32, mode="w+", shape=(total,))
            _cancel_pass(mic, ref, delay, rule.adapt, buffer, backward=backward)
            residuals.append(buffer)
        forward, backward_res = residuals
        frame = FRAME_BLOCKS * BLOCK
        pick = _pick(forward, backward_res, total)

        mic_frames: list[np.ndarray] = []
        res_frames: list[np.ndarray] = []
        total_in = total_out = 0.0
        step = PICK_BLOCKS * BLOCK
        with wave.open(str(out_path), "wb") as handle:
            handle.setnchannels(1)
            handle.setsampwidth(2)
            handle.setframerate(RATE)
            for start, count, padded in _chunks(mic.frames):
                d = mic.read(start, padded)
                lo, hi = start // step, (start + padded) // step
                ext_lo, ext_hi = max(0, lo - 1), min(len(pick), hi + 1)
                weights = np.repeat(pick[ext_lo:ext_hi].astype(np.float32), step)
                weights = np.convolve(weights, np.ones(FADE, dtype=np.float32) / FADE, mode="same")
                offset = (lo - ext_lo) * step
                w = weights[offset:offset + padded]
                if len(w) < padded:  # хвост короче кадра выбора — как последний кадр
                    w = np.concatenate([w, np.full(padded - len(w), w[-1] if len(w) else 1.0, dtype=np.float32)])
                e = w * forward[start:start + padded] + (1.0 - w) * backward_res[start:start + padded]
                mic_frames.append(_frame_energy(d, frame))
                res_frames.append(_frame_energy(e, frame))
                # ERLE — на блоках, где в микрофоне только эхо: там видно, сколько его убрано.
                mask = np.repeat(rule.adapt[start // BLOCK:(start + padded) // BLOCK], BLOCK)
                if mask.any():
                    total_in += float(np.sum(d[mask].astype(np.float64) ** 2))
                    total_out += float(np.sum(e[mask].astype(np.float64) ** 2))
                chunk = np.asarray(e[:count], dtype=np.float32)
                handle.writeframes((np.clip(chunk, -1.0, 32767 / 32768) * 32768).astype("<i2").tobytes())
        erle = 10 * math.log10((total_in + 1e-12) / (total_out + 1e-12))
        if erle < MIN_ERLE_DB:
            # Фильтр эха не нашёл: задержка или путь не те. Сырой микрофон честнее «applied» без пользы.
            out_path.unlink(missing_ok=True)
            return Result(False, reason="low_erle", delay_ms=estimate.delay_s * 1000, erle_db=erle,
                          seconds=time.monotonic() - started, **common)
        spans = explained_spans(np.concatenate(mic_frames), np.concatenate(res_frames), frame / RATE,
                                floor=rule.noise * frame)
        return Result(True, delay_ms=estimate.delay_s * 1000, erle_db=erle, explained=spans,
                      seconds=time.monotonic() - started, **common)
    finally:
        mic.close()
        system.close()
        for path in scratch:
            path.unlink(missing_ok=True)
