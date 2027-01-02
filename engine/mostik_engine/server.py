"""Цикл протокола движка (§2): строки JSON в stdin → ответы и события в stdout.

stdout — контракт: в него пишет только `emit`. Всё прочее, включая печать
библиотек на уровне C, уходит в stderr: файловый дескриптор 1 подменяется
дескриптором 2 ещё до загрузки моделей.

Потоки:
- главный — читает stdin и разбирает команды, никогда не распознаёт сам;
- рабочий — одна очередь с приоритетом: всё, что трогает модели (окна сессий,
  `stop`, `warmup`, `transcribe_file` кусками), строго по одному;
- встречи — своя очередь; встреча ждёт, пока нет диктовки, и перед запуском
  выгружает проверяющую (§12.12);
- уборка — раз в 15 с выгружает простаивающие модели.
"""
from __future__ import annotations

import base64
import binascii
import itertools
import json
import os
import platform
import queue
import sys
import threading
import time
import uuid
import wave
from pathlib import Path
from typing import Any, Callable, TextIO

from . import crash_report
from . import __version__
from . import calendar_terms
from . import courier as courier_process
from . import engine_protocol
from . import languages
from . import meeting_cancel
from . import memory_policy
from . import model_store
from . import network_ban
from . import polish as polish_mod
from . import privacy
from . import sources as sources_mod
from . import speech_rules
from . import style_packs
from .doubts import DEFAULT_LIMIT, TermIndex, rejected_keys, spot
from .models import ModelMissing, ModelPool, cached_models, dev_ready, log, set_developer_terms
from .personal_glossary import PersonalGlossary
from .power import PowerState
from .project_glossary import ProjectGlossaries, build as build_project_glossary
from .session import SAMPLE_RATE, Session
from .verifier_worker import VerifierRouter

PRIORITY_SESSION = 0
PRIORITY_BACKGROUND = 1
FILE_SLICE_S = 10.0
FRAME_S = 0.1
SWEEP_EVERY_S = 15.0
# Локальная LLM поднимается после моделей речи, а не вместе с ними, но ждёт их не дольше этого.
LLM_AFTER_SPEECH_CAP_S = 60.0
DEFAULT_FILE_WAIT_MS = 120_000


def diarization_status() -> dict:
    """Для «Проверки»: разделит ли этот Mac встречу по голосам (`fluidaudiocli` и модели FluidAudio)."""
    try:
        from .meeting import diarization_problem

        problem = diarization_problem()
    except Exception as error:  # noqa: BLE001
        problem = f"{type(error).__name__}: {error}"
    return {"available": problem is None, "detail": problem or ""}


class EngineError(Exception):
    def __init__(self, code: str, message: str) -> None:
        super().__init__(message)
        self.code = code


def protect_stdout() -> TextIO:
    """Свой дескриптор для протокола; fd 1 отныне — stderr."""
    sys.stdout.flush()
    real = os.dup(1)
    os.dup2(2, 1)
    sys.stdout = sys.stderr
    return os.fdopen(real, "w", encoding="utf-8", buffering=1)


def parse_command(line: str) -> dict:
    """Строка stdin → команда. Ошибка формата — EngineError('internal')."""
    try:
        payload = json.loads(line)
    except ValueError as error:
        raise EngineError("internal", f"не JSON: {error}") from error
    if not isinstance(payload, dict):
        raise EngineError("internal", "команда должна быть объектом JSON")
    if not isinstance(payload.get("cmd"), str):
        raise EngineError("internal", "нет поля cmd")
    return payload


def decode_pcm(text: Any) -> bytes:
    if not isinstance(text, str):
        raise EngineError("bad_audio", "pcm должен быть строкой base64")
    try:
        raw = base64.b64decode(text, validate=True)
    except (binascii.Error, ValueError) as error:
        raise EngineError("bad_audio", f"pcm не base64: {error}") from error
    if len(raw) % 2:
        raise EngineError("bad_audio", "pcm int16: нечётное число байт")
    return raw


def read_wav_pcm16(path: str | Path) -> bytes:
    """WAV → int16 LE 16 кГц моно; чужой формат приводится numpy."""
    try:
        with wave.open(str(path), "rb") as handle:
            channels = handle.getnchannels()
            width = handle.getsampwidth()
            rate = handle.getframerate()
            frames = handle.readframes(handle.getnframes())
    except (OSError, EOFError, wave.Error) as error:
        raise EngineError("bad_audio", f"не читается WAV {path}: {error}") from error
    if width * channels <= 0 or len(frames) % (width * channels):
        raise EngineError("bad_audio", "последний кадр WAV неполный")
    if width == 2 and channels == 1 and rate == SAMPLE_RATE:
        return frames
    import numpy as np

    if width == 2:
        data = np.frombuffer(frames, dtype="<i2").astype(np.float32) / 32768.0
    elif width == 4:
        data = np.frombuffer(frames, dtype="<i4").astype(np.float32) / 2**31
    elif width == 1:
        data = (np.frombuffer(frames, dtype=np.uint8).astype(np.float32) - 128) / 128.0
    else:
        raise EngineError("bad_audio", f"неподдерживаемая разрядность WAV: {width * 8} бит")
    if channels > 1:
        data = data.reshape(-1, channels).mean(axis=1)
    if rate != SAMPLE_RATE and len(data):
        target = int(round(len(data) * SAMPLE_RATE / rate))
        data = np.interp(
            np.linspace(0, len(data) - 1, target), np.arange(len(data)), data
        ).astype(np.float32)
    return (np.clip(data, -1.0, 1.0) * 32767).astype("<i2").tobytes()


class Engine:
    def __init__(
        self,
        out: TextIO | None = None,
        *,
        pool: Any = None,
        verifier: Any = None,
        personal: PersonalGlossary | None = None,
        polishers: dict[str, Any] | None = None,
        settings_wait: float = 0.0,
        ram_bytes: int | None | bool = False,
    ) -> None:
        self.out = out or sys.stdout
        # Бэкенды полировщика (D3, G7): `claude`, `mlx`; тесты подставляют свои.
        self.polishers = polish_mod.default_backends() if polishers is None else polishers
        self._out_lock = threading.Lock()
        self.pool = pool or ModelPool()
        self.verifier = verifier or VerifierRouter(on_result=self._on_verifier)
        # Один процесс Whisper на все роли: основная для en берёт тот, что проверяет ru и определяет язык.
        share = getattr(self.pool, "share_whisper", None)
        shared = self._whisper_client()
        if share is not None and shared is not None and hasattr(shared, "route"):
            share(shared)
        self.personal = personal or PersonalGlossary()
        self.projects = ProjectGlossaries()
        self.power = PowerState()
        self.sessions: dict[str, Session] = {}
        self._sessions_lock = threading.Lock()
        self._live: dict[str, Session] = {}  # включая остановленные, ждущие проверяющую
        self._polishing: dict[str, tuple[Session, polish_mod.CancelToken]] = {}
        # Для полосы в плашке (`Session.eta_ms`): скорость основной модели по языкам и сколько
        # обычно идёт причёсывание — с прошлых диктовок.
        self._asr_rates: dict[str, float] = {}
        self._polish_ms: dict[tuple[str, str], float] = {}
        self._terms: dict[tuple, tuple[TermIndex, list[str]]] = {}
        # «Скрыть термин» во вкладке «Словарь»: найденный термин не идёт в подсказку распознаванию.
        self.hidden_terms: frozenset[str] = frozenset()
        self._jobs: queue.PriorityQueue = queue.PriorityQueue()
        self._seq = itertools.count()
        self._busy = threading.Event()
        self._meetings: queue.Queue = queue.Queue()
        self.meeting_running = threading.Event()
        self._stopping = threading.Event()
        self._llm_warming: set[str] = set()  # бэкенды LLM, чей прогрев ждёт моделей речи
        self._llm_warming_lock = threading.Lock()
        # ARCH-3: снимок настроек из первого `hello`. Полоса встреч ждёт его до `settings_wait` секунд
        # (в движке — `engine_protocol.SETTINGS_WAIT_S`, в тестах 0: команды шлют без рукопожатия).
        self.voice_memory = False
        # ASR-5: отпечаток голоса владельца из его диктовок — только если включён в Настройках.
        self.owner_voice = False
        self._settings_ready = threading.Event()
        self._settings_wait = settings_wait
        # ARCH-4, ARCH-5: объём памяти решает, выгружать ли пул диктовки и можно ли проверяющую рядом
        # со встречей. `False` — узнать у системы; тесты подставляют число или None.
        self.ram_bytes = memory_policy.total_ram_bytes() if ram_bytes is False else ram_bytes
        # ARCH-4: отмена расшифровки встречи. Текущая — токен и папка; ждущие в очереди — по номеру заявки
        # (`seq` → папка и id команды): отмена ждущей сразу пишет манифест и шлёт `error`, а полоса молча
        # пропускает отменённую заявку. Повтор той же папки — новая заявка, прежняя отмена её не трогает.
        self._meeting_lock = threading.Lock()
        self._meeting_token: meeting_cancel.CancelToken | None = None
        self._meeting_out: str | None = None
        self._meeting_seq = itertools.count(1)
        self._meeting_queued: dict[int, tuple[str, Any]] = {}
        self._meeting_skip: set[int] = set()
        threading.Thread(target=self._worker, name="mostik-worker", daemon=True).start()
        threading.Thread(target=self._meeting_lane, name="mostik-meetings", daemon=True).start()
        threading.Thread(target=self._sweeper, name="mostik-sweeper", daemon=True).start()

    # --- вывод ------------------------------------------------------------

    def emit(self, payload: dict) -> None:
        line = json.dumps(payload, ensure_ascii=False)
        with self._out_lock:
            self.out.write(line + "\n")
            self.out.flush()

    def reply(self, command_id: Any, **fields: Any) -> None:
        self.emit({"id": command_id, "ok": True, **fields})

    def error(self, code: str, message: str, *, command_id: Any = None, session: str | None = None) -> None:
        payload: dict[str, Any] = {"event": "error", "ok": False, "code": code, "message": message}
        if command_id is not None:
            payload["id"] = command_id
        if session is not None:
            payload["session"] = session
        self.emit(payload)

    # --- очереди ----------------------------------------------------------

    def submit(self, priority: int, job: Callable[[], None]) -> None:
        self._jobs.put((priority, next(self._seq), job))

    def _worker(self) -> None:
        while True:
            _, _, job = self._jobs.get()
            self._busy.set()
            try:
                job()
            except Exception:  # noqa: BLE001 — задача сама сообщает об ошибке
                log("сбой задачи:\n" + crash_report.safe_traceback())
            finally:
                del job  # пустая очередь не удерживает звук последнего завершённого задания
                if self._jobs.empty():
                    self._busy.clear()

    def idle(self) -> bool:
        with self._sessions_lock:
            active = bool(self._live)
        return not active and not self._busy.is_set() and self._jobs.empty()

    def _sweeper(self) -> None:
        while not self._stopping.wait(SWEEP_EVERY_S):
            if not self.idle():
                continue
            try:
                self.pool.sweep(release_unused=memory_policy.release_unused_early(self.ram_bytes))
                self.verifier.sweep()
                for backend in self.polishers.values():  # локальная LLM выгружается по простою
                    sweep = getattr(backend, "sweep", None)
                    if sweep:
                        sweep()
            except Exception:  # noqa: BLE001 — один сбой уборки не выключает выгрузку моделей навсегда
                log("сбой уборки моделей:\n" + crash_report.safe_traceback())

    # --- проверяющая ------------------------------------------------------

    def _verifier_for(self, language: str) -> Any:
        """Своя проверяющая у русского и английского (подставленный в тестах клиент — общий);
        у остальных языков её нет: на них вторую модель не мерили."""
        if not languages.ruled(language):
            return None
        router = getattr(self.verifier, "for_language", None)
        return router(language) if router else self.verifier

    def verifier_allowed(self, language: str | None = None) -> bool:
        verifier = self._verifier_for(language) if language else self.verifier
        return (verifier is not None and self.power.verifier_enabled and not self.meeting_blocks_verifier()
                and verifier.available)

    def meeting_blocks_verifier(self) -> bool:
        """Идёт расшифровка встречи, а памяти на проверяющую рядом с transcriber нет (ARCH-4)."""
        return self.meeting_running.is_set() and not memory_policy.verifier_during_meeting(self.ram_bytes)

    def _on_verifier(self, message: dict) -> None:
        session_id = str(message.get("window_id", "")).rsplit(":", 1)[0]
        with self._sessions_lock:
            session = self._live.get(session_id)
        if session is not None:
            session.on_verifier(message)

    # --- словари ----------------------------------------------------------

    def _terms_for(
        self, project: str | None, language: str, folders: list[str] | None = None
    ) -> tuple[TermIndex, list[str]]:
        """Словарь сессии = проект + папки документов + календарь + личный.

        Ключ кэша учитывает всё, что меняет набор: папки, время записи
        календаря и личного словаря, размер и голову каждого списка.
        """
        folders = list(folders or [])
        try:
            mtime = self.personal.path.stat().st_mtime
        except OSError:
            mtime = 0.0
        project_terms, doc_terms, calendar = sources_mod.session_terms(self.projects, project, folders)
        hidden = self.hidden_terms
        if hidden:
            project_terms = [term for term in project_terms if term not in hidden]
            doc_terms = [term for term in doc_terms if term not in hidden]
            calendar = [term for term in calendar if term not in hidden]
        key = (
            project, tuple(folders), language, mtime, calendar_terms.mtime(), hidden,
            len(project_terms), tuple(project_terms[:5]),
            len(doc_terms), tuple(doc_terms[:5]),
            len(calendar), tuple(calendar[:5]),
        )
        cached = self._terms.get(key)
        if cached is None:
            index = TermIndex([*project_terms, *doc_terms, *calendar], self.personal.trusted(language))
            hotwords: list[str] = []
            for term in [*project_terms[:30], *calendar[:15], *doc_terms[:15],
                         *self.personal.hotwords(language, limit=30)]:
                if term not in hotwords:
                    hotwords.append(term)
            cached = (index, hotwords)
            self._terms = {key: cached}
        return cached

    def _new_session(self, session_id: str, payload: dict, verify: bool) -> Session:
        language = languages.normalize(payload.get("language") or "ru")
        if language is None:
            raise EngineError("internal", f"язык {payload.get('language')!r} не поддерживается")
        session = Session(
            session_id,
            language,
            pool=self.pool,
            verifier=self._verifier_for(language),
            verify=verify and self.verifier_allowed(language),
            personal=[],
            emit=self.emit,
            limit=int(payload.get("doubts_limit") or DEFAULT_LIMIT),
        )
        session.polish = self._polish_config(payload)
        session.asr_rate = self._asr_rates.get(language)
        if session.polish and not session.polish.get("late"):  # позднее причёсывание вставки не ждёт
            session.polish_hint_ms = self._polish_ms.get((session.polish["backend"], session.polish["style"]))
        # Правила речи (P3, V4) и контекст из приложения (P1, команда `context`).
        session.rules = speech_rules.parse_rules(payload.get("rules"))
        session.polish_context = polish_mod.clean_context(payload.get("context"))
        self._setup_language_detection(session, payload, verify)
        try:
            for llm in self.polishers.values():  # фоновая генерация ждёт конца диктовки
                hold = getattr(llm, "hold", None)
                if hold:
                    session.llm_releases.append(hold(session_id))
            self._open_polish_stream(session)
        except Exception:
            session.cancel()
            raise
        return session

    def _open_polish_stream(self, session: Session) -> None:
        """Поток причёсывания под текущий язык сессии. Язык сменился (автоопределение) — прежний
        поток закрывается: его системный промпт (язык, перевод или нет) собран под стартовый язык."""
        self._close_polish_stream(session)
        session.polish_stream = None
        backend = self.polishers.get(session.polish["backend"]) if session.polish else None
        if getattr(backend, "streaming", False) or getattr(backend, "prespawn", False):
            # MLX: инструкция уходит модели сразу, окна — по ходу речи (D3). claude -p: процесс
            # поднимается сейчас, текст — одним сообщением на отпускании (шаг 1, п. 6).
            request = self._polish_request(session.polish, "", session.language)
            if getattr(backend, "streaming", False) and self._speech_models_cold(session):
                # Модели речи ещё грузятся: локальную LLM не поднимаем вместе с ними —
                # её прогреет `_prepare`, когда они будут готовы.
                session.polish_stream = backend.open_stream(request, spawn=False)
            else:
                session.polish_stream = backend.open_stream(request)

    @staticmethod
    def _polish_config(payload: dict) -> dict | None:
        """Поле `polish: {backend, style}` команды; `off` или его отсутствие — None."""
        raw = payload.get("polish")
        if raw is None:
            return None
        if not isinstance(raw, dict):
            raise EngineError("internal", "polish должен быть объектом {backend, style}")
        backend = raw.get("backend") or "off"
        style = raw.get("style") or "plain"
        if backend not in polish_mod.BACKENDS:
            raise EngineError("internal", f"polish.backend {backend!r}: ожидается off, claude или mlx")
        if style not in polish_mod.STYLES:
            raise EngineError("internal", f"polish.style {style!r}: ожидается {', '.join(polish_mod.STYLES)}")
        if backend == "off":
            return None
        timeout = raw.get("timeout_s")
        try:
            timeout = float(timeout) if timeout is not None else polish_mod.DEFAULT_TIMEOUT_S
        except (TypeError, ValueError):
            timeout = polish_mod.DEFAULT_TIMEOUT_S
        config = {"backend": backend, "style": style, "timeout_s": max(1.0, min(timeout, 60.0)),
                  # 2026-10-21: «сначала вставить, потом причесать» — `final` уходит сразу без полировки
                  # (`polish.status = pending`), причёсанный текст — следом событием `polished`.
                  "late": bool(raw.get("late"))}
        # P4: пакет стиля из файлов; не найден — обычный стиль, это не ошибка протокола.
        pack_id = raw.get("pack")
        if pack_id:
            pack = style_packs.load(str(pack_id))
            if pack is None:
                log(f"пакет стиля {pack_id!r} не найден — стиль {style}")
            config["pack"] = pack
        # V3: «диктуешь по-русски — вставляется по-английски».
        translate = raw.get("translate")
        if isinstance(translate, str):
            translate = {"to": translate}
        if isinstance(translate, dict) and translate.get("to"):
            target, tone = translate.get("to"), translate.get("tone") or "plain"
            if target not in polish_mod.TRANSLATE_TO or tone not in polish_mod.TONES:
                raise EngineError("internal", f"polish.translate {translate!r}: ожидается to en|ru, tone plain|business|dev")
            config["translate"] = {"to": target, "tone": tone}
        # P6: куски причёсанного текста событиями `polish_partial` (только потоковый бэкенд).
        config["stream"] = bool(raw.get("stream"))
        return config

    @staticmethod
    def _polish_request(config: dict, text: str, language: str, **extra: Any) -> polish_mod.PolishRequest:
        translate = config.get("translate") or {}
        return polish_mod.PolishRequest(
            text, language, config["style"], pack=config.get("pack"),
            translate_to=translate.get("to") if translate.get("to") != language else None,
            tone=translate.get("tone"), **extra)

    # --- автоопределение языка (L5) ----------------------------------------

    def _whisper_client(self) -> Any:
        """Процесс Whisper, который уже держим ради проверки русского; в тестах — подставной."""
        clients = getattr(self.verifier, "clients", None)
        if isinstance(clients, dict):
            return next((c for c in clients.values() if getattr(c, "model", "") == "whisper"), None)
        return self.verifier if hasattr(self.verifier, "submit_detect") else None

    def _speech_clients(self) -> list[Any]:
        """Процессы проверяющих (Whisper, Parakeet); в тестах — подставной клиент."""
        clients = getattr(self.verifier, "clients", None)
        return list(clients.values()) if isinstance(clients, dict) else [self.verifier]

    @staticmethod
    def _client_state(client: Any) -> str:
        """`loading` | `ready` | `dead`; у подставных клиентов без `status` — `ready`."""
        status = getattr(client, "status", None)
        return status()[0] if callable(status) else "ready"

    def _speech_models_cold(self, session: Session) -> bool:
        """Сессии предстоит загрузить модель речи: основную или процесс Whisper/Parakeet."""
        has_primary = getattr(self.pool, "has_primary", None)
        if has_primary is not None and not has_primary(session.language):
            return True
        needed = []
        if getattr(session, "detector", None) is not None:
            needed.append(self._whisper_client())
        if getattr(session, "verifier", None) is not None:
            needed.append(session.verifier)
        return any(client is not None and self._client_state(client) != "ready" for client in needed)

    def _warm_llm_after_speech(self, backend_name: str) -> None:
        """Поднять локальную LLM, когда процессы речи догрузятся (не дольше `LLM_AFTER_SPEECH_CAP_S`).

        Ждёт в своём потоке: рабочий поток в это время распознаёт окна. Повторный вызов, пока
        прежний ждёт, ничего не делает."""
        warm = getattr(self.polishers.get(backend_name), "warm", None)
        if not backend_name or warm is None:
            return
        with self._llm_warming_lock:
            if backend_name in self._llm_warming:
                return
            self._llm_warming.add(backend_name)

        def run() -> None:
            try:
                deadline = time.monotonic() + LLM_AFTER_SPEECH_CAP_S
                while time.monotonic() < deadline and any(
                        self._client_state(client) == "loading" for client in self._speech_clients()):
                    if self._stopping.wait(0.1):
                        return
                if not self._stopping.is_set():
                    warm()
            except Exception:  # noqa: BLE001 — без прогрева LLM поднимется на первом запросе
                log("сбой прогрева LLM:\n" + crash_report.safe_traceback())
            finally:
                with self._llm_warming_lock:
                    self._llm_warming.discard(backend_name)

        threading.Thread(target=run, name="mostik-llm-warm", daemon=True).start()

    def _setup_language_detection(self, session: Session, payload: dict, verify: bool) -> None:
        from .language_detect import allowed_languages

        languages = allowed_languages(payload.get("languages"))
        if len(languages) < 2 or session.language not in languages:
            return
        client = self._whisper_client()
        if client is None or not self.power.verifier_enabled or self.meeting_blocks_verifier():
            return
        session.languages = languages
        session.detector = client.submit_detect
        session.detector_status = getattr(client, "status", None)
        # `verify` — просьба приложения, а не наличие проверяющей у стартового языка: у немецкого её нет,
        # но определившийся вторым английский проверять надо.
        def changed(current: Session) -> None:
            index, hotwords = self._terms_for(getattr(current, "project_root", None), current.language,
                                              getattr(current, "folders", None))
            current.terms, current.hotwords = index, hotwords
            current.personal = self.personal.entries(current.language)
            if verify:
                current.verifier = (self._verifier_for(current.language)
                                    if self.verifier_allowed(current.language) else None)
                if current.verifier is not None:
                    current.verifier.ensure()
            self.pool.primary(current.language)
            if getattr(current, "polish_stream", None) is not None:
                self._open_polish_stream(current)

        session.on_language = changed

    def _prepare(self, session: Session, project: str | None, folders: list[str] | None = None) -> None:
        """В рабочем потоке: словари, модель, проверяющая."""
        prepared = time.monotonic()
        session.project_root, session.folders = project, folders
        index, hotwords = self._terms_for(project, session.language, folders)
        session.terms = index
        session.hotwords = hotwords
        session.personal = self.personal.entries(session.language)
        session.rejected_doubts = rejected_keys(self._learning_store().rejected_doubts())
        # Порядок загрузки после простоя: основная модель и VAD, затем процесс Whisper, затем
        # локальная LLM. Раньше все три стартовали разом, и на 8 ГБ это уводило в своп: GigaAM
        # грузился 23 с вместо 1,5 с, Whisper — 20 с, Gemma — 55 с.
        # Шаг 0: сколько ушло на подготовку и была ли загрузка модели (первая диктовка после простоя).
        has_primary = getattr(self.pool, "has_primary", None)
        cold = has_primary is not None and not has_primary(session.language)
        loading = time.monotonic()
        self.pool.primary(session.language)
        session.model_load_ms = (time.monotonic() - loading) * 1000 if cold else 0.0
        self.pool.vad()
        if session.detector is not None:
            client = self._whisper_client()
            if client is not None:
                client.ensure()
        if session.verifier is not None:
            session.verifier.ensure()
        stream = getattr(session, "polish_stream", None)
        backend = self.polishers.get(session.polish["backend"]) if session.polish else None
        if stream is not None and getattr(backend, "streaming", False) and not getattr(stream, "opened", True):
            # Поток открыт без процесса (модели речи грузились): поднимаем LLM, когда Whisper готов.
            self._warm_llm_after_speech(session.polish["backend"])
        session.prepare_ms = (time.monotonic() - prepared) * 1000

    # --- команды ----------------------------------------------------------

    def handle_line(self, line: str) -> bool:
        """Одна строка stdin. False — пора выходить."""
        line = line.strip()
        if not line:
            return True
        try:
            command = parse_command(line)
        except EngineError as error:
            self.error(error.code, str(error))
            return True
        name = command["cmd"]
        handler = getattr(self, f"cmd_{name}", None)
        command_id = command.get("id")
        if handler is None:
            self.error("internal", f"неизвестная команда {name!r}", command_id=command_id)
            return True
        # Приватность: облачный бэкенд — только с согласием, которое приложение передало в команде.
        refused = privacy.refusal(command)
        if refused:
            log(f"отказ: {refused}")
            self.error("consent_required", refused, command_id=command_id, session=command.get("session"))
            return True
        try:
            return handler(command) is not False
        except EngineError as error:
            self.error(error.code, str(error), command_id=command_id, session=command.get("session"))
        except Exception as error:  # noqa: BLE001
            log(crash_report.safe_traceback())
            self.error("internal", f"{type(error).__name__}: {error}", command_id=command_id,
                       session=command.get("session"))
        return True

    def run(self, stream: TextIO | None = None) -> int:
        stream = stream or sys.stdin
        for line in stream:
            if not self.handle_line(line):
                break
        self._stopping.set()
        polish_mod.kill_all()
        close = getattr(self.pool, "close", None)
        if close:
            close()
        try:
            self.verifier.stop(force=True)  # и общий с основной моделью процесс Whisper
        except TypeError:  # подставной клиент в тестах
            self.verifier.stop()
        return 0

    def cmd_hello(self, command: dict) -> None:
        """Версия и состояние: модели, бэкенды причёсывания, разделение встреч по голосам.

        В своём потоке: статус `claude` — это запуск `claude auth status` (живой замер — секунды,
        срок 10 с), а цикл stdin в это время не читал бы ни `start`, ни `cancel`."""
        command_id = command.get("id")
        warning = engine_protocol.protocol_warning(command.get("protocol"))
        if warning:
            log(f"hello: {warning}")
        if "settings" in command:
            # ARCH-3: снимок настроек применяется здесь, в потоке stdin, — до любой следующей команды,
            # в том числе `meeting` из очереди приложения после перезапуска.
            self.apply_settings(engine_protocol.parse_settings(command.get("settings")))
        if "polish_cli" in command:
            Engine._apply_polish_cli(self, command.get("polish_cli"))
        if command.get("settings_only"):
            # Первая строка после запуска процесса: ответ без опроса бэкендов (он стоит секунды).
            self.reply(command_id, version=__version__, protocol=engine_protocol.PROTOCOL_VERSION)
            return

        def job() -> None:
            self.reply(
                command_id,
                version=__version__,
                protocol=engine_protocol.PROTOCOL_VERSION,
                python=platform.python_version(),
                models=cached_models(),
                verifier_enabled=self.verifier_allowed(),
                polish={name: backend.status() for name, backend in self.polishers.items()},
                home=str(self.personal.path.parent),
                diarization=diarization_status(),
                network_blocked=network_ban.active(),
            )

        threading.Thread(target=crash_report.answered(self, command_id, job), name="mostik-hello", daemon=True).start()

    def _apply_polish_cli(self, choice: Any) -> None:
        cloud = self.polishers.get("claude")
        if hasattr(cloud, "cli"):
            # Выбор из Настроек: Claude, Codex или «сам» — до опроса состояния, чтобы ответ был о нём.
            cloud.cli = choice if choice in cloud.CLIS else "auto"

    def apply_settings(self, settings: dict[str, Any]) -> None:
        """Снимок настроек (ARCH-3): то же, что отдельные команды, одним шагом.

        Отдельные команды (`voices_config`, `hidden_terms`, `power`) остаются для живых изменений.
        """
        if "voice_memory" in settings:
            self._apply_voice_memory(settings["voice_memory"])
        if "owner_voice" in settings:
            self._apply_owner_voice(settings["owner_voice"])
        if "developer_terms" in settings:
            set_developer_terms(settings["developer_terms"])
        if "hidden_terms" in settings:
            self._apply_hidden_terms(settings["hidden_terms"])
        if "power" in settings:
            self._apply_power(settings["power"])
        if "polish_cli" in settings:
            self._apply_polish_cli(settings["polish_cli"])
        self._settings_ready.set()

    def _apply_voice_memory(self, enabled: bool) -> None:
        self.voice_memory = bool(enabled)
        if not self.voice_memory:
            from . import voices

            # Р2 Н7: выключили посреди расшифровки — её отпечатки не пишутся.
            voices.revoke()

    def _apply_owner_voice(self, enabled: bool) -> None:
        """ASR-5: выключение стирает отпечаток владельца сразу, а не «когда-нибудь»."""
        self.owner_voice = bool(enabled)
        if not self.owner_voice:
            from . import owner_voice

            owner_voice.forget()

    def _learn_owner_voice(self, session: Session) -> None:
        """После диктовки: образец голоса владельца, если опция включена и пора (`owner_voice.due`)."""
        if not getattr(self, "owner_voice", False) or session.cancelled:
            return
        from . import owner_voice

        if session.samples < owner_voice.MIN_SPEECH_SECONDS * SAMPLE_RATE or not owner_voice.due():
            return
        pcm = session._pcm(0)
        from . import voices

        since = voices.epoch()  # «Стереть отпечатки» после этой точки — образец не пишется

        def learn() -> None:
            if not getattr(self, "owner_voice", False):
                return  # выключили, пока ждали очереди
            try:
                owner_voice.learn_from_pcm(pcm, sample_rate=SAMPLE_RATE, since=since)
            except Exception as error:  # noqa: BLE001
                log(f"owner voice: {type(error).__name__}")
            if not getattr(self, "owner_voice", False):
                owner_voice.forget()  # выключили во время расчёта — образец не остаётся

        self.submit(PRIORITY_BACKGROUND, learn)

    def _apply_hidden_terms(self, terms: list[str]) -> None:
        self.hidden_terms = frozenset(term.strip() for term in terms if term.strip())
        self._terms = {}

    def _apply_power(self, payload: dict) -> bool:
        self.power = PowerState.from_payload(payload)
        enabled = self.power.verifier_enabled
        if not enabled:
            self.verifier.stop()
        return enabled

    # --- модели по кнопке (П8, пункт 5) -------------------------------------

    def cmd_models(self, command: dict) -> None:
        """Манифест и что из него уже стоит в кэше HF; в сеть не ходит."""
        self.reply(command.get("id"), models=model_store.status(), hub=str(model_store.hub_dir()),
                   downloading=getattr(self, "_downloader", None) is not None)

    def cmd_models_download(self, command: dict) -> None:
        """Качает `keys` в своём потоке: события `models_progress`, в конце ответ на `id`.

        Начинает только приложение по кнопке пользователя; одна загрузка за раз.
        """
        command_id = command.get("id")
        keys = [str(key) for key in command.get("keys") or []]
        if getattr(self, "_downloader", None) is not None:
            self.error("busy", "Загрузка моделей уже идёт.", command_id=command_id)
            return
        if not keys:
            keys = [row["key"] for row in model_store.status() if row["required"] and not row["installed"]]
        base_url = command.get("base_url")
        if base_url is not None and not (isinstance(base_url, str) and base_url.startswith(("https://", "http://"))):
            self.error("internal", f"base_url {base_url!r}: ожидается http(s)-адрес", command_id=command_id)
            return
        courier = network_ban.courier()  # движку сеть закрыта — качает курьер, теми же правилами
        downloader = (courier_process.RemoteDownloader(courier, base_url) if courier
                      else model_store.Downloader(base_url=base_url))
        self._downloader = downloader

        def progress(event: dict) -> None:
            self.emit({"event": "models_progress", **event})

        def run() -> None:
            try:
                installed = downloader.download(keys, progress)
            except model_store.ModelDownloadError as error:
                self.error(f"models_{error.code}", str(error), command_id=command_id)
                return
            except Exception as error:  # noqa: BLE001
                log(crash_report.safe_traceback())
                self.error("internal", f"{type(error).__name__}: {error}", command_id=command_id)
                return
            finally:
                self._downloader = None
            self.reply(command_id, installed=installed, models=model_store.status())

        threading.Thread(target=run, name="mostik-models", daemon=True).start()

    def cmd_models_cancel(self, command: dict) -> None:
        downloader = getattr(self, "_downloader", None)
        if downloader is not None:
            downloader.cancel()
        self.reply(command.get("id"), cancelled=downloader is not None)

    def cmd_warmup(self, command: dict) -> None:
        language = languages.normalize(command.get("language") or "ru") or "ru"
        command_id = command.get("id")
        polish = command.get("polish") if isinstance(command.get("polish"), dict) else {}
        llm = polish.get("backend") or ""

        def job() -> None:
            # Локальная LLM грузится в своём процессе заранее (§4), но после моделей речи:
            # одновременная загрузка всех трёх на 8 ГБ уводила в своп.
            started = time.monotonic()
            try:
                loaded = self.pool.warmup(language)
            except ModelMissing as error:
                self.error("model_missing", str(error), command_id=command_id)
                self._warm_llm_after_speech(llm)
                return
            except Exception as error:  # noqa: BLE001
                self.error("internal", f"{type(error).__name__}: {error}", command_id=command_id)
                self._warm_llm_after_speech(llm)
                return
            verifier = self._verifier_for(language)
            if self.verifier_allowed(language) and command.get("verify", True):
                verifier.ensure()
            self._warm_llm_after_speech(llm)
            self.reply(command_id, loaded=loaded, seconds=round(time.monotonic() - started, 2),
                       verifier=verifier is not None and verifier.running())

        self.submit(PRIORITY_BACKGROUND, job)

    def cmd_start(self, command: dict) -> None:
        session_id = str(command.get("session") or "")
        if not session_id:
            raise EngineError("internal", "нет поля session")
        with self._sessions_lock:
            if session_id in self._polishing or (session_id in self._live and session_id not in self.sessions):
                raise EngineError("internal", "сессия с этим ID уже обрабатывается")
            previous = self.sessions.pop(session_id, None)
            # Новая запись при недосказанной старой: старую приложение
            # потеряло (перезапуск, сбой) — её звук уже никому не нужен.
            stale = list(self.sessions.values())
            self.sessions.clear()
            for old in [previous, *stale]:
                if old is not None and self._live.get(old.id) is old:
                    self._live.pop(old.id)
        for old in [previous, *stale]:
            if old is not None:
                log(f"сессия {old.id} брошена: пришёл start {session_id}")
                old.cancel()
        folders = self._folders(command)
        session = self._new_session(session_id, command, bool(command.get("verify", True)))
        with self._sessions_lock:
            self.sessions[session_id] = session
            self._live[session_id] = session
        project = command.get("project")

        def prepare() -> None:
            try:
                self._prepare(session, project, folders)
            except ModelMissing as error:
                self.error("model_missing", str(error), session=session_id)

        self.submit(PRIORITY_SESSION, prepare)
        self.reply(command.get("id"), verifier=session.verifier is not None)

    def cmd_audio(self, command: dict) -> None:
        session_id = str(command.get("session") or "")
        with self._sessions_lock:
            session = self.sessions.get(session_id)
        if session is None:
            return  # звук после cancel/stop — молча мимо
        session.append(decode_pcm(command.get("pcm")))
        if session.due() and not session.step_queued:
            session.step_queued = True

            def step() -> None:
                session.step_queued = False
                if not session.cancelled:
                    session.step()

            self.submit(PRIORITY_SESSION, step)

    def cmd_stop(self, command: dict) -> None:
        stop_at = time.monotonic()
        session_id = str(command.get("session") or "")
        with self._sessions_lock:
            session = self.sessions.pop(session_id, None)
        if session is None:
            raise EngineError("internal", f"нет сессии {session_id!r}")
        wait_ms = float(command.get("wait_verifier_ms", 500) or 0)
        session.begin_stop(wait_ms)  # шаг, что сейчас в работе, уже сообщает ход распознавания
        self.submit(PRIORITY_SESSION, lambda: self._finish(session, wait_ms, stop_at, command.get("id")))

    def cmd_skip_verifier(self, command: dict) -> None:
        """«Вставить быструю версию»: остановленная сессия перестаёт ждать проверяющую.

        Идёт мимо очереди работ — finish этой сессии как раз занимает её поток.
        """
        session_id = str(command.get("session") or "")
        with self._sessions_lock:
            session = self._live.get(session_id)
            polishing = self._polishing.get(session_id)
        if session is not None:
            session.skip_wait()
        if polishing is not None:  # та же кнопка во время полировки — обрывает её (2026-10-21)
            polishing[1].cancel()

    def _forget_session(self, session: Session) -> bool:
        with self._sessions_lock:
            if self._live.get(session.id) is not session:
                return False
            del self._live[session.id]
            return True

    def _session_failed(self, session: Session, command_id: Any, error: Exception) -> None:
        # Отмена, повтор и ошибка старой задачи конкурируют за тот же объект.
        # Кто уже передал/снял сессию, больше не может публиковать её результат.
        if not self._forget_session(session):
            return
        session.cancel()
        code = "internal"
        if isinstance(error, EngineError):
            code = error.code
        elif isinstance(error, ModelMissing):
            code = "model_missing"
        message = str(error)
        if code == "internal":
            log(crash_report.safe_traceback())
            message = f"{type(error).__name__}: {crash_report.redact(message)}"
            salvaged = self._salvaged_text(session)
            if salvaged:
                self.emit({"event": "final", "session": session.id, "text": salvaged, "raw_text": salvaged,
                           "doubts": [], "corrections": [], "language": session.language, "verifier": "off",
                           "polished": False, "error": message,
                           **({"id": command_id} if command_id is not None else {})})
                return
        self.error(code, message, command_id=command_id, session=session.id)

    def _finish(self, session: Session, wait_ms: float, stop_at: float, command_id: Any,
                audio_timing: tuple[float, float] | None = None) -> None:
        def on_wait(done: int, total: int) -> None:
            self.emit({"event": "progress", "task": "dictation", "session": session.id,
                       "stage": "verify", "done": done, "total": total, **session.eta_fields()})

        try:
            if session.cancelled:
                return
            if audio_timing is None:
                result = session.finish(wait_ms, stop_at, on_wait=on_wait)
            else:
                result = session.finish_text(wait_ms, stop_at, audio_timing, on_wait)
            if session.asr_rate is not None:
                self._asr_rates[session.language] = session.asr_rate
            if session.cancelled:
                return
            self._deliver_result(session, result, stop_at, command_id)
        except Exception as error:
            self._session_failed(session, command_id, error)
            return
        # ASR-5: после доставки текста; сбой отпечатка не должен стать ошибкой уже вставленной диктовки.
        try:
            self._learn_owner_voice(session)
        except Exception as error:  # noqa: BLE001
            log(f"owner voice: {type(error).__name__}")

    def _deliver_result(self, session: Session, result: dict, stop_at: float, command_id: Any) -> None:
        if command_id is not None:
            result["id"] = command_id
        # Спорные места нужны только полировщику: в `final` и в историю они не попадают.
        session.disputes = result.pop("disputes", [])
        rules = getattr(session, "rules", None)
        if rules and result.get("text"):
            # P3, V4: однозначное — по словам, до модели и без неё.
            result["text"], applied = speech_rules.apply(result["text"], session.language, rules)
            if applied:
                result["rules"] = applied
        config = getattr(session, "polish", None)
        if not config or not result.get("text"):
            self._close_polish_stream(session)  # заранее поднятый `claude -p` не ждёт зря (шаг 1, п. 6)
            result["polished"] = False
            if self._forget_session(session):
                self.emit(result)
            return
        # Полировка ждёт сеть до 20 с — не в рабочем потоке: следующая диктовка не стоит в очереди.
        token = polish_mod.CancelToken()

        def polish() -> None:
            try:
                if not session.cancelled:
                    with token.scope():
                        self._polish_and_emit(session, result, config, stop_at)
            finally:
                with self._sessions_lock:
                    if self._polishing.get(session.id) == (session, token):
                        del self._polishing[session.id]

        with self._sessions_lock:
            if self._live.get(session.id) is not session:
                return
            self._polishing[session.id] = (session, token)
            try:
                threading.Thread(target=polish, name=f"mostik-polish-{session.id}", daemon=True).start()
                del self._live[session.id]
            except Exception:
                del self._polishing[session.id]
                raise

    @staticmethod
    def _salvaged_text(session: Session) -> str:
        """Текст окон, распознанных до сбоя `finish`; сам сбой сюда не пробрасывается."""
        try:
            return str(session.live_text() or "").strip()
        except Exception:  # noqa: BLE001
            return ""

    @staticmethod
    def _close_polish_stream(session: Session) -> None:
        stream = getattr(session, "polish_stream", None)
        if stream is not None:
            try:
                stream.cancel()
            except Exception:  # noqa: BLE001
                pass

    def _polish_and_emit(self, session: Session, result: dict, config: dict, stop_at: float) -> None:
        """Стадия «причёсывания» после словаря и отбора сомнений (D3, D4).

        Сомнения уже отобраны по тексту до полировки: пары основная/проверяющая
        живут в нём. Их «услышанное» передаётся полировщику как неприкосновенное,
        чтобы блок сомнений для агента ссылался на слова, которые есть в тексте;
        `in_text` у сомнения говорит, удалось ли это.
        """
        if config.get("late"):
            self._emit_then_polish(session, result, config, stop_at)
            return
        # Плашка: «Причёсываю» и «Вставить сразу» — и у короткой диктовки.
        self.emit({"event": "progress", "task": "dictation", "session": session.id,
                   "stage": "polish", "done": 0, "total": 1,
                   **({"eta_ms": round(session.polish_hint_ms)} if session.polish_hint_ms else {})})
        try:
            result.update(self.polish_result(session, result, config))
        except Exception:  # noqa: BLE001 — сбой стадии не теряет диктовку
            log("сбой полировки:\n" + crash_report.safe_traceback())
            result["polished"] = False
            self._close_polish_stream(session)
        result["timings"]["tail_ms"] = round((time.monotonic() - stop_at) * 1000, 1)
        if not session.cancelled:
            self.emit(result)

    def _emit_then_polish(self, session: Session, result: dict, config: dict, stop_at: float) -> None:
        """Текст до полировки — сразу, приложение его вставляет; причёсанный — событием `polished`,
        приложение заменяет вставку, если поле не трогали (2026-10-21: ждать sonnet 5–10 с на длинной
        диктовке не хотим, а haiku и нарезка теряли смысл)."""
        self._close_polish_stream(session)  # поток не нужен: текст уходит целиком одним вызовом
        session.polish_stream = None
        early = dict(result)
        early["polished"] = False
        early["polish"] = {"backend": config["backend"], "style": config["style"], "status": "pending"}
        early["timings"] = dict(result.get("timings") or {})
        early["timings"]["tail_ms"] = round((time.monotonic() - stop_at) * 1000, 1)
        if session.cancelled:
            return
        self.emit(early)
        try:
            polished = self.polish_result(session, result, config)
        except Exception:  # noqa: BLE001 — сбой стадии не теряет диктовку: текст уже вставлен
            log("сбой полировки:\n" + crash_report.safe_traceback())
            polished = {"text": result.get("text", ""), "polished": False,
                        "polish": {"backend": config["backend"], "style": config["style"], "status": "failed"}}
        if not session.cancelled:
            self.emit({"event": "polished", "session": session.id, "text": polished["text"],
                       "polished": polished["polished"], "polish": polished["polish"],
                       # Решённые по смыслу места полировщик снял — приложение снимет их и в истории.
                       "doubts": polished.get("doubts", result.get("doubts", []))})

    @staticmethod
    def _choices(session: Session, backend: Any, text: str, doubts: list[dict]) -> list[tuple[str, str]]:
        """Спорные места для полировщика, который умеет судить по смыслу (`judges_choices`).

        Место, где сомнение связано со словарём, остаётся человеку: там предлагается написание из словаря,
        а не услышанное слово. Правила речи могли изменить текст, поэтому место ищется заново.
        """
        if not getattr(backend, "judges_choices", False):
            return []
        glossary = [spot(doubt["heard"]) for doubt in doubts if doubt.get("kind") in ("project", "personal")]
        return [(heard, variant) for heard, variant in getattr(session, "disputes", None) or []
                if text.lower().count(heard.lower()) == 1
                and not any(spot(heard) in term or term in spot(heard) for term in glossary)]

    def polish_result(self, session: Session, result: dict, config: dict) -> dict:
        backend = self.polishers.get(config["backend"])
        before = result["text"]
        candidates = [*session.hotwords, *(entry.canonical for entry in session.personal),
                      *(hit.canonical for hit in getattr(session.terms, "exact", {}).values())]
        found = [doubt for doubt in result.get("doubts", []) if doubt.get("heard")]
        choices = self._choices(session, backend, before, found)
        judged = {spot(heard) for heard, _ in choices}
        keep = [doubt["heard"] for doubt in found if spot(doubt["heard"]) not in judged]
        # Режим разработчика (V1): локальной модели — словарь проекта целиком, а не только найденное
        # в тексте: распознавание слышит термины по-русски, и в тексте их ещё нет. В облако (claude)
        # весь словарь проекта не уходит — только термины, которые уже встретились в тексте (приватность).
        cloud_only_in = before if privacy.is_cloud(config["backend"]) else None
        vocabulary = (polish_mod.dev_vocabulary(session.hotwords, only_in=cloud_only_in)
                      if config["style"] == "dev" else [])
        request = self._polish_request(
            config, before, session.language,
            terms=polish_mod.pick_terms(before, candidates), keep=keep, choices=choices, vocabulary=vocabulary,
            context=dict(getattr(session, "polish_context", None) or {}), rules=getattr(session, "rules", None),
        )
        if config.get("stream"):
            def partial(text: str, sid: str = session.id) -> None:
                self.emit({"event": "polish_partial", "session": sid, "text": text})
            request.on_partial = partial
        if backend is None:
            outcome = polish_mod.PolishOutcome(before, False, "unavailable", detail="нет такого бэкенда")
        elif getattr(session, "polish_stream", None) is not None:
            stream = session.polish_stream
            stream.request = request
            outcome = stream.finish(before, timeout=config["timeout_s"])
        else:
            outcome = polish_mod.polish(backend, request, timeout=config["timeout_s"])
        taken = polish_mod.taken_choices(outcome.text, choices) if outcome.polished else []
        settled = {spot(heard) for heard, _ in taken}
        lowered = outcome.text.lower()
        # Место, где полировщик взял слово второй модели, решено: спрашивать о нём человека незачем.
        doubts = [{**doubt, "in_text": str(doubt.get("heard", "")).lower() in lowered}
                  for doubt in result.get("doubts", []) if spot(str(doubt.get("heard") or "")) not in settled]
        timings = dict(result.get("timings") or {})
        timings["polish_ms"] = outcome.ms
        if outcome.polished:
            key = (config["backend"], config["style"])
            known = self._polish_ms.get(key)
            self._polish_ms[key] = outcome.ms if known is None else 0.7 * known + 0.3 * outcome.ms
        log(f"{session.id}: полировка {config['backend']}/{config['style']} — {outcome.status}, "
            f"{outcome.ms:.0f} мс" + (f", спорных мест {len(choices)}, взято у второй модели {len(taken)}" if choices else ""))
        return {
            "text": outcome.text,
            "polished": outcome.polished,
            "unpolished_text": before,
            "doubts": doubts,
            "timings": timings,
            "polish": {"backend": config["backend"], "style": config["style"], "status": outcome.status,
                       "ms": outcome.ms, **({"detail": outcome.detail} if outcome.detail else {}),
                       **({"choices": len(choices), "choices_taken": len(taken)} if choices else {}),
                       **({"pack": config["pack"].id} if config.get("pack") else {}),
                       **({"translate": config["translate"]["to"]} if config.get("translate") else {}),
                       **({"context": sorted(request.context)} if request.context else {})},
        }

    # --- контекст, пакеты стилей, проба причёсывания (P1, P2, P4) ----------------------------

    def cmd_context(self, command: dict) -> None:
        """P1: контекст из приложения приходит, пока идёт запись (приложение читает его параллельно)."""
        session_id = str(command.get("session") or "")
        with self._sessions_lock:
            session = self.sessions.get(session_id) or self._live.get(session_id)
        if session is not None:
            session.polish_context = polish_mod.clean_context(command)
        if command.get("id") is not None:
            self.reply(command.get("id"), attached=session is not None)

    def cmd_styles(self, command: dict) -> None:
        if command.get("example"):
            style_packs.write_example()
        self.reply(command.get("id"), packs=style_packs.list_packs(), folder=str(style_packs.styles_dir()))

    def cmd_polish_text(self, command: dict) -> None:
        """Причесать готовый текст (превью тона P2, эталонные пары P5): своя нить, очередь не держит."""
        config = self._polish_config({"polish": command.get("polish")})
        text = str(command.get("text") or "")
        language = command.get("language") or "ru"
        rules = speech_rules.parse_rules(command.get("rules"))
        if config is None:
            raise EngineError("internal", "polish_text: нужен polish.backend claude или mlx")
        command_id = command.get("id")

        def run() -> None:
            punctuation_only = command.get("punctuation_only") is True
            given, applied = (text, []) if punctuation_only else speech_rules.apply(text, language, rules)
            request = self._polish_request(config, given, language, rules={} if punctuation_only else rules,
                                           punctuation_only=punctuation_only,
                                           context=polish_mod.clean_context(command.get("context")))
            outcome = polish_mod.polish(self.polishers.get(config["backend"]), request, timeout=config["timeout_s"])
            self.reply(command_id, text=outcome.text, polished=outcome.polished, status=outcome.status,
                       ms=outcome.ms, rules=applied, **({"detail": outcome.detail} if outcome.detail else {}))

        threading.Thread(target=crash_report.answered(self, command_id, run), name="mostik-polish-text", daemon=True).start()

    def cmd_cancel(self, command: dict) -> None:
        session_id = str(command.get("session") or "")
        with self._sessions_lock:
            self.sessions.pop(session_id, None)
            session = self._live.pop(session_id, None)
            polishing = self._polishing.pop(session_id, None)
            if session is None and polishing is not None:
                session = polishing[0]
            if session is not None:
                session.cancelled = True
        if polishing is not None:
            polishing[1].cancel()
        if session is not None:
            session.cancel()
        self.reply(command.get("id"))

    def cmd_transcribe_file(self, command: dict) -> None:
        """WAV через тот же конвейер: кадры по 100 мс, шаг VAD каждые 1,5 с.

        Работа режется на куски по 10 с звука, и каждый кусок — отдельная
        задача фоновой очереди: диктовка, начатая посреди, не ждёт весь файл.
        """
        path = command.get("path")
        if not path:
            raise EngineError("internal", "нет поля path")
        folders = self._folders(command)
        session_id = str(command.get("session") or f"file-{uuid.uuid4().hex[:12]}")
        wait_ms = float(command.get("wait_verifier_ms", DEFAULT_FILE_WAIT_MS))
        with self._sessions_lock:
            if session_id in self._live or session_id in self._polishing:
                raise EngineError("internal", "сессия с этим ID уже обрабатывается")
        session = self._new_session(session_id, command, bool(command.get("verify", True)))
        with self._sessions_lock:
            self._live[session_id] = session
        command_id = command.get("id")
        frame = int(FRAME_S * SAMPLE_RATE) * 2
        slice_bytes = int(FILE_SLICE_S * SAMPLE_RATE) * 2
        offset = 0
        pcm = b""

        def load() -> None:
            # Чтение и пересчёт частоты большого WAV — секунды: не в цикле stdin (он не читал бы
            # команды) и не в рабочем потоке (в нём ждала бы диктовка).
            nonlocal pcm
            reading = time.monotonic()
            try:
                pcm = read_wav_pcm16(path)
                log(f"{session_id}: WAV прочитан за {time.monotonic() - reading:.2f} с")
                if not session.cancelled:
                    self.submit(PRIORITY_BACKGROUND, chunk)
            except Exception as error:
                self._session_failed(session, command_id, error)

        def chunk() -> None:
            nonlocal pcm, offset
            if session.cancelled:
                return
            try:
                if offset == 0:
                    self._prepare(session, command.get("project"), folders)
                end = min(len(pcm), offset + slice_bytes)
                for at in range(offset, end, frame):
                    if session.cancelled:
                        return
                    session.append(pcm[at : min(at + frame, end)])
                    if session.due():
                        session.step()
                offset = end
                if end < len(pcm):
                    self.submit(PRIORITY_BACKGROUND, chunk)
                    return
                pcm = b""
                stop_at = time.monotonic()
                audio_timing = session.finish_audio(stop_at)
                # Теперь все окна и их язык окончательны. Сверка может ждать своего процесса
                # до трёх минут; следующая диктовка уже может использовать основную модель.
                threading.Thread(target=self._finish, args=(session, wait_ms, stop_at, command_id, audio_timing),
                                 name="mostik-file-final", daemon=True).start()
            except Exception as error:
                self._session_failed(session, command_id, error)

        try:
            threading.Thread(target=load, name="mostik-file-read", daemon=True).start()
        except RuntimeError as error:
            self._session_failed(session, command_id, error)

    def cmd_project_glossary(self, command: dict) -> None:
        path = command.get("path")
        if not path:
            raise EngineError("internal", "нет поля path")
        command_id = command.get("id")

        def job() -> None:
            try:
                result = build_project_glossary(path)
            except (OSError, ValueError) as error:
                self.error("internal", str(error), command_id=command_id)
                return
            self.projects.forget(str(path))
            self.reply(command_id, **result)

        threading.Thread(target=crash_report.answered(self, command_id, job), name="mostik-project-glossary", daemon=True).start()

    @staticmethod
    def _folders(command: dict) -> list[str]:
        try:
            return sources_mod.clean_paths(command.get("sources"))
        except ValueError as error:
            raise EngineError("internal", str(error)) from error

    def cmd_hidden_terms(self, command: dict) -> None:
        """Скрытые термины словаря: список целиком заменяет прошлый; личный словарь не трогается."""
        terms = command.get("terms")
        if not isinstance(terms, list) or not all(isinstance(term, str) for term in terms):
            raise EngineError("internal", "terms — список строк")
        self._apply_hidden_terms(terms)
        self.reply(command.get("id"), count=len(self.hidden_terms))

    def cmd_calendar(self, command: dict) -> None:
        """События EventKit → `<home>/calendar.json` (целиком), ответ — термины календаря."""
        try:
            kept = calendar_terms.store(command.get("events"))
        except ValueError as error:
            raise EngineError("internal", str(error)) from error
        self._terms = {}
        self.reply(command.get("id"), events=len(kept), terms=calendar_terms.terms(kept))

    def cmd_sources(self, command: dict, *, force: bool = False) -> None:
        """Сводка источников; обход — в своём потоке, протокол не ждёт."""
        folders = self._folders(command)
        project = command.get("project") or None
        command_id = command.get("id")

        def job() -> None:
            try:
                result = sources_mod.collect(self.projects, self.personal, project, folders, force=force)
            except Exception as error:  # noqa: BLE001
                log(crash_report.safe_traceback())
                self.error("internal", f"{type(error).__name__}: {error}", command_id=command_id)
                return
            if force:
                self._terms = {}
            self.reply(command_id, **result)

        threading.Thread(target=job, name="mostik-sources", daemon=True).start()

    def cmd_rescan(self, command: dict) -> None:
        self.cmd_sources(command, force=True)

    def cmd_remember(self, command: dict) -> None:
        heard = str(command.get("heard") or "")
        canonical = str(command.get("canonical") or "")
        if not canonical.strip():
            raise EngineError("internal", "пустой canonical")
        self.personal.remember(heard, canonical, command.get("language"))
        self.reply(command.get("id"))

    def cmd_glossary_list(self, command: dict) -> None:
        self.reply(command.get("id"), entries=self.personal.list())

    def cmd_forget(self, command: dict) -> None:
        canonical = str(command.get("canonical") or "")
        removed = self.personal.forget(canonical)
        self.reply(command.get("id"), removed=removed)

    # --- обучение на правках (L1) и импорт словаря (L6) -----------------

    def _learning_store(self) -> Any:
        store = getattr(self, "_learning", None)
        if store is None:
            from .edit_learning import LearningStore

            store = self._learning = LearningStore(self.personal.path.parent / "learning.json")
        return store

    def _known_pairs(self) -> set[str]:
        return {
            str(alias).casefold() + "→" + item["canonical"]
            for item in self.personal.list()
            for alias in item["aliases"]
        }

    def cmd_learn_edit(self, command: dict) -> None:
        """Пара «вставлено → стало» после правки в поле: фильтры, накопление, предложения."""
        from .edit_learning import candidates, verdicts_to_dict

        verdicts, skipped = candidates(str(command.get("inserted") or ""), str(command.get("edited") or ""))
        language = command.get("language") or None
        suggestions = self._learning_store().observe(verdicts, language, known=self._known_pairs())
        self.reply(command.get("id"), verdicts=verdicts_to_dict(verdicts), skipped=skipped,
                   suggestions=suggestions)

    def cmd_learn_suggestions(self, command: dict) -> None:
        self.reply(command.get("id"), suggestions=self._learning_store().suggestions(known=self._known_pairs()))

    def cmd_learn_decide(self, command: dict) -> None:
        """Пользователь ответил на предложение: «Запомнить» кладёт пару в словарь, «Нет» — отказ на 7 дней."""
        heard = str(command.get("heard") or "").strip()
        canonical = str(command.get("canonical") or "").strip()
        if not heard or not canonical:
            raise EngineError("internal", "нужны heard и canonical")
        accept = bool(command.get("accept"))
        if accept:
            self.personal.remember(heard, canonical, command.get("language") or None)
        suggestions = self._learning_store().decide(heard, canonical, accept, known=self._known_pairs())
        self.reply(command.get("id"), suggestions=suggestions)

    def cmd_doubt_reject(self, command: dict) -> None:
        """«Отклонить» у слова под вопросом: пара больше не предлагается ни сомнением, ни из правок."""
        heard = str(command.get("heard") or "").strip()
        if not heard:
            raise EngineError("internal", "нужен heard")
        self._learning_store().reject_doubt(heard, str(command.get("suggestion") or ""))
        self.reply(command.get("id"))

    def cmd_glossary_import(self, command: dict) -> None:
        """L6: `source` ∈ handy, wispr, csv, lines; без `apply` — только просмотр."""
        from . import vocab_import

        source = str(command.get("source") or "")
        if source == "detect":
            self.reply(command.get("id"), detected=vocab_import.detect())
            return
        try:
            entries = vocab_import.load(source, path=command.get("path"), text=command.get("text"))
        except (vocab_import.VocabImportError, OSError) as error:
            raise EngineError("import_failed", str(error)) from None
        fresh, duplicates = vocab_import.split_new(entries, self.personal.list())
        added = 0
        if command.get("apply"):
            added = self.personal.remember_many([(entry.heard, entry.canonical) for entry in fresh])
        self.reply(command.get("id"), source=source, total=len(entries), duplicates=duplicates,
                   new=[entry.to_dict() for entry in fresh[:500]], new_count=len(fresh), added=added)

    def cmd_power(self, command: dict) -> None:
        enabled = self._apply_power(command)
        self.reply(command.get("id"), verifier_enabled=enabled)

    def cmd_meeting(self, command: dict) -> None:
        out_dir = str(command.get("out_dir") or "")
        with self._meeting_lock:
            seq = next(self._meeting_seq)
            self._meeting_queued[seq] = (out_dir, command.get("id"))
        self._meetings.put((seq, command))

    def cmd_meeting_cancel(self, command: dict) -> None:
        """ARCH-4: отменить расшифровку встречи по папке `out_dir` — идущую или ждущую в очереди.

        Ответ `{cancelled: "running" | "queued" | "none"}`. Сама встреча завершается событием `error`
        с кодом `cancelled` и id своей команды `meeting`; в манифесте — `transcript.status: cancelled`
        (протокол 2; раньше `failed` + `code: cancelled`). Повторить можно обычной командой `meeting`.
        """
        out_dir = command.get("out_dir")
        if not isinstance(out_dir, str) or not out_dir:
            raise EngineError("bad_request", "out_dir — путь папки встречи")
        with self._meeting_lock:
            # Ждущие заявки этой папки снимаются сразу: полоса может дойти до них через час, а выход
            # из приложения или перезапуск движка за это время потеряли бы отмену (манифест `pending`).
            dropped = [(seq, command_id) for seq, (folder, command_id) in self._meeting_queued.items()
                       if folder == out_dir]
            for seq, _ in dropped:
                del self._meeting_queued[seq]
                self._meeting_skip.add(seq)
            if self._meeting_out == out_dir and self._meeting_token is not None:
                token, state = self._meeting_token, "running"
            else:
                token, state = None, "queued" if dropped else "none"
        if token is not None:
            log("встреча: отмена идущей расшифровки")
            token.cancel()
        if dropped:
            # Отменили, пока ждала в очереди. Манифест — «отменена»: иначе статус `pending` вернул бы
            # встречу в очередь при следующем запуске приложения (восстановление брошенных).
            self._mark_cancelled(out_dir)
            for _, command_id in dropped:
                self.error(meeting_cancel.CANCELLED, "расшифровка встречи отменена до начала", command_id=command_id)
        self.reply(command.get("id"), cancelled=state)

    def cmd_manifest_patch(self, command: dict) -> None:
        """ARCH-2: патч манифеста от приложения — движок единственный писатель (`manifest_writer.py`)."""
        from . import manifest_writer

        if getattr(self, "_manifest_writer", None) is None:
            self._manifest_writer = manifest_writer.ManifestWriter(self)
        self._manifest_writer.submit(command)

    @staticmethod
    def _mark_cancelled(out_dir: str) -> None:
        from . import meeting_folder

        folder = Path(out_dir)
        if out_dir and meeting_folder.looks_like_meeting(folder):
            try:
                meeting_folder.transcript_cancelled(folder)
            except OSError:
                log("встреча: отмену не записать в манифест")

    def _unload_for_meeting(self) -> list[str]:
        """ARCH-5: на Mac до 16 ГБ — выгрузить пул диктовки и локальную LLM перед transcriber.

        Возвращает языки, которые были в памяти, — их пул поднимет после полосы встреч.
        """
        if not memory_policy.unload_dictation_for_meeting(self.ram_bytes):
            return []
        unload = getattr(self.pool, "unload_all", None)
        # Между `idle()` полосы и выгрузкой могла начаться диктовка: `start` регистрирует сессию под
        # `_sessions_lock` до того, как берёт модель, — поэтому проверка и выгрузка под тем же замком.
        # Занято — пул не трогаем: встреча пойдёт рядом с моделями диктовки, как на большом Mac.
        with self._sessions_lock:
            if self._live or self._busy.is_set():
                log("встреча: диктовка уже идёт, пул диктовки не выгружаю")
                return []
            languages = [language for language in ("ru", "en")
                         if getattr(self.pool, "has_primary", lambda _: False)(language)]
            if unload is not None:
                unload()
        for backend in self.polishers.values():
            sweep = getattr(backend, "sweep", None)
            if sweep is not None:
                try:
                    sweep(time.monotonic() + memory_policy.FAR_FUTURE_S)  # как простой: занятый не выгрузится
                except Exception:  # noqa: BLE001 — выгрузка LLM не должна остановить встречу
                    log("сбой выгрузки LLM:\n" + crash_report.safe_traceback())
        return languages

    def _reload_after_meeting(self, languages: list[str]) -> None:
        """Поднять пул в фоне, если следующей встречи нет: первая диктовка не ждёт загрузку."""
        if not memory_policy.reload_dictation_after_meeting(
                self.ram_bytes, unloaded=bool(languages), queue_empty=self._meetings.empty()):
            return

        def run() -> None:
            for language in languages:
                if self._stopping.is_set() or self.meeting_running.is_set():
                    return
                try:
                    self.pool.warmup(language)
                except Exception:  # noqa: BLE001
                    log("сбой подъёма моделей после встречи:\n" + crash_report.safe_traceback())

        threading.Thread(target=run, name="mostik-reload-after-meeting", daemon=True).start()

    def _meeting_glossary(self, folder: Path, language: str | None) -> str | None:
        # Never copy a personal dictionary to an arbitrary output directory.
        home = self.personal.path.parent / "meetings"
        if folder.is_symlink() or folder.resolve().parent != home.resolve() or not folder.is_dir():
            return None
        return str(self.personal.meeting_snapshot(folder, language))

    def cmd_meeting_glossary(self, command: dict) -> None:
        self._meeting_glossary(Path(command["out_dir"]), command.get("language"))
        self.reply(command.get("id"))

    def _meeting_lane(self) -> None:
        while True:
            seq, command = self._meetings.get()
            with self._meeting_lock:
                skip = seq in self._meeting_skip
                self._meeting_skip.discard(seq)
            if skip:
                continue  # отменена, пока ждала: манифест и `error` уже отправил `meeting_cancel`
            command_id = command.get("id")
            out_dir = str(command.get("out_dir") or "")
            # ARCH-3: настройки (голосовая память, скрытые термины) приходят снимком в первом `hello`.
            if self._settings_wait and not self._settings_ready.wait(self._settings_wait):
                log("встреча: снимка настроек нет, расшифровка с настройками по умолчанию")
            # Диктовка главнее: встреча ждёт, пока сессий нет и очередь пуста.
            while not self.idle():
                time.sleep(0.5)
            token = meeting_cancel.CancelToken()
            with self._meeting_lock:
                # Отмена могла прийти, пока полоса ждала снимок настроек или простоя диктовки.
                cancelled = seq in self._meeting_skip or seq not in self._meeting_queued
                self._meeting_skip.discard(seq)
                self._meeting_queued.pop(seq, None)
                if not cancelled:
                    self._meeting_token, self._meeting_out = token, out_dir
            if cancelled:
                continue
            self.meeting_running.set()
            meeting_cancel.bind(token)
            reload: list[str] = []
            try:
                self.verifier.stop()
                reload = self._unload_for_meeting()
                try:
                    from .meeting import run_meeting
                except Exception as error:  # noqa: BLE001
                    self.error("internal", f"модуль встреч недоступен: {error}", command_id=command_id)
                    continue
                payload = {key: value for key, value in command.items() if key not in ("cmd",)}
                # Голосовая память (M14): включает приложение командой `voices_config`, после согласия.
                from . import voices

                # Р2 Н7: эпоха памяти на старте встречи — до чтения флага, чтобы стирание между ними
                # тоже отменило запись отпечатков.
                payload["voice_epoch"] = voices.epoch()
                payload.setdefault("voice_memory", getattr(self, "voice_memory", False))
                payload.setdefault("owner_voice", getattr(self, "owner_voice", False))
                try:
                    if not payload.get("glossary"):
                        payload["glossary"] = self._meeting_glossary(Path(payload["out_dir"]), payload.get("language"))
                    result = run_meeting(payload, self.emit)
                except Exception as error:  # noqa: BLE001
                    log(crash_report.safe_traceback())
                    # Свой код (например, `diarization_memory`) — приложение предложит действие.
                    code = getattr(error, "code", None)
                    if isinstance(code, str) and code:
                        self.error(code, str(error), command_id=command_id)
                    else:
                        self.error("internal", f"{type(error).__name__}: {error}", command_id=command_id)
                    continue
                event = {"event": "meeting_done", **(result or {})}
                if command_id is not None:
                    event["id"] = command_id
                self.emit(event)
            except Exception as error:  # noqa: BLE001 — полоса встреч одна: её поток не должен умереть
                log(crash_report.safe_traceback())
                self.error("internal", f"{type(error).__name__}: {error}", command_id=command_id)
            finally:
                meeting_cancel.bind(None)
                with self._meeting_lock:
                    self._meeting_token, self._meeting_out = None, None
                self.meeting_running.clear()
                self._reload_after_meeting(reload)

    def cmd_meetings_migrate(self, command: dict) -> None:
        """Папка встречи (M10): старые встречи получают manifest.json и meeting.md; файлы не переписываются."""
        from . import meeting_folder
        from .paths import mostik_home

        root = Path(str(command.get("root") or "")).expanduser() if command.get("root") else mostik_home() / "meetings"

        command_id = command.get("id")

        def job() -> None:
            stats = meeting_folder.migrate_all(root)
            self.reply(command_id, **stats)

        # Свой поток, а не очередь моделей: миграция читает transcript.json каждой встречи
        # (секунды на сотнях папок), а за ней в очереди стояла бы подготовка диктовки.
        threading.Thread(target=crash_report.answered(self, command_id, job), name="mostik-meetings-migrate",
                         daemon=True).start()

    def cmd_meeting_retitled(self, command: dict) -> None:
        """Название или событие встречи поменяли в окне встречи: приложение уже положило патч в журнал
        манифеста (ARCH-2), движок разбирает журнал и переписывает `transcript.json`, `transcript.md`
        и `meeting.md` по манифесту (`docs/meeting-folder.md`)."""
        from . import meeting_folder

        folder = Path(str(command.get("folder") or "")).expanduser()
        if not folder.is_dir():
            raise EngineError("meeting", f"нет папки встречи: {folder}")
        # `manifest_patch` уходит отдельной командой и может прийти позже: журнал разбирается здесь же,
        # чтобы manifest.json на диске уже знал новое название.
        meeting_folder.flush_outbox(folder)
        self.reply(command.get("id"), **meeting_folder.sync_title(folder))

    def cmd_edit(self, command: dict) -> None:
        """Голосовая правка выделенного (D5): `docs/polish-contract.md`, раздел «Голосовая правка»."""
        from . import voice_edit

        voice_edit.handle(self, command)

    def cmd_intent(self, command: dict) -> None:
        """Голосовая команда-намерение (D6): разбор в черновик события, напоминания или письма."""
        from . import intents

        intents.handle(self, command)

    def cmd_meeting_ai(self, command: dict) -> None:
        """ИИ встречи (M5–M7): своя очередь, ждёт простоя; `docs/polish-contract.md`, «ИИ встреч»."""
        from . import meeting_ai

        meeting_ai.submit(self, command)

    def cmd_meeting_recipe(self, command: dict) -> None:
        """Рецепт после встречи (W7): та же очередь, что у ИИ встреч; ответ — `{id, ok, status, path, text}`."""
        from . import meeting_ai

        meeting_ai.submit(self, command)

    def cmd_meeting_templates(self, command: dict) -> None:
        """Шаблоны сводки и рецепты (M16, W7): встроенные и свои; `folder` — какой шаблон выбрался бы сам."""
        from . import meeting_ai, meeting_templates

        dirs = meeting_templates.ensure_user_dirs() if command.get("ensure") else {
            kind: str(meeting_templates.user_dir(kind)) for kind in ("template", "recipe")}
        detected = None
        if command.get("folder"):
            title, attendees, _ = meeting_ai.meeting_context(Path(str(command["folder"])).expanduser())
            detected = meeting_templates.detect(title, attendees)
        self.reply(command.get("id"),
                   templates=[item.as_json() for item in meeting_templates.load("template").values()],
                   recipes=[item.as_json() for item in meeting_templates.load("recipe").values()],
                   detected=detected, dirs=dirs)

    # --- вопросы и подсказки по ходу встречи (M19, M9): meeting_questions.py, meeting_hints.py ---

    def cmd_meeting_question(self, command: dict) -> None:
        from . import meeting_questions

        meeting_questions.service(self).question(command)

    def cmd_meeting_questions(self, command: dict) -> None:
        from . import meeting_questions

        meeting_questions.service(self).list(command)

    def cmd_meeting_questions_finalize(self, command: dict) -> None:
        from . import meeting_questions

        meeting_questions.service(self).finalize(command)

    def cmd_meeting_hint(self, command: dict) -> None:
        from . import meeting_hints

        meeting_hints.service(self).hint(command)

    def cmd_meeting_lookup(self, command: dict) -> None:
        from . import ask

        ask.service(self).lookup(command)

    def cmd_meeting_save_answer(self, command: dict) -> None:
        from . import meeting_store

        # Используем тот же append и flock, что у MCP. Закрытая встреча недоступна этому действию.
        text = str(command.get("note") or "").strip()
        if not text:
            raise ValueError("пустая заметка")
        # Заголовки внутри ответа не должны открыть раздел личных записей в meeting_ai.load_inputs.
        quoted = "\n".join("> " + line for line in text.splitlines())
        command_id = command.get("id")
        def job() -> None:
            meeting_store.append_note(str(command.get("meeting") or ""), quoted, author="Mostik AI",
                                      operation=str(command.get("operation") or ""))
            self.reply(command_id, saved=True)

        threading.Thread(target=crash_report.answered(self, command_id, job),
                         name="mostik-save-answer", daemon=True).start()

    # --- предложения агента и Мостика, решает человек (G3+): mostik_engine/proposals.py ---

    def cmd_proposals(self, command: dict) -> None:
        from . import proposals

        proposals.handle(self, command)

    # --- архив встреч (M18, W1, W3, W6): mostik_engine/archive_service.py ---

    def _archive(self, op: str, command: dict) -> None:
        from . import archive_service

        archive_service.handle(self, op, command)

    def cmd_archive_brief(self, command: dict) -> None:
        self._archive("brief", command)

    def cmd_archive_people(self, command: dict) -> None:
        self._archive("people", command)

    def cmd_archive_digest(self, command: dict) -> None:
        self._archive("digest", command)

    def cmd_archive_cards(self, command: dict) -> None:
        self._archive("cards", command)

    # --- говорящие встречи (M14, M15): docs/voice-memory.md ------------------

    def cmd_voices_config(self, command: dict) -> None:
        """Голосовая память вкл/выкл. Приложение шлёт `enabled: true` только после экрана согласия."""
        self._apply_voice_memory(bool(command.get("enabled")))
        self.reply(command.get("id"), enabled=self.voice_memory)

    def cmd_owner_voice_config(self, command: dict) -> None:
        """ASR-5: «Узнавать мой голос по диктовкам» вкл/выкл; выключение стирает отпечаток."""
        from . import owner_voice

        self._apply_owner_voice(bool(command.get("enabled")))
        self.reply(command.get("id"), enabled=self.owner_voice, **owner_voice.status())

    def cmd_developer_terms_config(self, command: dict) -> None:
        """«IT-термины в русской речи» вкл/выкл; модель сменится на следующей загрузке (`warmup` или диктовка)."""
        set_developer_terms(bool(command.get("enabled")))
        self.reply(command.get("id"), enabled=bool(command.get("enabled")), ready=dev_ready())

    def cmd_voices_status(self, command: dict) -> None:
        from . import voices

        embedder = voices.default_embedder()
        available, detail = embedder.available()
        self.reply(command.get("id"), enabled=bool(getattr(self, "voice_memory", False)), available=available,
                   detail=detail, model=embedder.model_id, people=voices.VoiceStore().people())

    def cmd_voices_rename(self, command: dict) -> None:
        """Переименовать человека; имя другого человека — слияние образцов."""
        from . import voices
        from .paths import mostik_home

        try:
            person_id = str(command.get("person_id") or "")
            old = next((p["name"] for p in voices.VoiceStore().people() if p["id"] == person_id), "")
            result = voices.VoiceStore().rename(person_id, str(command.get("name") or ""))
        except (KeyError, ValueError) as error:
            raise EngineError("speaker", f"не переименовать: {error}") from error
        voices.rename_person_suggestions(mostik_home() / "meetings", person_id, old, result["person_id"], result["name"])
        self.reply(command.get("id"), **result, people=voices.VoiceStore().people())

    def cmd_voices_forget(self, command: dict) -> None:
        """«Забыть этого» (`person_id`) или «забыть всех» (`all: true`): образцы, векторы встреч, подсказки."""
        from . import voices
        from .paths import mostik_home

        store = voices.VoiceStore()
        meetings = mostik_home() / "meetings"
        if command.get("all"):
            forgotten = store.forget_all()
            voices.drop_person_suggestions(meetings, None)
        else:
            person_id = str(command.get("person_id") or "")
            name = next((p["name"] for p in store.people() if p["id"] == person_id), "")
            forgotten = int(store.forget(person_id))
            voices.drop_person_suggestions(meetings, person_id, name)
        self.reply(command.get("id"), forgotten=forgotten, people=store.people())

    def cmd_voices_wipe(self, command: dict) -> None:
        """«Стереть отпечатки» (П10 С8, экран при выключении памяти): люди, образцы, нерешённые
        векторы встреч и подсказки в `transcript.json`. Включённость памяти не меняет — это `voices_config`."""
        from . import voices
        from .paths import mostik_home

        # Р2 Н7: под замком и с новой эпохой — идущая расшифровка отпечатков уже не допишет.
        forgotten, cleaned = voices.wipe(mostik_home() / "meetings")
        self.reply(command.get("id"), forgotten=forgotten, meetings=cleaned, people=[])

    def _speaker_edit(self, command: dict, action: Callable[[Path], dict]) -> None:
        from . import meeting_folder, meeting_speakers

        folder = Path(str(command.get("folder") or "")).expanduser()
        if not folder.is_dir():
            raise EngineError("speaker", f"нет папки встречи: {folder}")
        # Снимок до правки — для «Отменить»; упавшая или пустая правка снимка не оставляет.
        # Под тем же замком, что и правка: иначе снимок снялся бы посреди записи новой расшифровки.
        with meeting_folder.transcript_lock(folder):
            taken = meeting_speakers.snapshot(folder)
            failed = True
            try:
                result = action(folder)
                failed = False
            except meeting_speakers.SpeakerEditError as error:
                raise EngineError("speaker", str(error)) from error
            finally:
                meeting_speakers.settle_snapshot(folder, taken, failed=failed)
            undo = meeting_speakers.undo_depth(folder)
        self.reply(command.get("id"), **{**result, "undo": undo})

    def cmd_speaker_undo(self, command: dict) -> None:
        """«Отменить»: расшифровка — как до последней правки говорящих."""
        from . import meeting_folder, meeting_speakers

        folder = Path(str(command.get("folder") or "")).expanduser()
        if not folder.is_dir():
            raise EngineError("speaker", f"нет папки встречи: {folder}")
        try:
            with meeting_folder.transcript_lock(folder):
                result = meeting_speakers.undo(folder)
        except meeting_speakers.SpeakerEditError as error:
            raise EngineError("speaker", str(error)) from error
        self.reply(command.get("id"), **result)

    def cmd_speaker_rename(self, command: dict) -> None:
        """Назвать говорящего встречи; при включённой памяти — образец голоса этому человеку."""
        from . import meeting_speakers

        remember = bool(getattr(self, "voice_memory", False))
        self._speaker_edit(command, lambda folder: meeting_speakers.rename(
            folder, str(command.get("label") or ""), str(command.get("name") or ""), remember=remember))

    def cmd_speaker_confirm(self, command: dict) -> None:
        from . import meeting_speakers

        remember = bool(getattr(self, "voice_memory", False))
        self._speaker_edit(command, lambda folder: meeting_speakers.confirm(
            folder, str(command.get("label") or ""), remember=remember))

    def cmd_speaker_reject(self, command: dict) -> None:
        from . import meeting_speakers

        self._speaker_edit(command, lambda folder: meeting_speakers.reject(folder, str(command.get("label") or "")))

    def cmd_speaker_turn(self, command: dict) -> None:
        """Реплику на проверке (M15) — другому говорящему или «верно» (`label` пустой)."""
        from . import meeting_speakers

        turn = int(command.get("turn", -1))
        label = str(command.get("label") or "")
        name = str(command.get("name") or "")
        if label or name:
            self._speaker_edit(command, lambda folder: meeting_speakers.set_turn(folder, turn, label, name=name or None))
        else:
            self._speaker_edit(command, lambda folder: meeting_speakers.mark_reviewed(folder, turn))

    def cmd_speaker_merge(self, command: dict) -> None:
        """Ремонт говорящих (W17): все реплики метки `source` — метке `target`."""
        from . import meeting_speakers

        remember = bool(getattr(self, "voice_memory", False))
        self._speaker_edit(command, lambda folder: meeting_speakers.merge_label(
            folder, str(command.get("source") or ""), str(command.get("target") or ""), remember=remember))

    def cmd_speaker_unname(self, command: dict) -> None:
        """«Убрать имя» (E1): метка снова «Собеседник N», образец этой встречи снимается с человека."""
        from . import meeting_speakers

        remember = bool(getattr(self, "voice_memory", False))
        self._speaker_edit(command, lambda folder: meeting_speakers.unname(
            folder, str(command.get("label") or ""), remember=remember))

    def cmd_shutdown(self, command: dict) -> bool:
        self.reply(command.get("id"))
        return False


def main() -> int:
    out = protect_stdout()
    from . import crash_report
    from .power import lower_priority

    crash_report.enable_faulthandler()
    lower_priority(5)
    try:
        engine = Engine(out, settings_wait=engine_protocol.SETTINGS_WAIT_S)
        log(f"движок {__version__} готов, pid {os.getpid()}")
        return engine.run(sys.stdin)
    except Exception as error:
        # Локальный отчёт о сбое (П8, пункт 6). Стек в engine.log — через `safe_traceback`: обычный
        # traceback печатает сообщение исключения целиком, а в нём бывает текст диктовки или встречи.
        path = crash_report.write(error, __version__)
        if path is not None:
            log(f"отчёт о сбое: {path.name}")
        log("движок упал:\n" + crash_report.safe_traceback(error))
        return 1
