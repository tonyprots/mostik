"""Модель в отдельном процессе и клиент к ней.

Чаще всего это проверяющая, но процесс не знает своей роли: его модель задаёт
`MOSTIK_WORKER_MODEL` — `whisper` (Whisper Turbo MLX) или `parakeet` (Parakeet TDT v3).
Маршруты как в transcriber: для `ru` основная GigaAM, проверяющая Whisper; для
остальных языков основная Whisper (через этот же процесс, см. `models.RemoteRecognizer`),
у `en` проверяющая Parakeet, у прочих её нет.

Отдельный процесс (§12.3): цикл декодирования Whisper держит GIL и не должен
тормозить протокол и GigaAM. Обмен — строки JSON:

    → {"window_id": "s1:3", "session": "s1", "pcm": "<b64 int16>", "language": "ru",
       "hotwords": [...]}          или "wav": путь вместо "pcm"
    → {"cancel": "s1"}             выбросить ещё не начатые окна сессии
    → {..., "urgent": true}        окно основной модели и определение языка — впереди пачек проверки
    ← {"ready": true, "seconds": 2.1}   или {"ready": false, "error": "..."}
    ← {"window_id": "s1:3", "text": "...", "words": [...], "seconds": 0.4}

Окна не склеиваются: пары основная/проверяющая 1:1 по окнам.
"""
from __future__ import annotations

import base64
import collections
import json
import os
import subprocess
import sys
import threading
import time
from pathlib import Path
from typing import Any, Callable

from . import crash_report, isolation

SAMPLE_RATE = 16_000
VERIFIER_IDLE_S = 180.0
# Одна пачка — до 24 с PCM. Ограничение действует и на задания, уже отправленные
# ребёнку. Ещё два места — основной модели английского и определению языка.
MAX_PENDING_PACKS = 16
READY_TIMEOUT_S = 120.0
STOP_TIMEOUT_S = 3.0
HOTWORDS_LIMIT = 60
HOTWORDS_CHARS = 600


def _log(text: str) -> None:
    crash_report.stderr_line(f"[mostik-verifier] {text}")


# --- дочерний процесс -------------------------------------------------------


WORKER_MODELS = ("whisper", "parakeet")
# Порог повторов, который MLX Whisper использует при выборе следующей попытки.
WHISPER_COMPRESSION_LIMIT = 2.4


class _Parakeet:
    """Parakeet TDT v3 через onnx_asr с тем же `generate`, что у MLX-Whisper."""

    def __init__(self) -> None:
        import onnx_asr
        from . import paths  # noqa: F401
        from audio_transcription import catalog
        from audio_transcription.backends import clean_onnx_text, force_hub_offline
        from audio_transcription.weights import fetch

        force_hub_offline()
        entry = catalog.parakeet_entry()
        self.clean = clean_onnx_text
        self.model = onnx_asr.load_model(
            entry.model, fetch(entry).path, quantization=entry.quantization, providers=["CPUExecutionProvider"]
        )

    def generate(self, audio: Any, **_: Any) -> Any:
        class Answer:
            text = self.clean(self.model.recognize(audio, sample_rate=SAMPLE_RATE))

        return Answer()


def _load_model(kind: str = "whisper") -> Any:
    if kind == "parakeet":
        return _Parakeet()
    from . import paths  # noqa: F401
    from audio_transcription import catalog
    from audio_transcription.backends import force_hub_offline
    from audio_transcription.weights import fetch
    from mlx_audio.stt import utils

    force_hub_offline()
    # Path, а не str: по строке MLX узнаёт семейство модели из последнего
    # сегмента пути, а у снапшота это хэш коммита.
    return utils.load_model(Path(fetch(catalog.WHISPER_TURBO).path))


def _waveform(request: dict) -> Any:
    import numpy as np

    if request.get("pcm"):
        raw = base64.b64decode(request["pcm"])
        return np.frombuffer(raw, dtype="<i2").astype(np.float32) / 32768.0
    import wave

    with wave.open(str(request["wav"]), "rb") as handle:
        frames = handle.readframes(handle.getnframes())
    return np.frombuffer(frames, dtype="<i2").astype(np.float32) / 32768.0


def _hotwords(words: list[str] | None) -> list[str] | None:
    from .whisper_hint import pick_terms

    return pick_terms(words, limit=HOTWORDS_LIMIT, chars=HOTWORDS_CHARS) or None


def _whisper_repeats(answer: Any) -> bool:
    return any(
        segment.get("compression_ratio", 0.0) > WHISPER_COMPRESSION_LIMIT
        for segment in getattr(answer, "segments", ())
    )


def _transcribe(model: Any, request: dict, *, hint: str = "phrase") -> dict:
    """Окно → текст. `hint="phrase"` (L4): громкость до −0,1 dBFS и подсказка «фраза-образец +
    термины»; `"legacy"` — как до L4, только термины через `hotwords` (для стенда)."""
    audio = _waveform(request)
    started = time.monotonic()
    if len(audio) < SAMPLE_RATE // 5:
        return {"window_id": request["window_id"], "text": "", "words": [], "seconds": 0.0}
    language = request.get("language") or None
    prompt_kwargs: dict[str, Any] = {"hotwords": _hotwords(request.get("hotwords"))}
    if hint == "phrase" and not isinstance(model, _Parakeet):
        from .whisper_hint import build_prompt, peak_normalize

        audio = peak_normalize(audio)
        prompt_kwargs = {"initial_prompt": build_prompt(language, request.get("hotwords"))}
    decode_options = dict(
        language=language,
        word_timestamps=False,
        condition_on_previous_text=False,
        # Без повторов с температурой 0,2…1,0: на коротком окне они
        # замедляли ответ в разы, а проверяющей важен срок.
        temperature=0.0,
        verbose=None,
    )
    answer = model.generate(audio, **decode_options, **prompt_kwargs)
    if language not in (None, "ru") and "initial_prompt" in prompt_kwargs and _whisper_repeats(answer):
        # На коротком окне Whisper может зациклиться на словах подсказки.
        # Повторяем то же аудио без неё один раз, сохраняя остальные окна.
        answer = model.generate(audio, **decode_options)
        if _whisper_repeats(answer):
            answer = None
    text = str(getattr(answer, "text", "") or "").strip()
    if "initial_prompt" in prompt_kwargs:
        from .whisper_hint import is_prompt_echo

        if is_prompt_echo(text, language):
            text = ""  # на тишине Whisper возвращает фразу-образец из подсказки: её никто не говорил
    return {
        "window_id": request["window_id"],
        "text": text,
        "seconds": round(time.monotonic() - started, 3),
    }


def _detect(model: Any, request: dict) -> dict:
    """L5: вероятности языков по первым секундам окна — только у Whisper."""
    import mlx.core as mx
    from mlx_audio.stt.models.whisper.audio import N_FRAMES, log_mel_spectrogram, pad_or_trim

    from .language_detect import DETECT_SECONDS
    from .whisper_hint import peak_normalize

    started = time.monotonic()
    if isinstance(model, _Parakeet):
        return {"window_id": request["window_id"], "language": None, "error": "parakeet не определяет язык"}
    audio = peak_normalize(_waveform(request)[: int(DETECT_SECONDS * SAMPLE_RATE)])
    mel = log_mel_spectrogram(mx.array(audio), n_mels=model.dims.n_mels)
    segment = pad_or_trim(mel, N_FRAMES, axis=-2).astype(model.dtype)
    _, probs = model.detect_language(segment)
    allowed = [str(code) for code in request.get("detect") or []]
    picked = {code: round(float(probs.get(code, 0.0)), 4) for code in allowed} if allowed else {}
    return {"window_id": request["window_id"], "probs": picked, "seconds": round(time.monotonic() - started, 3)}


def enqueue(queue: "collections.deque[dict]", request: dict) -> None:
    """Срочное (окно основной модели, определение языка) — впереди пачек проверки, но после
    других срочных: человек ждёт текст, а проверка успеет."""
    if not request.get("urgent"):
        queue.append(request)
        return
    at = 0
    while at < len(queue) and queue[at].get("urgent"):
        at += 1
    queue.insert(at, request)


def worker_main() -> int:
    """Цикл процесса проверяющей: читатель stdin в потоке, декодер в главном."""
    try:
        os.nice(5)
    except OSError:
        pass
    out_lock = threading.Lock()

    def send(payload: dict) -> None:
        with out_lock:
            sys.stdout.write(json.dumps(payload, ensure_ascii=False) + "\n")
            sys.stdout.flush()

    started = time.monotonic()
    kind = os.environ.get("MOSTIK_WORKER_MODEL", "whisper")
    try:
        model = _load_model(kind)
    except Exception as error:  # noqa: BLE001 — нет MLX или весов: проверка выключена
        send({"ready": False, "error": f"{type(error).__name__}: {error}"})
        return 0
    send({"ready": True, "seconds": round(time.monotonic() - started, 2)})

    queue: collections.deque[dict] = collections.deque()
    ready = threading.Condition()
    closed = threading.Event()

    def reader() -> None:
        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            try:
                request = json.loads(line)
            except ValueError:
                continue
            with ready:
                if "cancel" in request:
                    session = request["cancel"]
                    kept = [item for item in queue if item.get("session") != session]
                    queue.clear()
                    queue.extend(kept)
                elif request.get("shutdown"):
                    break
                else:
                    enqueue(queue, request)
                ready.notify()
        closed.set()
        with ready:
            ready.notify()

    threading.Thread(target=reader, name="verifier-stdin", daemon=True).start()
    while True:
        with ready:
            while not queue and not closed.is_set():
                ready.wait()
            if not queue:
                return 0
            request = queue.popleft()
        try:
            send(_detect(model, request) if request.get("detect") else _transcribe(model, request))
        except Exception as error:  # noqa: BLE001 — одно окно не роняет процесс
            send({"window_id": request.get("window_id"), "text": None, "error": str(error)})


# --- клиент в процессе движка ------------------------------------------------


class VerifierClient:
    """Держит дочерний процесс модели и раздаёт ответы по окнам.

    Процесс поднимается при первой нужде и гасится после 3 минут простоя
    (`sweep`) — это и есть выгрузка модели: память MLX уходит вместе с ним.

    Один процесс Whisper служит трём ролям: проверяющая русского, определение языка и основная
    модель английского (`models.RemoteRecognizer`). Ответы основной идут своему получателю по
    префиксу `window_id` (`route`); пока она загружена в пуле, процесс закреплён (`pin`) —
    ни простой, ни `VerifierRouter.stop` его не гасят.
    """

    def __init__(
        self,
        idle_s: float = VERIFIER_IDLE_S,
        python: str | None = None,
        on_result: Callable[[dict], None] | None = None,
        model: str = "whisper",
    ) -> None:
        if model not in WORKER_MODELS:
            raise ValueError(f"модель процесса: {model!r}")
        self.model = model
        self.idle_s = idle_s
        self.python = python or sys.executable
        self.on_result = on_result
        self._lock = threading.RLock()
        self._writable = threading.Condition(self._lock)
        self._outbox: collections.deque[dict] = collections.deque()
        self._process: subprocess.Popen | None = None
        self._ready = threading.Event()
        self._ready_at: float | None = None
        self._failed: str | None = None
        self._pending: set[str] = set()
        self._routes: dict[str, Callable[[dict], None]] = {}
        self._pins: set[str] = set()
        self._used = time.monotonic()
        self.enabled = True
        # Цена одного вызова (с), скользящее среднее по ответам: прогноз «успеет ли» на stop.
        self.call_ema_s: float | None = None

    @property
    def available(self) -> bool:
        return self.enabled and self._failed is None

    @property
    def failure(self) -> str | None:
        return self._failed

    def route(self, prefix: str, callback: Callable[[dict], None]) -> None:
        """Ответы на окна с `window_id`, начинающимся с `prefix`, — этому получателю, а не `on_result`."""
        self._routes[prefix] = callback

    def pin(self, owner: str) -> None:
        with self._lock:
            self._pins.add(owner)

    def unpin(self, owner: str, *, restart_idle: bool = True) -> None:
        """`restart_idle=False` — простой идёт с последнего окна: давно стоящий процесс уйдёт ближайшей уборкой."""
        with self._lock:
            self._pins.discard(owner)
            if restart_idle:
                self._used = time.monotonic()

    @property
    def pinned(self) -> bool:
        with self._lock:
            return bool(self._pins)

    def status(self) -> tuple[str, float | None]:
        """(`loading` — процесс поднят, модель ещё грузится | `ready` | `dead` — процесса нет или
        он не смог; когда стал готов, monotonic)."""
        with self._lock:
            alive = self._process is not None and self._process.poll() is None
        if not alive or self._failed is not None:
            return "dead", None
        return ("ready", self._ready_at) if self._ready.is_set() else ("loading", None)

    def ensure(self) -> bool:
        """Запускает процесс, если его нет. Не ждёт загрузки модели."""
        if not self.available:
            return False
        with self._lock:
            if self._process is not None and self._process.poll() is None:
                return True
            engine_dir = str(Path(__file__).resolve().parent.parent)
            env = isolation.child_env()  # П10 С1: без PYTHON*, DYLD_*, LD_*
            env.setdefault("HF_HUB_OFFLINE", "1")
            env["MOSTIK_WORKER_MODEL"] = self.model
            self._ready.set()  # разбудить ожидающих прежнего процесса
            self._ready = threading.Event()
            self._ready_at = None
            self._pending.clear()
            self._outbox.clear()
            self._process = subprocess.Popen(
                isolation.module_command(self.python, "mostik_engine.verifier_worker", engine_dir),
                stdin=subprocess.PIPE,
                stdout=subprocess.PIPE,
                stderr=None,  # stderr ребёнка — в stderr движка, то есть в лог
                text=True,
                bufsize=1,
                env=env,
                cwd=engine_dir,
            )
            self._used = time.monotonic()
            threading.Thread(
                target=self._read, args=(self._process,), name="verifier-reader", daemon=True
            ).start()
            threading.Thread(
                target=self._write_loop, args=(self._process,), name="verifier-writer", daemon=True
            ).start()
            _log(f"запущен процесс {self.model}, pid {self._process.pid}")
            return True

    def wait_ready(self, timeout: float) -> bool:
        with self._lock:
            process, ready = self._process, self._ready
        if process is None or not ready.wait(timeout):
            return False
        with self._lock:
            return bool(self._failed) or (self._process is process and self._ready_at is not None)

    def _read(self, process: subprocess.Popen) -> None:
        assert process.stdout is not None
        for line in process.stdout:
            try:
                message = json.loads(line)
            except ValueError:
                continue
            if "ready" in message:
                with self._writable:
                    if self._process is not process:
                        continue
                    if message["ready"]:
                        _log(f"{self.model} загружен за {message.get('seconds')} с")
                        self._ready_at = time.monotonic()
                    else:
                        self._failed = str(message.get("error") or "unknown")
                        _log(f"{self.model} недоступен: {self._failed}")
                    self._ready.set()
                    self._writable.notify_all()
                continue
            with self._lock:
                if self._process is not process:
                    continue
                self._pending.discard(str(message.get("window_id")))
                self._used = time.monotonic()
                self._learn_cost(message)
            self._deliver(message)
        lost = []
        with self._lock:
            if self._process is process:
                self._process = None
                lost = list(self._pending)
                self._pending.clear()
                self._outbox.clear()
                self._ready.set()
                self._writable.notify_all()
        for window_id in lost:
            self._deliver({"window_id": window_id, "error": "процесс модели завершился"})

    def _deliver(self, message: dict) -> None:
        window_id = str(message.get("window_id"))
        target = next((callback for prefix, callback in self._routes.items() if window_id.startswith(prefix)),
                      self.on_result)
        if target:
            target(message)

    def _learn_cost(self, message: dict) -> None:
        window_id = str(message.get("window_id", ""))
        if window_id.endswith(":detect") or any(window_id.startswith(prefix) for prefix in self._routes):
            return  # определение языка и окно основной модели — другие вызовы, другая цена
        try:
            seconds = float(message.get("seconds") or 0.0)
        except (TypeError, ValueError):
            return
        if seconds <= 0:
            return
        self.call_ema_s = seconds if self.call_ema_s is None else 0.7 * self.call_ema_s + 0.3 * seconds

    def submit(
        self,
        window_id: str,
        session: str,
        pcm16: bytes,
        language: str,
        hotwords: list[str] | None = None,
        *,
        urgent: bool = False,
    ) -> bool:
        if not self.ensure():
            return False
        request = {
            "window_id": window_id,
            "session": session,
            "pcm": base64.b64encode(pcm16).decode("ascii"),
            "language": language,
            "hotwords": hotwords or [],
            **({"urgent": True} if urgent else {}),
        }
        return self._write(request, window_id)

    def submit_detect(self, window_id: str, session: str, pcm16: bytes, languages: list[str]) -> bool:
        """L5: определить язык окна среди `languages`; ответ придёт в `on_result` с `probs`."""
        if not self.ensure():
            return False
        request = {
            "window_id": window_id,
            "session": session,
            "pcm": base64.b64encode(pcm16).decode("ascii"),
            "detect": list(languages),
            "urgent": True,  # первое окно ждёт язык: не в хвост очереди пачек
        }
        return self._write(request, window_id)

    def cancel(self, session: str) -> None:
        with self._writable:
            # Воркер выбрасывает очередь сессии молча, ответов на эти окна не будет: без чистки
            # они висели в `_pending` вечно, и `sweep` больше не выгружал модель.
            prefix = f"{session}:"
            queued = {item["window_id"] for item in self._outbox if item.get("session") == session}
            sent = any(wid.startswith(prefix) and wid not in queued for wid in self._pending)
            self._outbox = collections.deque(item for item in self._outbox if item.get("session") != session)
            if sent and self._process is not None:
                self._outbox.appendleft({"cancel": session})
            self._pending = {window_id for window_id in self._pending if not window_id.startswith(prefix)}
            self._writable.notify_all()

    def _write(self, payload: dict, window_id: str) -> bool:
        with self._writable:
            process = self._process
            limit = MAX_PENDING_PACKS + (2 if payload.get("urgent") else 0)
            if process is None or process.stdin is None or len(self._pending) >= limit:
                return False
            # Отмена предыдущего набора окон должна уйти раньше новых окон той же сессии.
            # Срочные окна обгоняют проверку уже в очереди ребёнка.
            self._outbox.append(payload)
            self._pending.add(window_id)
            self._used = time.monotonic()
            self._writable.notify_all()
            return True

    def _write_loop(self, process: subprocess.Popen) -> None:
        assert process.stdin is not None
        deadline = time.monotonic() + READY_TIMEOUT_S
        try:
            while True:
                with self._writable:
                    if self._process is not process or self._failed:
                        return
                    if not self._ready.is_set():
                        left = deadline - time.monotonic()
                        if left <= 0:
                            _log(f"{self.model}: превышен срок загрузки модели")
                            process.kill()
                            return
                        self._writable.wait(left)
                        continue
                    if not self._outbox:
                        self._writable.wait()
                        continue
                    payload = self._outbox.popleft()
                # Медленный загрузчик, декодер или заполненный pipe не удерживает замок
                # клиента: ASR, статус и отмена всегда обслуживаются отдельно.
                process.stdin.write(json.dumps(payload, ensure_ascii=False) + "\n")
                process.stdin.flush()
        except (BrokenPipeError, OSError, ValueError):
            if process.poll() is None:
                process.kill()
        finally:
            try:
                process.stdin.close()
            except (OSError, ValueError):
                pass

    def busy(self) -> bool:
        with self._lock:
            return bool(self._pending)

    def stop(self) -> None:
        """Выгрузка: процесс завершается, память MLX освобождается."""
        with self._writable:
            process, self._process = self._process, None
            self._pending.clear()
            self._outbox.clear()
            self._ready.set()
            self._writable.notify_all()
        if process is None:
            return
        try:
            # stdin закрывает writer: close из этого потока сам мог бы ждать чужой write.
            process.wait(timeout=STOP_TIMEOUT_S)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=STOP_TIMEOUT_S)
        _log(f"процесс {self.model} остановлен")

    def sweep(self, now: float | None = None) -> bool:
        now = time.monotonic() if now is None else now
        with self._lock:
            idle = (self._process is not None and not self._pending and not self._pins
                    and now - self._used > self.idle_s)
        if idle:
            self.stop()
        return idle

    def running(self) -> bool:
        with self._lock:
            return self._process is not None and self._process.poll() is None


# Проверяющая по языку: для ru — Whisper, для en — Parakeet (как в transcriber).
VERIFIER_MODEL_BY_LANGUAGE = {"ru": "whisper", "en": "parakeet"}


class VerifierRouter:
    """Проверяющие по языкам; процесс каждой поднимается при первой нужде."""

    def __init__(self, on_result: Callable[[dict], None] | None = None) -> None:
        self.clients = {
            language: VerifierClient(on_result=on_result, model=model)
            for language, model in VERIFIER_MODEL_BY_LANGUAGE.items()
        }

    def for_language(self, language: str) -> VerifierClient:
        return self.clients[language]

    @property
    def available(self) -> bool:
        return any(client.available for client in self.clients.values())

    def ensure(self, language: str = "ru") -> bool:
        return self.for_language(language).ensure()

    def running(self) -> bool:
        return any(client.running() for client in self.clients.values())

    def stop(self, *, force: bool = False) -> None:
        """Гасит проверяющих. Процесс, который держит и основная модель пула (`pin`), остаётся:
        иначе окно английской диктовки осталось бы без ответа. `force` — выход из движка."""
        for client in self.clients.values():
            if force or not client.pinned:
                client.stop()

    def sweep(self, now: float | None = None) -> bool:
        return any([client.sweep(now) for client in self.clients.values()])


if __name__ == "__main__":
    sys.exit(worker_main())
