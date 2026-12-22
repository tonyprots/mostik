"""Звук и файлы папки встречи по плану: ровно то, что пишет приложение (docs/meeting-folder.md).

- `system.wav` — собеседники: смесь голосов → кодек звонка (Opus 16–24 кбит/с туда и обратно
  через ffmpeg) → лёгкая АРУ и компрессия. Шкала системной дорожки — опорная (часы Мака).
- `mic.wav` — «Я» + на части встреч эхо системного звука из колонок (задержка 20–200 мс,
  ослабление, короткая реверберация) + шум комнаты; часы микрофона уходят на 0,1–0,4 с в час,
  поэтому дорожка пересэмплирована, а `sync.jsonl` пишет честные метки обеих дорожек.
- `manifest.json` — участники и событие календаря, сегменты записи; `speaker-timeline.jsonl` —
  лента окна звонка (если есть). PCM16, 16 кГц, моно.

Эталон (`reference.json`) лежит рядом, но движок его не читает.
"""
from __future__ import annotations

import json
import subprocess
from pathlib import Path
from typing import Callable

import numpy as np
from scipy.signal import fftconvolve

from . import scenario
from .sources import RATE, write_pcm16

SYNC_EVERY_S = 10.0
HOST_T0 = 81234.5


def _place(length: float, items: list[tuple[float, np.ndarray, float]]) -> np.ndarray:
    out = np.zeros(int(round(length * RATE)) + 1, dtype=np.float32)
    for start, audio, gain in items:
        a = int(round(start * RATE))
        b = min(len(out), a + len(audio))
        if b > a:
            out[a:b] += audio[: b - a] * gain
    return out


def opus_roundtrip(audio: np.ndarray, kbps: int) -> np.ndarray:
    """Кодек звонка: PCM → Opus (VoIP) → PCM, длина и положение сохраняются."""
    pcm = (np.clip(audio, -1, 1) * 32767).astype("<i2").tobytes()
    encoded = subprocess.run(
        ["ffmpeg", "-nostdin", "-loglevel", "error", "-f", "s16le", "-ar", str(RATE), "-ac", "1", "-i", "pipe:0",
         "-c:a", "libopus", "-b:a", f"{kbps}k", "-application", "voip", "-f", "ogg", "pipe:1"],
        input=pcm, capture_output=True, check=True).stdout
    decoded = subprocess.run(
        ["ffmpeg", "-nostdin", "-loglevel", "error", "-i", "pipe:0", "-ac", "1", "-ar", str(RATE),
         "-f", "s16le", "pipe:1"], input=encoded, capture_output=True, check=True).stdout
    out = np.frombuffer(decoded, dtype="<i2").astype(np.float32) / 32768.0
    if len(out) < len(audio):
        out = np.concatenate([out, np.zeros(len(audio) - len(out), dtype=np.float32)])
    return out[: len(audio)]


def agc(audio: np.ndarray, max_gain_db: float, target_dbfs: float = -20.0) -> np.ndarray:
    """Лёгкая АРУ (медленная, окно 0,5 с, только на речи) и мягкий компрессор выше −16 дБFS."""
    hop = RATE // 20
    frames = max(1, len(audio) // hop)
    rms = np.sqrt(np.array([np.mean(audio[i * hop:(i + 1) * hop] ** 2) for i in range(frames)]) + 1e-10)
    window = 10
    smooth = np.convolve(rms, np.ones(window) / window, mode="same")
    db = 20 * np.log10(smooth + 1e-10)
    gain_db = np.where(db > -50, np.clip(target_dbfs - db, -6.0, max_gain_db), 0.0)
    # Медленное сглаживание усиления: АРУ не «дышит» на каждом слоге.
    alpha, state, gains = 0.15, 0.0, np.empty(frames)
    for i, g in enumerate(gain_db):
        state += alpha * (g - state)
        gains[i] = state
    per_sample = np.repeat(10 ** (gains / 20), hop)
    per_sample = np.concatenate([per_sample, np.full(max(0, len(audio) - len(per_sample)), per_sample[-1])])[: len(audio)]
    out = audio * per_sample
    threshold = 10 ** (-16 / 20)
    mag = np.abs(out)
    over = mag > threshold
    out[over] = np.sign(out[over]) * (threshold + (mag[over] - threshold) / 3.0)
    return np.clip(out, -0.98, 0.98).astype(np.float32)


def reverb_ir(rt60: float, rng: np.random.Generator) -> np.ndarray:
    n = int(rt60 * RATE)
    t = np.arange(n) / RATE
    ir = rng.standard_normal(n).astype(np.float32) * np.exp(-6.9 * t / rt60).astype(np.float32)
    ir[0] = 1.0  # прямой звук
    return ir / np.sqrt(np.sum(ir ** 2))


def room_noise(n: int, dbfs: float, rng: np.random.Generator) -> np.ndarray:
    from scipy.signal import lfilter

    white = rng.standard_normal(n).astype(np.float32)
    # Мягкий «розовый» наклон: однополюсный фильтр нижних частот.
    out = lfilter([0.03], [1.0, -0.97], white).astype(np.float32)
    out /= np.sqrt(np.mean(out ** 2) + 1e-12)
    return out * 10 ** (dbfs / 20)


def resample_clock(audio: np.ndarray, drift: float, offset_s: float) -> np.ndarray:
    """Дорожка с часами, которые идут в (1 + drift) раз быстрее и стартовали позже на offset_s.

    Сэмпл m такой дорожки — мир в момент offset_s + m / (RATE · (1 + drift)).
    """
    n = int(len(audio) * (1 + drift) - offset_s * RATE * (1 + drift))
    world = offset_s + np.arange(n, dtype=np.float64) / (RATE * (1 + drift))
    return np.interp(world * RATE, np.arange(len(audio), dtype=np.float64), audio).astype(np.float32)


def sync_lines(mic_len: int, system_len: int, drift: float, offset_s: float, session: str) -> list[dict]:
    lines = []
    step = int(SYNC_EVERY_S * RATE)
    for k in range(0, system_len // step + 1):
        lines.append({"track": "system", "sample": k * step, "host_time": round(HOST_T0 + k * SYNC_EVERY_S, 6),
                      "rate": RATE, "session": session, "file": "system.wav"})
    for k in range(0, mic_len // step + 1):
        host = HOST_T0 + offset_s + k * SYNC_EVERY_S / (1 + drift)
        lines.append({"track": "mic", "sample": k * step, "host_time": round(host, 6),
                      "rate": RATE, "session": session, "file": "mic.wav"})
    lines.sort(key=lambda item: (item["host_time"], item["track"]))
    return lines


def manifest(plan: scenario.Plan, duration: float) -> dict:
    spec = plan.spec
    day, hhmmss = spec.meeting_id[:10], spec.meeting_id[11:]
    started = f"{day}T{hhmmss[:2]}:{hhmmss[2:4]}:{hhmmss[4:]}+03:00"
    return {
        "schema": "mostik.meeting", "version": 1, "id": spec.meeting_id,
        "title": plan.title, "title_source": "calendar", "started": started,
        "duration_seconds": round(duration, 2), "language": "ru",
        "attendees": plan.attendees,
        "calendar": {"event_id": f"bench-{spec.index}@synthetic", "title": plan.title, "start": started,
                     "end": None, "link": None, "match": "time"},
        "sensitive": False, "app": spec.app,
        "recording": {"status": "complete", "restarts": 0,
                      "segments": [{"track": "mic", "file": "mic.wav", "offset_seconds": 0},
                                   {"track": "system", "file": "system.wav", "offset_seconds": 0}],
                      "warnings": []},
        "transcript": {"status": "pending", "attempts": 0, "error": None},
        "summary": {"status": "none"},
        "audio": {"kept": True, "trashed_at": None, "files": ["mic.wav", "system.wav"]},
    }


# Профили эха (REC-4). `normal` — как в основном корпусе: линейное эхо из колонок. `hard` — то же
# звонок, но ноутбук без наушников громко: ослабление 6–14 дБ, маленький динамик (срез ниже
# 200 Гц и насыщение на громких местах — нелинейность, которую линейный фильтр не вычтет) и смена
# пути эха посреди встречи (человек сдвинул ноутбук: другая комната и задержка +15 мс).
# `off` — контроль: те же встречи совсем без эха (верхняя граница для моей речи после вычитания).
# Голоса, системная дорожка и моя речь от профиля не зависят.
ECHO_PROFILES = ("normal", "hard", "off")
LOUDSPEAKER_DRIVE = 2.0


def loudspeaker(audio: np.ndarray, drive: float) -> np.ndarray:
    """Маленький динамик: срез низа (1-й порядок, ~200 Гц) и мягкое насыщение."""
    from scipy.signal import lfilter

    alpha = 1.0 / (1.0 + 2 * np.pi * 200.0 / RATE)
    high = lfilter([alpha, -alpha], [1.0, -alpha], audio).astype(np.float32)
    return (np.tanh(drive * high) / drive).astype(np.float32)


def echo_leak(system: np.ndarray, spec: scenario.Spec, rng: np.random.Generator, profile: str,
              seed: int | str) -> np.ndarray:
    """Что из колонок попало в микрофон."""
    delay = int(spec.echo_delay_ms / 1000 * RATE)
    if profile == "off":
        reverb_ir(spec.echo_rt60_s, rng)  # тот же расход случайных чисел, что у `normal`
        return np.zeros(len(system), dtype=np.float32)
    if profile != "hard":
        leak = fftconvolve(system, reverb_ir(spec.echo_rt60_s, rng))[: len(system)].astype(np.float32)
        leak = np.concatenate([np.zeros(delay, dtype=np.float32), leak])[: len(system)]
        return leak * 10 ** (-spec.echo_atten_db / 20)
    hard = np.random.default_rng(abs(hash_seed(f"{seed}:hard-echo", spec.index)))
    played = loudspeaker(system, drive=LOUDSPEAKER_DRIVE)  # пики сжимаются на ~3 дБ
    atten = 6.0 + (spec.echo_atten_db - 10.0) * 8.0 / 16.0
    half = len(system) // 2
    out = np.zeros(len(system), dtype=np.float32)
    for part, (lo, hi) in enumerate(((0, half), (half, len(system)))):
        ir = reverb_ir(spec.echo_rt60_s if part == 0 else hard.uniform(0.15, 0.35), hard)
        shift = delay + (0 if part == 0 else int(0.015 * RATE))
        wet = fftconvolve(played, ir)[: len(system)].astype(np.float32)
        wet = np.concatenate([np.zeros(shift, dtype=np.float32), wet])[: len(system)]
        out[lo:hi] = wet[lo:hi]
    return out * 10 ** (-atten / 20)


def render(plan: scenario.Plan, load: Callable[[str], np.ndarray], folder: Path, seed: int | str,
           echo_profile: str = "normal") -> dict:
    """Записать папку встречи. `load(key)` — звук клипа (float32, 16 кГц)."""
    spec = plan.spec
    rng = np.random.default_rng(abs(hash_seed(seed, spec.index)))
    gains = {p.pid: 10 ** (rng.uniform(-3, 3) / 20) for p in plan.people}
    owner_items, remote_items = [], []
    for turn in plan.turns:
        for p in turn.placements:
            item = (p.start, load(p.clip), gains[turn.speaker])
            (owner_items if turn.speaker == scenario.OWNER else remote_items).append(item)
    remote = _place(plan.length, remote_items)
    system = agc(opus_roundtrip(remote, spec.codec_kbps), spec.agc_db)
    system = system + room_noise(len(system), -72.0, rng)  # шум линии: ровных нулей в звонке нет
    owner = _place(plan.length, owner_items)
    mic_world = owner + room_noise(len(owner), -58.0, rng)
    if spec.echo:
        # Колонки → микрофон: то, что слышно в звонке, с задержкой, ослаблением и комнатой.
        mic_world = mic_world + echo_leak(system, spec, rng, echo_profile, seed)
    drift = spec.drift_s_per_hour / 3600.0
    mic = resample_clock(mic_world, drift, spec.mic_offset_s)
    folder.mkdir(parents=True, exist_ok=True)
    write_pcm16(folder / "mic.wav", mic)
    write_pcm16(folder / "system.wav", system)
    session = f"bench-{spec.index:02d}"
    with (folder / "sync.jsonl").open("w", encoding="utf-8") as handle:
        for line in sync_lines(len(mic), len(system), drift, spec.mic_offset_s, session):
            handle.write(json.dumps(line, ensure_ascii=False) + "\n")
    if plan.ribbon:
        with (folder / "speaker-timeline.jsonl").open("w", encoding="utf-8") as handle:
            for event in plan.ribbon:
                handle.write(json.dumps(event, ensure_ascii=False) + "\n")
    duration = max(len(mic), len(system)) / RATE
    (folder / "manifest.json").write_text(json.dumps(manifest(plan, duration), ensure_ascii=False, indent=2),
                                          encoding="utf-8")
    return {"mic_seconds": len(mic) / RATE, "system_seconds": len(system) / RATE}


def hash_seed(seed: int | str, index: int) -> int:
    import hashlib

    return int.from_bytes(hashlib.sha256(f"{seed}:render:{index}".encode()).digest()[:8], "big") >> 1
