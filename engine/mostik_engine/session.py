"""Потоковая сессия диктовки: PCM → VAD-окна → основная модель → final.

Звук копится в буфере. Каждые ~1,5 с нового звука Silero VAD смотрит только
хвост после последнего разреза (§12.2) — стоимость не растёт с длиной
диктовки. Законченное окно (после речи ≥300 мс тишины или 20 с речи) сразу
распознаётся основной моделью и уходит проверяющей. На `stop` досчитывается
остаток, применяется личный словарь, проверяющей даётся `wait_verifier_ms`, и
отбираются сомнения.
"""
from __future__ import annotations

import math
import threading
import time
from concurrent.futures import CancelledError
from dataclasses import dataclass
from typing import Any, Callable, Iterable

from . import crash_report
from . import languages as languages_mod
from . import paths  # noqa: F401 — кладёт transcriber в sys.path
from .doubts import DEFAULT_LIMIT, TermIndex, analyze
from .language_detect import MIN_SHARE
from .models import ModelMissing
from .models import log as _log
from .replace_rules import apply_rules
from .seams import join_windows, split_heard

from audio_transcription.fillers import (  # noqa: E402
    fix_punctuation_spacing,
    foreign_only,
    strip_fillers,
    strip_foreign_interjections,
)
from audio_transcription.glossary import GlossaryEntry  # noqa: E402
from audio_transcription.models import Segment  # noqa: E402

SAMPLE_RATE = 16_000
STEP_S = 1.5
MIN_SILENCE_S = 0.3
MAX_WINDOW_S = 20.0
PAD_S = 0.2
# Сколько хвоста тишины оставлять перед разрезом, если речи нет вовсе: начало
# фразы может уже идти, а VAD ещё не набрал 250 мс речи.
KEEP_SILENCE_S = 1.0
IDLE_TAIL_S = 3.0
# Хвост после последнего окна на `stop`: не длиннее 1,5 с, и в нём ≥3 кадров по 30 мс
# громче 0,3 от уровня речи окна (`extend_final_window`).
FINAL_TAIL_S = 1.5
FINAL_TAIL_LEVEL = 0.3
FINAL_TAIL_FRAMES = 3
# Пачка для проверяющей: уходит, набрав 8 с, и не длиннее 24 с.
PACK_MIN_S = 8.0
# Длинная диктовка ждёт проверяющую дольше короткой: на минутах речи быстрый текст одной модели
# заметно хуже, а ждать 20–60 с ради него не жалко. Пользователь может не ждать — skip_wait().
LONG_DICTATION_S = 30.0
LONG_WAIT_CAP_S = 180.0
# Но не намного дольше прогноза: проверяющая, опоздавшая вдвое и ещё на 10 с, скорее всего
# зависла (в логах ждали 54 с при прогнозе 8). Прогноза нет — только потолок.
LONG_WAIT_RATIO = 2.0
LONG_WAIT_SLACK_S = 10.0
# Основная модель отстала от речи больше чем на столько (звук пришёл, пока шёл прошлый шаг):
# машина не справляется, и проверяющая до конца записи не нужна — она отнимает у основной
# процессор и память, а на 8 ГБ очередь росла до минут после отпускания клавиши.
LAG_SHED_S = 20.0
PACK_MAX_S = 24.0
# Новое окно модель слышит вместе с последними секундами прошлых: без них она принимает паузу
# раздумья за конец предложения — ставит точку или «?» и начинает с заглавной (docs/bench.md, «Стыки окон»).
CONTEXT_S = 5.0
# Контекст стоит времени. Распознавание отстало от речи на столько — окна идут без него, пока не догонит;
# после отпускания клавиши он не должен прибавлять к вставке больше `CONTEXT_STOP_S`.
CONTEXT_LAG_S = 4.0
CONTEXT_STOP_S = 1.0
# По окнам короче скорость основной модели не меряем: в них почти всё — цена вызова.
RATE_MIN_S = 2.0


def plan_windows(
    spans: list[tuple[int, int]],
    tail_len: int,
    *,
    final: bool,
    sr: int = SAMPLE_RATE,
    min_silence_s: float = MIN_SILENCE_S,
    max_window_s: float = MAX_WINDOW_S,
    pad_s: float = PAD_S,
) -> tuple[list[tuple[int, int]], int]:
    """Законченные окна хвоста и новый разрез — всё в сэмплах от начала хвоста.

    Интервал речи закончен, если после него ≥`min_silence_s` тишины, если за
    ним идёт следующий интервал (VAD развёл их паузой или порезал по 20 с) или
    если он сам почти 20 с длиной. Соседние законченные интервалы пакуются в
    одно окно до `max_window_s`: короткая фраза распознаётся лучше в
    контексте, а проверяющая платит за каждый вызов.
    """
    spans = sorted((max(0, s), min(tail_len, e)) for s, e in spans if e > s)
    finished: list[tuple[int, int]] = []
    for index, (start, end) in enumerate(spans):
        is_last = index == len(spans) - 1
        done = (
            final
            or not is_last
            or tail_len - end >= min_silence_s * sr
            or end - start >= (max_window_s - 0.5) * sr
        )
        if not done:
            break
        finished.append((start, end))

    if not finished:
        if final:
            return [], tail_len
        if not spans and tail_len > IDLE_TAIL_S * sr:
            # Долгая тишина: выбрасываем её, чтобы VAD не гонял её снова.
            return [], tail_len - int(KEEP_SILENCE_S * sr)
        return [], 0

    pad = int(pad_s * sr)
    limit = int(max_window_s * sr)
    groups: list[list[tuple[int, int]]] = []
    for span in finished:
        if groups and span[1] - groups[-1][0][0] + 2 * pad <= limit:
            groups[-1].append(span)
        else:
            groups.append([span])

    windows: list[tuple[int, int]] = []
    boundary = 0
    following = spans[len(finished)][0] if len(finished) < len(spans) else tail_len
    for number, group in enumerate(groups):
        after = groups[number + 1][0][0] if number + 1 < len(groups) else following
        last = group[-1][1]
        start = max(boundary, group[0][0] - pad)
        # Разрез — не дальше `pad` за речью и не дальше середины паузы.
        end = min(last + pad, max(last, (last + after) // 2), tail_len)
        windows.append((start, end))
        boundary = end
    cut = tail_len if final else boundary
    return windows, cut


def extend_final_window(waveform: Any, window: tuple[int, int], sr: int = SAMPLE_RATE) -> tuple[int, int]:
    """На `stop` последнее окно дотягивается до конца звука, если в коротком хвосте что-то звучит.

    VAD не видит слово короче 250 мс, и окно кончалось через 0,2 с после последней найденной
    речи: короткое слово в конце терялось. Хвост берём, только если он не длиннее
    `FINAL_TAIL_S`, окно с ним не длиннее обычного и в нём есть ≥90 мс звука на уровне речи
    окна: тишину и щелчок клавиши модели не отдаём.
    """
    import numpy as np

    start, end = window
    rest = len(waveform) - end
    if rest <= 0 or rest > FINAL_TAIL_S * sr or len(waveform) - start > (MAX_WINDOW_S + PAD_S) * sr:
        return window
    hop = sr * 30 // 1000

    def levels(samples: Any) -> Any:
        frames = len(samples) // hop
        return np.sqrt((np.asarray(samples[: frames * hop], dtype=np.float32).reshape(frames, hop) ** 2).mean(axis=1))

    speech, tail = levels(waveform[start:end]), levels(waveform[end:])
    if not len(speech) or not len(tail):
        return window
    loud = int((tail > FINAL_TAIL_LEVEL * float(np.percentile(speech, 75))).sum())
    return (start, len(waveform)) if loud >= FINAL_TAIL_FRAMES else window


def final_tail_window(waveform: Any, after: int, speech: Any, sr: int = SAMPLE_RATE) -> tuple[int, int] | None:
    """На `stop`: звук после последнего окна, в котором VAD речи не нашёл, — отдельным окном,
    если в его последних `FINAL_TAIL_S` что-то звучит на уровне речи.

    Быстро брошенное в конце слово («да», «нет») короче 250 мс, и клавишу отпускают сразу —
    VAD его не видит (живой замер: слово до 0,29 с без тишины после него теряется всегда).
    `extend_final_window` спасает его, только если окно нарезано этим же шагом и слово не дальше
    1,5 с; здесь — остальные случаи: окно закрылось раньше или пауза перед словом длиннее.
    `speech` — звук последнего окна речи, мерка уровня. Тишина и щелчок клавиши не проходят.
    """
    import numpy as np

    hop = sr * 30 // 1000
    start = max(after, len(waveform) - int(FINAL_TAIL_S * sr))
    rest = np.asarray(waveform[start:], dtype=np.float32)
    reference = np.asarray(speech, dtype=np.float32)
    if len(rest) < FINAL_TAIL_FRAMES * hop or len(reference) < hop:
        return None

    def levels(samples: Any) -> Any:
        frames = len(samples) // hop
        return np.sqrt((samples[: frames * hop].reshape(frames, hop) ** 2).mean(axis=1))

    loud = np.flatnonzero(levels(rest) > FINAL_TAIL_LEVEL * float(np.percentile(levels(reference), 75)))
    if len(loud) < FINAL_TAIL_FRAMES:
        return None
    return max(after, start + int(loud[0]) * hop - int(PAD_S * sr)), len(waveform)


@dataclass
class Window:
    index: int
    start: int
    end: int
    text: str = ""
    primary_ms: float = 0.0
    pack: int | None = None
    # Окно, вместе с концом которого услышано это: знак и буква на их стыке уже верные.
    heard_after: int | None = None

    @property
    def start_s(self) -> float:
        return self.start / SAMPLE_RATE

    @property
    def end_s(self) -> float:
        return self.end / SAMPLE_RATE


@dataclass
class Pack:
    """Пачка соседних окон для проверяющей (отступление от §12.3).

    Whisper платит за каждый вызов: на коротких окнах проверяющая не успевала
    к концу большинства диктовок (`late`). Пачка от 8 до 24 с уходит, как только
    набралась; остаток — одной пачкой на `stop`. Пара основная/проверяющая
    теперь 1:1 по пачкам: текст окон пачки против текста пачки.
    """

    index: int
    windows: list[int]
    start: int
    end: int
    sent: bool = False
    text: str | None = None
    seconds: float = 0.0
    sent_final: bool = False
    submitted: bool = False
    # Когда пачка ушла проверяющей (monotonic): для прогноза «успеет ли» на stop.
    submitted_at: float | None = None
    # Язык определился с опозданием, окна распознаны заново: старая пачка в итог не идёт.
    void: bool = False

    @property
    def start_s(self) -> float:
        return self.start / SAMPLE_RATE

    @property
    def end_s(self) -> float:
        return max(self.end, self.start) / SAMPLE_RATE

    @property
    def length_s(self) -> float:
        return (self.end - self.start) / SAMPLE_RATE


class Session:
    """Одна диктовка. `append` зовёт поток протокола, остальное — рабочий поток."""

    def __init__(
        self,
        session_id: str,
        language: str,
        *,
        pool: Any,
        verifier: Any = None,
        verify: bool = True,
        hotwords: Iterable[str] = (),
        terms: TermIndex | None = None,
        personal: list[GlossaryEntry] | None = None,
        emit: Callable[[dict], None] | None = None,
        limit: int = DEFAULT_LIMIT,
        step_s: float = STEP_S,
    ) -> None:
        self.id = session_id
        self.language = language
        self.pool = pool
        self.verifier = verifier if verify else None
        self.hotwords = list(hotwords)
        self.terms = terms or TermIndex()
        self.personal = personal or []
        self.emit = emit or (lambda _event: None)
        self.limit = limit
        # Пары «услышано → вариант», отклонённые пользователем (`doubts.rejected_keys`). Ставит сервер.
        self.rejected_doubts: frozenset[tuple[str, str]] = frozenset()
        self.step_samples = int(step_s * SAMPLE_RATE)
        self.started_at = time.monotonic()
        self._buffer = bytearray()
        self._samples = 0
        self._lock = threading.Lock()
        self._verifier_done = threading.Condition()
        self._skip_wait = False
        self._cut = 0  # сэмпл, до которого окна уже нарезаны
        self._checked = 0  # длина буфера (в сэмплах) на прошлом прогоне VAD
        self.windows: list[Window] = []
        self.packs: list[Pack] = []
        # Окна, на которых основная модель упала: их текст пуст, счёт уходит в `final.stats`.
        self.failed_windows = 0
        self._fed = 0  # сколько окон уже отдано потоковой полировке
        self.vad_ms = 0.0
        self.cancelled = False
        self.step_queued = False
        # Клавишу отпустили (`cmd_stop`): дальше распознавание догоняет — сообщаем ход в плашку.
        self.stopping = False
        # Прогноз для полосы в плашке (`eta_ms`): до какого сэмпла распознано, сколько было на `stop`,
        # сколько проверяющую ждёт короткая диктовка.
        self._recognized = 0
        self._stop_from = 0
        self._wait_ms = 0.0
        # Секунд работы основной модели на секунду звука и ожидаемое причёсывание, мс (0 — его не будет,
        # None — ещё не мерили). Начальные значения ставит сервер — по прошлым диктовкам.
        self.asr_rate: float | None = None
        self.polish_hint_ms: float | None = 0.0
        # Отставание больше `LAG_SHED_S`: проверяющая для этой записи выключена (`_shed_verifier`).
        self.verifier_shed = False
        # Причёсывание после `final` (D3): {backend, style, timeout_s} или None. Ставит сервер.
        self.polish: dict | None = None
        # Потоковая полировка (D3, §3): у потоковых бэкендов (MLX) — `PolishStream`, сюда
        # по мере готовности уходят окна; инструкцию модель прогнала ещё на старте. Ставит сервер.
        self.polish_stream: Any = None
        # «Диктовка закончилась» для локальной LLM: её фоновые задачи (встречи, «Спросить») ждут.
        self.llm_releases: list[Callable[[], None]] = []
        # Автоопределение языка (L5): ставит сервер. `languages` — список пользователя (≥2);
        # `detector(window_id, session, pcm16, languages)` отправляет окно Whisper;
        # `on_language(session)` — язык сменился, словари и проверяющую пора взять под него.
        self.languages: list[str] = []
        self.detector: Callable[[str, str, bytes, list[str]], bool] | None = None
        self.on_language: Callable[["Session"], None] | None = None
        self.language_info: dict | None = None
        self._detected: dict | None = None
        # `detector_status()` → (`loading` | `ready` | `dead`, когда процесс стал готов): срок ответа
        # после `stop` считается от готовности, а не от отправки — Whisper мог ещё грузиться.
        self.detector_status: Callable[[], tuple[str, float | None]] | None = None
        self._detect_at = 0.0
        self._detect_default = language
        # Ответ не пришёл в срок: диктовка идёт на языке по умолчанию, но опоздавший ответ применится.
        self._detect_pending = False
        # Какой доле верить: у записи короче `MIN_SPEECH_S` порог выше (`_maybe_resolve_language`).
        self._detect_min_share = MIN_SHARE
        # Раскладка хвоста для `final.timings` (шаг 0): ставит сервер в `_prepare`.
        self.prepare_ms: float | None = None
        self.model_load_ms: float | None = None

    # --- поток протокола --------------------------------------------------

    def append(self, pcm: bytes) -> None:
        if len(pcm) % 2:
            raise ValueError("PCM int16: нечётное число байт")
        with self._lock:
            self._buffer.extend(pcm)
            self._samples += len(pcm) // 2

    @property
    def samples(self) -> int:
        with self._lock:
            return self._samples

    def due(self) -> bool:
        return self.samples - self._checked >= self.step_samples

    # --- рабочий поток ----------------------------------------------------

    def _pcm(self, start: int, end: int | None = None) -> bytes:
        with self._lock:
            return bytes(self._buffer[start * 2 : None if end is None else end * 2])

    def step(self, final: bool = False) -> list[Window]:
        """VAD по хвосту после разреза; законченные окна — в распознавание."""
        import numpy as np

        if self.cancelled:
            return []
        self._apply_late_language()
        total = self.samples
        self._checked = total
        tail = self._pcm(self._cut, total)
        planned: list[tuple[int, int]] = []
        cut = 0
        waveform = None
        if tail:
            waveform = np.frombuffer(tail, dtype="<i2").astype(np.float32) / 32768.0
            started = time.monotonic()
            spans = self.pool.speech_spans(waveform)
            self.vad_ms += (time.monotonic() - started) * 1000
            planned, cut = plan_windows(spans, len(waveform), final=final)
            if final and planned:
                planned[-1] = extend_final_window(waveform, planned[-1])
            if final and (planned or self.windows):
                # Короткое слово после последней найденной речи: VAD его не увидел.
                after = planned[-1][1] if planned else 0
                speech = (waveform[planned[-1][0]:planned[-1][1]] if planned else
                          np.frombuffer(self._pcm(self.windows[-1].start, self.windows[-1].end), dtype="<i2")
                          .astype(np.float32) / 32768.0)
                extra = final_tail_window(waveform, after, speech)
                if extra is not None:
                    planned.append(extra)
            if (final and not planned and not self.windows and len(waveform) >= SAMPLE_RATE // 2
                    and self._silence_safe()):
                # VAD не нашёл речи во всей диктовке: всё равно даём модели шанс
                # на тихую фразу — пустой ответ ничего не стоит.
                planned = [(0, min(len(waveform), int(MAX_WINDOW_S * SAMPLE_RATE)))]
        if (planned or (final and self.windows)) and self.languages and self.language_info is None:
            self._maybe_resolve_language([waveform[start:end] for start, end in planned], final=final)
        made: list[Window] = []
        for number, (start, end) in enumerate(planned):
            if self.cancelled:
                return made
            window = Window(len(self.windows), self._cut + start, self._cut + end)
            self.windows.append(window)
            made.append(window)
            self._pack(window, flush=final and number == len(planned) - 1)
            self._recognize(window, waveform[start:end])
            if self.stopping:
                self._report_catch_up()
        if final and not planned:
            self._flush()
        self._cut += cut
        behind_s = (self.samples - self._checked) / SAMPLE_RATE
        if behind_s > LAG_SHED_S:
            self._shed_verifier(behind_s)
        return made

    def begin_stop(self, wait_verifier_ms: float = 0.0) -> None:
        """Клавишу отпустили (поток протокола): отсчёт хода — от уже распознанного, а не от начала записи.
        Первое событие уходит сразу, чтобы полоса в плашке пошла с нуля."""
        self._wait_ms = max(0.0, wait_verifier_ms)
        self._stop_from = max(self._recognized, self._cut)
        self.stopping = True
        self._report_catch_up()

    def _report_catch_up(self) -> None:
        """Плашка после отпускания: сколько из оставшегося на `stop` звука распознано (десятые секунды)."""
        total = self.samples - self._stop_from
        done = min(max(self._recognized - self._stop_from, 0), total)
        if total >= SAMPLE_RATE // 10:
            self.emit({"event": "progress", "task": "dictation", "session": self.id, "stage": "asr",
                       "done": done * 10 // SAMPLE_RATE, "total": total * 10 // SAMPLE_RATE,
                       **self.eta_fields()})

    def eta_fields(self) -> dict[str, int]:
        """`eta_ms` для события `progress`; прогноза ещё нет — поля нет."""
        eta = self.eta_ms()
        return {} if eta is None else {"eta_ms": round(eta)}

    def eta_ms(self) -> float | None:
        """Сколько ещё до готового текста: остаток распознавания, сверка и причёсывание вместе.

        Одна полоса идёт через все этапы, поэтому прогноз общий. Чего-то из этого ещё не мерили — None.
        """
        left_s = max(0, self.samples - max(self._recognized, self._cut)) / SAMPLE_RATE
        if self.polish_hint_ms is None or (left_s and self.asr_rate is None):
            return None
        verify_s = self._verify_forecast_s(left_s)
        if verify_s is None:
            return None
        return (left_s * (self.asr_rate or 0.0) + verify_s) * 1000 + self.polish_hint_ms

    def _verify_forecast_s(self, left_s: float) -> float | None:
        """Сколько ждать проверяющую с учётом пачек, которые ещё не ушли; ждать не будем — 0."""
        if self.verifier is None or not self.verifier.available or self.verifier_shed or self._skip_wait:
            return 0.0
        long = self.samples / SAMPLE_RATE >= LONG_DICTATION_S
        if not long and not self._wait_ms:
            return 0.0
        forecast = self.verifier_forecast_s()
        ahead = math.ceil(left_s / PACK_MAX_S)
        cost = getattr(self.verifier, "call_ema_s", None)
        if forecast is None or (ahead and not cost):
            return None if long else self._wait_ms / 1000
        forecast += ahead * (cost or 0.0)
        if long:
            return min(forecast, LONG_WAIT_CAP_S)
        return forecast if forecast * 1000 <= self._wait_ms else 0.0

    def _shed_verifier(self, behind_s: float) -> None:
        """Основная модель не успевает за речью: проверяющую до конца записи не зовём и не ждём."""
        if self.verifier_shed or self.verifier is None:
            return
        self.verifier_shed = True
        _log(f"{self.id}: основная модель отстала на {behind_s:.0f} с — проверяющая для этой записи выключена")
        cancel = getattr(self.verifier, "cancel", None)
        if cancel is not None:
            cancel(self.id)
        self.skip_wait()

    def _silence_safe(self) -> bool:
        """Основной модели можно дать звук без найденной речи: Whisper на тишине выдумывает
        («Thank you.»), поэтому пул отвечает за свою модель; без ответа — можно, как раньше."""
        check = getattr(self.pool, "silence_safe", None)
        return True if check is None else bool(check(self.language))

    # --- пачки проверяющей ------------------------------------------------

    def _pack(self, window: Window, *, flush: bool) -> None:
        """Окно в открытую пачку; набралось ≥8 с (или stop) — пачка уходит."""
        current = self.packs[-1] if self.packs and not self.packs[-1].sent else None
        if current is not None and (window.end - current.start) / SAMPLE_RATE > PACK_MAX_S:
            self._send(current)
            current = None
        if current is None:
            current = Pack(len(self.packs), [], window.start, window.end)
            self.packs.append(current)
        current.windows.append(window.index)
        current.end = window.end
        window.pack = current.index
        if flush or current.length_s >= PACK_MIN_S:
            self._send(current, final=flush)

    def _flush(self) -> None:
        if self.packs and not self.packs[-1].sent:
            self._send(self.packs[-1], final=True)

    def _send(self, pack: Pack, *, final: bool = False) -> None:
        pack.sent_final = final
        if self.verifier is None or not self.verifier.available or self.verifier_shed:
            pack.sent = True  # закрыта, но не отправлена: сравнивать не с чем
            return
        pack.sent = True
        submitted = self.verifier.submit(
            f"{self.id}:{pack.index}", self.id, self._pcm(pack.start, pack.end),
            self.language, self.hotwords,
        )
        pack.submitted = bool(submitted)
        if pack.submitted:
            pack.submitted_at = time.monotonic()

    def _recognize(self, window: Window, waveform: Any) -> None:
        started = time.monotonic()
        before = self._context(window)
        heard_s = window.end_s - window.start_s
        try:
            if before is not None:
                import numpy as np

                left, earlier, context = before
                heard_s += len(context) / SAMPLE_RATE
                together = self.pool.recognize(np.concatenate([context, waveform]), self.language, hotwords=self.hotwords)
                split = split_heard(left.text, together or "", earlier)
                if split is not None:
                    left.text, window.text = split
                    window.heard_after = left.index
            if window.heard_after is None:
                if before is not None:
                    heard_s += window.end_s - window.start_s
                window.text = self.pool.recognize(waveform, self.language, hotwords=self.hotwords)
        except ModelMissing:
            raise  # модели нет вовсе — это ответ пользователю, а не сбой одного окна
        except Exception as error:  # noqa: BLE001 — сбой одного окна не стоит всей диктовки
            # Окно остаётся пустым и нарезанным: остальной текст доходит до `final`,
            # а разрез двигается дальше — повторного распознавания дублем не будет.
            self.failed_windows += 1
            _log(f"{self.id}: окно {window.index} не распознано: {crash_report.describe(error)}")
        window.primary_ms = (time.monotonic() - started) * 1000
        self._recognized = max(self._recognized, window.end)
        if heard_s > 0 and (heard_s >= RATE_MIN_S or self.asr_rate is None):
            rate = window.primary_ms / 1000 / heard_s
            self.asr_rate = rate if self.asr_rate is None else 0.7 * self.asr_rate + 0.3 * rate
        _log(
            f"{self.id}: окно {window.index} {window.start_s:.1f}–{window.end_s:.1f} с, "
            f"основная {window.primary_ms:.0f} мс"
        )
        self._feed_polish(upto=window.index)
        if window.text:
            self.emit(
                {
                    "event": "partial",
                    "session": self.id,
                    "text": self.live_text(),
                    "window": window.index,
                    "window_text": window.text,
                }
            )

    def _context(self, window: Window) -> tuple[Window, str, Any] | None:
        """Последнее окно с текстом, текст окон до него в контексте и звук перед новым окном (до `CONTEXT_S`, без пауз) или None."""
        import numpy as np

        if CONTEXT_S <= 0:
            return None
        if self.stopping:
            if (self.asr_rate or 0.0) * CONTEXT_S > CONTEXT_STOP_S:
                return None
        elif (self.samples - self.windows[-1].end) / SAMPLE_RATE > CONTEXT_LAG_S:
            return None
        foreign = self._foreign_windows()
        spoken = [w for w in self.windows[:window.index] if w.text.strip() and not foreign[w.index]]
        if not spoken:
            return None
        left, need, parts, texts = spoken[-1], int(CONTEXT_S * SAMPLE_RATE), [], []
        for item in reversed(spoken):
            start = max(item.start, item.end - need)
            parts.append(np.frombuffer(self._pcm(start, item.end), dtype="<i2").astype(np.float32) / 32768.0)
            texts.append(item.text)
            need -= item.end - start
            if need <= 0:
                break
        return left, " ".join(texts[:0:-1]), np.concatenate(parts[::-1])

    def _feed_polish(self, upto: int) -> None:
        """Окна до `upto` — потоковой полировке. Последнее окно ждёт следующего: знак в его конце
        ещё может смениться, а поданное должно остаться префиксом итога — тогда модель
        переиспользует уже прогнанный кэш. Чистка та же, что у итога в `finish`."""
        if self.polish_stream is None:
            return
        foreign = self._foreign_windows()
        while self._fed < upto:
            window = self.windows[self._fed]
            self._fed += 1
            if not window.text or foreign[window.index]:
                continue
            try:
                self.polish_stream.feed(fix_punctuation_spacing(strip_fillers(window.text, self.language)[0], self.language))
            except Exception as error:  # noqa: BLE001 — полировка не роняет диктовку
                _log(f"{self.id}: подача окна полировщику: {crash_report.describe(error)}")

    def _foreign_windows(self) -> list[bool]:
        """Окна, где GigaAM услышала в паузе или шуме одно «Okay.» или «Yeah.» посреди русской речи:
        в итог они не идут. В `raw_text` остаются."""
        texts = [window.text for window in self.windows]
        return foreign_only(texts) if self.language == "ru" else [False] * len(texts)

    def live_text(self) -> str:
        text = ""
        for window in self.windows:
            if window.text:
                text = languages_mod.glue(text, window.text)
        return text.strip()

    def _maybe_resolve_language(self, planned: list[Any], *, final: bool) -> None:
        """Спросить язык, когда речи набралось `MIN_SPEECH_S` (или запись кончилась).

        Язык выбирается один раз на всю диктовку, а по первой фразе в секунду Whisper путает русский
        с английским — и дальше переводил русскую речь. До порога окна идут на языке по умолчанию;
        если язык окажется другим, `_set_language` распознает их заново."""
        import numpy as np

        from .language_detect import DETECT_SECONDS, MIN_SPEECH_S, SHORT_MIN_SHARE

        spoken = [np.frombuffer(self._pcm(window.start, window.end), dtype="<i2").astype(np.float32) / 32768.0
                  for window in self.windows]
        speech = np.concatenate([*spoken, *planned])
        short = len(speech) < MIN_SPEECH_S * SAMPLE_RATE
        if short and not final:
            return
        self._detect_min_share = SHORT_MIN_SHARE if short else MIN_SHARE
        self._resolve_language(speech[: int(DETECT_SECONDS * SAMPLE_RATE)], patient=final)

    def _resolve_language(self, waveform: Any, *, patient: bool = False) -> None:
        """L5: язык по первым секундам речи среди `languages`; не вышло — остаётся язык по умолчанию.

        Ответ ждём `TIMEOUT_S`. Не пришёл — диктовка идёт на языке по умолчанию, но опоздавший
        ответ ещё применится (`_apply_late_language`): окна распознаются заново на верном языке.
        `patient` — уже после `stop`: звука больше не будет, и срок считается от готовности
        процесса Whisper (он мог ещё грузиться), а не от отправки.
        """
        import numpy as np

        self._detect_at = started = time.monotonic()
        self._detect_default = self.language
        submitted = False
        if self.detector is not None:
            pcm = (np.clip(np.asarray(waveform, dtype=np.float32), -1.0, 1.0) * 32767).astype("<i2").tobytes()
            try:
                submitted = bool(self.detector(f"{self.id}:detect", self.id, pcm, list(self.languages)))
            except Exception as error:  # noqa: BLE001 — без определения диктовка идёт как раньше
                _log(f"{self.id}: определение языка: {crash_report.describe(error)}")
        probs = self._wait_detect(patient=patient) if submitted else None
        self._detect_pending = submitted and probs is None
        self._set_language(probs, "timeout" if submitted else "unavailable")

    def _wait_detect(self, *, patient: bool) -> dict | None:
        """Ответ на определение языка или None. Терпеливо (после `stop`): пока Whisper грузится,
        срок не идёт, но всё вместе — не дольше `COLD_WAIT_S`; «Вставить быструю версию» обрывает."""
        from .language_detect import COLD_WAIT_S, TIMEOUT_S

        cap = self._detect_at + COLD_WAIT_S
        with self._verifier_done:
            while self._detected is None and not self.cancelled:
                now = time.monotonic()
                deadline = self._detect_at + TIMEOUT_S
                if patient and self.detector_status is not None:
                    if self._skip_wait:
                        break
                    state, ready_at = self.detector_status()
                    if state == "dead":
                        break
                    deadline = cap if state == "loading" else min(cap, max(self._detect_at, ready_at or 0.0) + TIMEOUT_S)
                if now >= deadline:
                    break
                self._verifier_done.wait(min(deadline - now, 0.05))
            return self._detected

    def _set_language(self, probs: dict | None, missing: str, *, late: bool = False) -> None:
        from .language_detect import pick_language

        language, share = pick_language(probs, self.languages, self._detect_default, self._detect_min_share)
        # Причина отката: `timeout` — Whisper не ответил в срок, `unavailable` — окно не ушло,
        # `empty` — ответ без вероятностей (ошибка в процессе).
        reason = missing if probs is None else (None if probs else "empty")
        self.language_info = {
            "detected": language, "share": share, "probs": probs or {}, "from": list(self.languages),
            "fallback": reason is not None, "ms": round((time.monotonic() - self._detect_at) * 1000, 1),
            **({"reason": reason} if reason else {}), **({"late": True} if late else {}),
        }
        _log(f"{self.id}: язык {language} (доля {share}, {self.language_info['ms']:.0f} мс"
             + (f", откат: {reason}" if reason else "") + (", ответ опоздал" if late else "") + ")")
        if language == self.language:
            return
        redo = bool(self.windows)
        if redo and self.verifier is not None:
            self.verifier.cancel(self.id)  # пачки на старом языке сравнивать не с чем
        self.language = language
        if self.on_language is not None:
            self.on_language(self)
        if redo:
            self._redo_windows()

    def _apply_late_language(self, *, wait: bool = False) -> None:
        """Рабочий поток: опоздавший ответ на определение языка. `wait` — на `stop` дождаться его."""
        if not self._detect_pending:
            return
        if wait:
            probs = self._wait_detect(patient=True)
        else:
            with self._verifier_done:
                probs = self._detected
        if probs is None:
            return
        self._detect_pending = False
        self._set_language(probs, "timeout", late=True)

    def _redo_windows(self) -> None:
        """Язык сменился после первых окон: они распознаны не той моделью — распознаём заново
        (звук всей диктовки в буфере). Старые пачки проверяющей в итог не идут."""
        import numpy as np

        for pack in self.packs:
            pack.void, pack.sent, pack.windows = True, True, []
        self.failed_windows = 0
        for window in self.windows:
            window.text, window.pack, window.heard_after = "", None, None
        _log(f"{self.id}: язык {self.language} — заново {len(self.windows)} окон")
        self.language_info["redone"] = len(self.windows)
        for window in self.windows:
            self._pack(window, flush=False)
            samples = np.frombuffer(self._pcm(window.start, window.end), dtype="<i2").astype(np.float32) / 32768.0
            self._recognize(window, samples)

    def on_verifier(self, message: dict) -> None:
        """Ответ проверяющей на пачку (поток чтения клиента)."""
        if str(message.get("window_id", "")).endswith(":detect"):
            with self._verifier_done:
                probs = message.get("probs")
                self._detected = probs if isinstance(probs, dict) and probs else {}
                self._verifier_done.notify_all()
            return
        try:
            index = int(str(message.get("window_id", "")).rsplit(":", 1)[1])
        except (IndexError, ValueError):
            return
        with self._verifier_done:
            if 0 <= index < len(self.packs):
                pack = self.packs[index]
                if message.get("error"):
                    pack.submitted = False
                else:
                    pack.text = str(message.get("text") or "")
                    pack.seconds = float(message.get("seconds") or 0.0)
            self._verifier_done.notify_all()

    def _submitted(self) -> list[Pack]:
        return [pack for pack in self.packs if pack.submitted and not pack.void]

    def skip_wait(self) -> None:
        """«Вставить быструю версию»: перестать ждать проверяющую, взять то, что уже готово."""
        with self._verifier_done:
            self._skip_wait = True
            self._verifier_done.notify_all()

    def _wait_verifier(self, deadline: float, on_progress: Callable[[int, int], None] | None = None) -> bool:
        reported = -1
        with self._verifier_done:
            while True:
                submitted = self._submitted()
                waiting = [pack for pack in submitted if pack.text is None]
                if not waiting:
                    return True
                if on_progress is not None and len(submitted) - len(waiting) != reported:
                    reported = len(submitted) - len(waiting)
                    on_progress(reported, len(submitted))
                left = deadline - time.monotonic()
                if self._skip_wait or left <= 0 or (self.verifier is not None and not self.verifier.running()):
                    return False
                self._verifier_done.wait(min(left, 0.05))

    def verifier_forecast_s(self, now: float | None = None) -> float | None:
        """Сколько ещё проверяющей до ответа на все ушедшие пачки (шаг 1, п. 4).

        Пачки она считает по одной: оставшееся от самой старой + цена вызова на каждую
        следующую. Цена — скользящее среднее клиента (`call_ema_s`); её ещё нет — None.
        """
        now = time.monotonic() if now is None else now
        with self._verifier_done:
            waiting = [pack for pack in self._submitted() if pack.text is None]
        if not waiting:
            return 0.0
        cost = getattr(self.verifier, "call_ema_s", None)
        if not cost:
            return None
        oldest = min(pack.submitted_at or now for pack in waiting)
        return max(0.0, cost - (now - oldest)) + cost * (len(waiting) - 1)

    def finish(self, wait_verifier_ms: float = 0.0, stop_at: float | None = None,
               on_wait: Callable[[int, int], None] | None = None) -> dict:
        """Остаток → словарь → проверяющая (с ожиданием) → сомнения → `final`.

        Диктовка от `LONG_DICTATION_S` ждёт проверяющую не намного дольше прогноза
        (`LONG_WAIT_RATIO`, `LONG_WAIT_SLACK_S`) и не дольше `LONG_WAIT_CAP_S`,
        сообщая `on_wait(проверено пачек, всего)`; `skip_wait()` прерывает ожидание.
        """
        stop_at = time.monotonic() if stop_at is None else stop_at
        audio_timing = self.finish_audio(stop_at)
        return self.finish_text(wait_verifier_ms, stop_at, audio_timing, on_wait)

    def finish_audio(self, stop_at: float) -> tuple[float, float]:
        """Последние обращения к моделям речи — только в очереди ASR."""
        queued_ms = (time.monotonic() - stop_at) * 1000
        self.step(final=True)
        # Определение языка не успело к первому окну (холодный Whisper): дожидаемся здесь.
        self._apply_late_language(wait=True)
        self._flush()
        self._feed_polish(upto=len(self.windows))
        self._recognized = self.samples  # хвост тишины не распознаётся — в прогнозе его больше нет
        # Поздняя смена языка уже закончилась, все пачки отправлены. Дальше нужны
        # только тексты, границы окон и длительность, даже если сверка ждёт минуты.
        with self._lock:
            self._buffer.clear()
        remainder_ms = (time.monotonic() - stop_at) * 1000 - queued_ms
        return queued_ms, remainder_ms

    def finish_text(self, wait_verifier_ms: float, stop_at: float, audio_timing: tuple[float, float],
                    on_wait: Callable[[int, int], None] | None = None) -> dict:
        """Все окна нарезаны: ждём ответы второй модели и сверяем тексты этой сессии."""
        queued_ms, remainder_ms = audio_timing
        if self.cancelled:
            raise CancelledError()
        raw_text = self.live_text()
        if self.failed_windows and not raw_text:
            # Отдавать нечего: пусть пользователь увидит ошибку, а не пустую вставку.
            raise RuntimeError(f"основная модель не распознала ни одного окна ({self.failed_windows})")

        # Сегмент — пачка целиком: текст её окон против текста проверяющей.
        auto = [entry for entry in self.personal if entry.auto_apply]
        segments: list[Segment] = []
        glossary_fixes = []
        pack_of_segment: list[Pack] = []
        # До склейки: на стыке «Завтра.» + «Okay.» точка снимается, и паразит уже не отдельная фраза.
        # Русские филлеры здесь не трогаем: «5» + «мм.» — единица, и видно это только после склейки.
        spoken = [window.text for window in self.windows]
        if self.language == "ru":
            spoken = ["" if junk else strip_foreign_interjections(text)[0]
                      for text, junk in zip(spoken, self._foreign_windows())]
        heard: list[bool] = []  # стык перед окном расставила сама модель
        last = None  # последнее окно, которое идёт в итог
        for window, text in zip(self.windows, spoken):
            heard.append(window.heard_after is not None and window.heard_after == last)
            last = window.index if text else last
        heard_segments: dict[tuple[float, float], bool] = {}
        for pack in self.packs:
            # Стыки окон без ложных точек: «у Acme. И у Globex» → «у Acme и у Globex».
            kept = [i for i in pack.windows if spoken[i]]
            text = join_windows([spoken[i] for i in kept], self.language, [heard[i] for i in kept])
            if not text:
                continue
            heard_segments[(pack.start_s, pack.end_s)] = heard[kept[0]]
            fixed, fixes = apply_rules([Segment(pack.start_s, pack.end_s, text)], auto)
            segments.extend(fixed)
            glossary_fixes.extend(fixes)
            pack_of_segment.append(pack)

        used = self._submitted()
        verifier_wait_ms = 0.0
        forecast_ms: float | None = None
        if self.verifier is None or not used:
            status = "off"
            if self.verifier is not None and self.verifier.available and not self.windows:
                status = "done"
        else:
            long = self.samples / SAMPLE_RATE >= LONG_DICTATION_S
            wait_s = max(0.0, wait_verifier_ms) / 1000
            deadline = stop_at + (max(wait_s, LONG_WAIT_CAP_S) if long else wait_s)
            forecast = self.verifier_forecast_s()
            forecast_ms = None if forecast is None else round(forecast * 1000, 1)
            waited = time.monotonic()
            if long and forecast is not None:
                deadline = min(deadline, max(stop_at + wait_s,
                                             waited + forecast * LONG_WAIT_RATIO + LONG_WAIT_SLACK_S))
            if not long and forecast is not None and forecast > 0 and time.monotonic() + forecast > deadline:
                # Заведомо не успеет: сомнения по уже готовым пачкам, без ожидания (было 1,2 с впустую).
                complete = False
            else:
                complete = self._wait_verifier(deadline, on_wait if long else None)
            if self.cancelled:
                raise CancelledError()
            verifier_wait_ms = (time.monotonic() - waited) * 1000
            covered = all(pack.submitted for pack in self.packs if not pack.void)
            status = "done" if complete and covered else "late"
            if not complete:
                self.verifier.cancel(self.id)

        verifier_segments = None
        compared = segments
        if status in ("done", "late") and used:
            with self._verifier_done:
                answered = {pack.index: pack.text for pack in self.packs if pack.text is not None and not pack.void}
            verifier_segments = [
                Segment(pack.start_s, pack.end_s, answered[pack.index])
                for pack in self.packs
                if (answered.get(pack.index) or "").strip()
            ]
            # Опоздавшие пачки в сравнение не идут: без пары основная дала бы
            # пункт «нет соответствующего сегмента».
            compared = [
                segment
                for segment, pack in zip(segments, pack_of_segment)
                if pack.index in answered
            ]

        started = time.monotonic()
        analysis = analyze(
            compared,
            verifier_segments,
            language=self.language,
            personal=self.personal,
            limit=self.limit,
            terms=self.terms,
            rejected=self.rejected_doubts,
        )
        analysis_ms = (time.monotonic() - started) * 1000
        fixed_map = {(s.start, s.end): s for s in analysis.segments}
        final_segments = [fixed_map.get((s.start, s.end), s) for s in segments]
        text = join_windows([segment.text for segment in final_segments], self.language,
                            [heard_segments.get((segment.start, segment.end), False) for segment in final_segments])
        text = fix_punctuation_spacing(strip_fillers(text, self.language)[0], self.language)

        corrections = [
            {"from": fix.before, "to": fix.after} for fix in [*glossary_fixes, *analysis.corrections]
        ]
        primary_ms = sum(window.primary_ms for window in self.windows)
        verifier_ms = sum(pack.seconds for pack in self.packs) * 1000
        self.release_llm()
        now = time.monotonic()
        _log(
            f"{self.id}: хвост {(now - stop_at) * 1000:.0f} мс = очередь {queued_ms:.0f} + "
            f"остаток {remainder_ms:.0f} + проверяющая {verifier_wait_ms:.0f} + сомнения; проверяющая {status}"
            + (f" (прогноз {forecast_ms:.0f} мс)" if forecast_ms is not None else "")
        )
        return {
            "event": "final",
            "session": self.id,
            "text": text,
            "raw_text": raw_text,
            "doubts": [doubt.to_dict() for doubt in analysis.doubts],
            # Только для полировщика: сервер забирает поле до отправки `final`.
            "disputes": analysis.disputes,
            "corrections": corrections,
            "language": self.language,
            **({"language_detect": self.language_info} if self.language_info else {}),
            "timings": {
                "audio_s": round(self.samples / SAMPLE_RATE, 3),
                "tail_ms": round((now - stop_at) * 1000, 1),
                "primary_ms": round(primary_ms, 1),
                "verifier_ms": round(verifier_ms, 1),
                "total_ms": round(self.vad_ms + primary_ms + analysis_ms, 1),
                "vad_ms": round(self.vad_ms, 1),
                "analysis_ms": round(analysis_ms, 1),
                # Раскладка хвоста (шаг 0): очередь рабочего потока к stop, остаток, ожидание проверяющей.
                "queued_ms": round(queued_ms, 1),
                "remainder_ms": round(remainder_ms, 1),
                "verifier_wait_ms": round(verifier_wait_ms, 1),
                **({"verifier_forecast_ms": forecast_ms} if forecast_ms is not None else {}),
                **({"prepare_ms": round(self.prepare_ms, 1)} if self.prepare_ms is not None else {}),
                **({"model_load_ms": round(self.model_load_ms, 1)} if self.model_load_ms is not None else {}),
                **({"verifier_shed": True} if self.verifier_shed else {}),
            },
            "verifier": status,
            "stats": {
                "windows": len(self.windows),
                "packs": sum(1 for pack in self.packs if not pack.void),
                "verified": sum(1 for pack in self.packs if pack.text is not None and not pack.void),
                "review_items": analysis.review_items,
                "doubt_candidates": analysis.candidates,
                **({"failed_windows": self.failed_windows} if self.failed_windows else {}),
            },
        }

    def release_llm(self) -> None:
        with self._lock:
            releases, self.llm_releases = self.llm_releases, []
        for release in releases:
            try:
                release()
            except Exception:  # noqa: BLE001
                pass

    def cancel(self) -> None:
        self.cancelled = True
        self.skip_wait()
        self.release_llm()
        if self.polish_stream is not None:
            try:
                self.polish_stream.cancel()
            except Exception:  # noqa: BLE001
                pass
        if self.verifier is not None:
            self.verifier.cancel(self.id)
