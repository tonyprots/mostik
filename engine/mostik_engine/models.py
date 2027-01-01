"""Пул моделей: каждая грузится один раз и живёт в памяти до простоя.

Классы `backends` из transcriber грузят модель на каждый вызов — для диктовки
это секунды на каждое окно (§12.1). Здесь модели держит сам движок: GigaAM v4
E2E (ru) в процессе, Whisper Turbo (остальные языки) — в отдельном процессе MLX, как
откалибровано в transcriber, и Silero VAD; всё офлайн из кэша HF.
"""
from __future__ import annotations

import os
import threading
import time
from dataclasses import replace
from pathlib import Path
from typing import Any

from . import crash_report
from . import languages
from . import paths  # noqa: F401 — кладёт transcriber в sys.path

from audio_transcription import catalog  # noqa: E402
from audio_transcription.audio import gain_for_vad  # noqa: E402
from audio_transcription.backends import clean_onnx_text, force_hub_offline  # noqa: E402

SAMPLE_RATE = 16_000
PRIMARY_IDLE_S = 600.0
# Модель прогрета заранее, но диктовки так и не было, а памяти не хватает (`memory_policy.release_unused_early`).
UNUSED_IDLE_S = 180.0
# Как в transcriber: для английского Whisper точнее Parakeet (4,0% WER против 6,3%).
PRIMARY_BY_LANGUAGE = {"ru": catalog.GIGAAM_RUSSIAN, "en": catalog.WHISPER_TURBO}
# Whisper знает и остальные языки списка; у части европейских есть модель точнее (`PARAKEET_LANGUAGES`).
PRIMARY_OTHER = catalog.WHISPER_TURBO
REMOTE_TIMEOUT_S = 120.0

# GigaAM-Dev: v4, дообученная на IT-словах. Энкодер и словарь те же, другие только две маленькие части,
# поэтому качаем их одни (7 МБ), а остальное берём из v4. Замер — docs/bench.md, «GigaAM-Dev».
GIGAAM_DEV = replace(
    catalog.GIGAAM_RUSSIAN, key="gigaam-dev", label="GigaAM-Dev", role="русский с IT-терминами, по желанию",
    repo="Valeriy-P/gigaam-dev-onnx", revision="a7f0ae4fc7f2d062db156ab7d4e5ba96663f8dfe", download_gb=0.01,
    upstream="GigaAM-Dev — alesha-pro, дообучение GigaAM v4 (Сбер); ONNX-конвертация — Valeriy-P",
    calibrated=None, calibration_note="")
# Файл GigaAM-Dev → имя, под которым его ждёт onnx-asr рядом с файлами v4.
DEV_PARTS = {"decoder.onnx": "v4_rnnt_e2e_decoder.onnx", "joint.onnx": "v4_rnnt_e2e_joint.onnx"}
_developer_terms = False


def set_developer_terms(enabled: bool) -> None:
    """Настройка «IT-термины в русской речи»: диктовка на русском идёт через GigaAM-Dev, если она скачана."""
    global _developer_terms
    _developer_terms = bool(enabled)


def _snapshot(entry: catalog.ModelEntry) -> Path:
    return catalog.hf_cache_dir() / entry.cache_dir / "snapshots" / entry.revision


def dev_ready() -> bool:
    return all((_snapshot(GIGAAM_DEV) / name).is_file() for name in DEV_PARTS)


def _dev_path() -> Path:
    """Папка со ссылками: файлы v4, а декодер и joint — от GigaAM-Dev."""
    base = Path(_local_path(catalog.GIGAAM_RUSSIAN))
    links = {item.name: item for item in base.iterdir() if item.is_file()}
    links.update({target: _snapshot(GIGAAM_DEV) / name for name, target in DEV_PARTS.items()})
    folder = paths.mostik_home() / "models" / GIGAAM_DEV.key
    folder.mkdir(parents=True, exist_ok=True)
    for name, source in links.items():
        tmp = folder / (name + ".link")
        tmp.unlink(missing_ok=True)
        tmp.symlink_to(source.resolve())
        os.replace(tmp, folder / name)
    return folder


def primary_entry(language: str) -> catalog.ModelEntry | None:
    """Основная модель языка; None — языка нет в списке."""
    if language == "ru" and _developer_terms and dev_ready():
        return GIGAAM_DEV
    if language in PRIMARY_BY_LANGUAGE:
        return PRIMARY_BY_LANGUAGE[language]
    if language in catalog.PARAKEET_LANGUAGES:
        return catalog.european_entry()
    return PRIMARY_OTHER if language in languages.SUPPORTED else None


def _slot(language: str) -> str:
    """Место модели в пуле. У языков с одной моделью оно общее: второй `RemoteRecognizer` над тем же
    процессом Whisper перехватил бы ответы первого."""
    entry = primary_entry(language)
    return entry.key if entry is not None else ""


def _slot_entry(slot: str) -> catalog.ModelEntry:
    return GIGAAM_DEV if slot == GIGAAM_DEV.key else catalog.BY_KEY[slot]


class ModelMissing(RuntimeError):
    """Весов нет в кэше Hugging Face. Сам движок не качает: загрузка — по кнопке (`model_store`)."""


def log(text: str) -> None:
    # Со временем: engine.log общий на сутки, и без него не понять, когда что шло.
    crash_report.stderr_line(f"[mostik {time.strftime('%H:%M:%S')}] {text}")


def is_cached(entry: catalog.ModelEntry) -> bool:
    """Есть ли в кэше снапшот закреплённой ревизии (или хоть какой-то)."""
    if not entry.cache_dir:
        return False
    if entry.model == catalog.PARAKEET.model:
        return catalog.parakeet_ready(entry)  # полные веса и int8 — в одном репозитории
    snapshots = catalog.hf_cache_dir() / entry.cache_dir / "snapshots"
    if not snapshots.is_dir():
        return False
    if entry.revision and (snapshots / entry.revision).is_dir():
        return True
    return any(snapshots.iterdir())


def _local_path(entry: catalog.ModelEntry):
    from audio_transcription.weights import fetch

    force_hub_offline()
    if not is_cached(entry):
        raise ModelMissing(f"{entry.label}: модель не установлена ({entry.repo}, ~{entry.download_gb} ГБ) — скачайте в Настройках → Приватность и данные → Дополнительно")
    return fetch(entry).path


class RemoteRecognizer:
    """Основная модель в дочернем процессе (Whisper MLX) с синхронным `recognize`.

    `client` — общий процесс Whisper движка (он же проверяет русский и определяет язык): второй
    экземпляр модели не поднимается. Без него (стенды, тесты) процесс свой.
    """

    PREFIX = "primary:"

    def __init__(self, model: str = "whisper", client: Any = None) -> None:
        from .verifier_worker import VerifierClient

        self._lock = threading.Lock()
        self._results: dict[str, dict] = {}
        self._done = threading.Condition()
        self._counter = 0
        self.shared = client is not None
        if client is not None:
            self.client = client
            client.route(self.PREFIX, self._on_result)
            # Пока основная в пуле, общий процесс не гасят ни простой проверяющей, ни её `stop`.
            client.pin(self.PREFIX)
        else:
            # Выгрузку решает ModelPool.sweep, у самого процесса таймера простоя нет.
            self.client = VerifierClient(idle_s=float("inf"), on_result=self._on_result, model=model)

    def _on_result(self, message: dict) -> None:
        with self._done:
            self._results[str(message.get("window_id"))] = message
            self._done.notify_all()

    def load(self) -> None:
        if not self.client.ensure() or not self.client.wait_ready(REMOTE_TIMEOUT_S):
            raise RuntimeError(f"{self.client.model}: процесс не запустился")
        if self.client.failure:
            raise ModelMissing(f"{self.client.model}: {self.client.failure}")

    def recognize(self, waveform: Any, sample_rate: int = SAMPLE_RATE, hotwords: list[str] | None = None,
                  language: str = "en") -> str:
        import numpy as np

        self.load()
        with self._lock:
            self._counter += 1
            window_id = f"{self.PREFIX}{self._counter}"
        pcm = (np.clip(np.asarray(waveform, dtype=np.float32), -1.0, 1.0) * 32767).astype("<i2").tobytes()
        if not self.client.submit(window_id, "primary", pcm, language, hotwords, urgent=True):
            raise RuntimeError(f"{self.client.model}: окно не отправлено")
        deadline = time.monotonic() + REMOTE_TIMEOUT_S
        with self._done:
            while window_id not in self._results:
                left = deadline - time.monotonic()
                if left <= 0 or not self.client.running():
                    raise RuntimeError(f"{self.client.model}: нет ответа на окно")
                self._done.wait(min(left, 0.5))
            message = self._results.pop(window_id)
        if message.get("error"):
            raise RuntimeError(f"{self.client.model}: {message['error']}")
        return str(message.get("text") or "")

    def stop(self, *, early: bool = False) -> None:
        if self.shared:
            # Процесс общий: отпускаем, а гасит его простой проверяющей (`VerifierClient.sweep`).
            # `early` — памяти мало: второго срока простоя процессу не даём.
            self.client.unpin(self.PREFIX, restart_idle=not early)
        else:
            self.client.stop()


class ModelPool:
    """Основная модель на язык и VAD; выгрузка по простою через `sweep()`."""

    def __init__(self, idle_s: float = PRIMARY_IDLE_S) -> None:
        self.idle_s = idle_s
        self._lock = threading.RLock()
        self._primary: dict[str, Any] = {}
        self._vad: Any = None
        self._used: dict[str, float] = {}
        self._unused: set[str] = set()  # подняты прогревом, диктовка их ещё не брала
        self._whisper: Any = None

    def share_whisper(self, client: Any) -> None:
        """Процесс Whisper движка (проверяющая русского, определение языка) — он же основная для en."""
        self._whisper = client

    # --- загрузка ---------------------------------------------------------

    def vad(self) -> Any:
        with self._lock:
            if self._vad is None:
                import onnx_asr

                started = time.monotonic()
                self._vad = onnx_asr.load_vad(
                    "silero", _local_path(catalog.SILERO_VAD), providers=["CPUExecutionProvider"]
                )
                log(f"Silero VAD загружен за {time.monotonic() - started:.2f} с")
            self._used["vad"] = time.monotonic()
            return self._vad

    def primary(self, language: str) -> Any:
        entry = primary_entry(language)
        if entry is None:
            raise ValueError(f"Язык {language!r} не поддерживается")
        slot = entry.key
        with self._lock:
            model = self._primary.get(slot)
            if model is None:
                started = time.monotonic()
                if language == "ru":
                    # Переключили «IT-термины»: сначала отпускаем прежнюю русскую модель (около 1 ГБ).
                    for other in (catalog.GIGAAM_RUSSIAN.key, GIGAAM_DEV.key):
                        self._primary.pop(other, None)
                if entry is catalog.WHISPER_TURBO:
                    if not is_cached(entry):
                        raise ModelMissing(f"{entry.label}: модель не установлена ({entry.repo}, ~{entry.download_gb} ГБ) — скачайте в Настройках → Приватность и данные → Дополнительно")
                    model = RemoteRecognizer("whisper", client=self._whisper)
                    model.load()
                else:
                    import onnx_asr

                    model = onnx_asr.load_model(
                        entry.model,
                        _dev_path() if entry is GIGAAM_DEV else _local_path(entry),
                        quantization=entry.quantization,
                        providers=["CPUExecutionProvider"],
                    )
                self._primary[slot] = model
                log(f"{entry.label} загружена за {time.monotonic() - started:.2f} с")
            self._used[slot] = time.monotonic()
            self._unused.discard(slot)
            return model

    @staticmethod
    def silence_safe(language: str) -> bool:
        """Основной модели языка можно дать звук, где VAD не нашёл речи. Whisper на тишине
        дописывает «Thank you.» и фразу подсказки, поэтому для него — нет."""
        return primary_entry(language) is not catalog.WHISPER_TURBO

    def has_primary(self, language: str) -> bool:
        """Основная модель языка уже в памяти: `start` не будет её грузить."""
        with self._lock:
            return _slot(language) in self._primary

    def warmup(self, language: str) -> list[str]:
        """Грузит VAD и основную модель языка, прогоняет секунду тишины."""
        import numpy as np

        self.vad()
        with self._lock:
            slot = _slot(language)
            # Повторный прогрев не делает «ненужной» модель, которой уже диктовали.
            unused = slot not in self._primary or slot in self._unused
            model = self.primary(language)
            if unused:
                self._unused.add(slot)
        model.recognize(np.zeros(SAMPLE_RATE, dtype=np.float32), sample_rate=SAMPLE_RATE)
        return [catalog.SILERO_VAD.label, primary_entry(language).label]

    def close(self) -> None:
        """Останавливает дочерние процессы основных моделей."""
        with self._lock:
            for model in self._primary.values():
                if isinstance(model, RemoteRecognizer):
                    model.stop()

    def loaded(self) -> list[str]:
        with self._lock:
            names = [_slot_entry(slot).label for slot in self._primary]
            if self._vad is not None:
                names.append(catalog.SILERO_VAD.label)
            return names

    # --- работа -----------------------------------------------------------

    def recognize(self, waveform: Any, language: str, hotwords: list[str] | None = None) -> str:
        """Текст окна: float32 16 кГц моно в памяти, без файлов.

        `hotwords` получает только Whisper; CTC/TDT-модели их не принимают.
        """
        model = self.primary(language)
        if len(waveform) < SAMPLE_RATE // 10:
            return ""
        if isinstance(model, RemoteRecognizer):
            # Процесс сам ставит окна в очередь; замок пула не держим, чтобы VAD не ждал.
            return model.recognize(waveform, SAMPLE_RATE, hotwords=hotwords, language=language).strip()
        with self._lock:
            return clean_onnx_text(model.recognize(waveform, sample_rate=SAMPLE_RATE))

    def speech_spans(
        self,
        waveform: Any,
        *,
        max_seconds: float = 20.0,
        min_silence_ms: int = 300,
    ) -> list[tuple[int, int]]:
        """Интервалы речи (в сэмплах от начала `waveform`) по Silero VAD.

        Тихая речь поднимается тем же скользящим усилением, что в transcriber
        (`gain_for_vad`): модели получают звук без изменений.
        """
        import numpy as np

        if len(waveform) < SAMPLE_RATE // 4:
            return []
        vad = self.vad()
        gained = gain_for_vad(np.asarray(waveform, dtype=np.float32))[None, :]
        lengths = np.array([gained.shape[1]], dtype=np.int64)
        with self._lock:
            spans = next(
                vad.segment_batch(
                    gained,
                    lengths,
                    SAMPLE_RATE,
                    threshold=0.5,
                    min_speech_duration_ms=250,
                    max_speech_duration_s=max_seconds,
                    min_silence_duration_ms=min_silence_ms,
                    speech_pad_ms=0,
                )
            )
            return [(int(start), int(end)) for start, end in spans]

    # --- простой ----------------------------------------------------------

    def unload_all(self) -> list[str]:
        """Выгрузить всё сразу (ARCH-5: перед расшифровкой встречи на Mac до 16 ГБ)."""
        return self.sweep(now=time.monotonic() + self.idle_s + 1e9)

    def sweep(self, now: float | None = None, *, release_unused: bool = False) -> list[str]:
        """Выгружает то, чем не пользовались дольше `idle_s`; с `release_unused` — ещё и прогретое заранее,
        но не понадобившееся за `UNUSED_IDLE_S`. Модель, которой диктовали, ждёт обычный срок: её загрузка
        на Mac с 8 ГБ стоит до 5 с ожидания."""
        now = time.monotonic() if now is None else now
        dropped: list[str] = []
        with self._lock:
            for slot in list(self._primary):
                early = release_unused and slot in self._unused
                if now - self._used.get(slot, now) > (min(UNUSED_IDLE_S, self.idle_s) if early else self.idle_s):
                    self._unused.discard(slot)
                    model = self._primary.pop(slot)
                    if isinstance(model, RemoteRecognizer):
                        model.stop(early=early)
                    dropped.append(_slot_entry(slot).label + (" (памяти мало, не понадобилась)" if early else ""))
            if self._vad is not None and not self._primary and now - self._used.get("vad", now) > self.idle_s:
                self._vad = None
                dropped.append(catalog.SILERO_VAD.label)
        if dropped:
            import gc

            gc.collect()
            log("выгружено по простою: " + ", ".join(dropped))
        return dropped


def cached_models() -> dict[str, bool]:
    entries = (catalog.SILERO_VAD, catalog.GIGAAM_RUSSIAN, catalog.parakeet_entry(), catalog.WHISPER_TURBO)
    return {entry.label: is_cached(entry) for entry in entries}
