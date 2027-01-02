"""Отпечаток голоса для голосовой памяти: ReDimNet2 B3 (ONNX, 192 числа).

Делит встречу на голоса по-прежнему FluidAudio со своей моделью WeSpeaker. Её векторы годятся, чтобы
различить голоса внутри одной записи, но хуже узнают человека на другой встрече: другой микрофон, сжатие,
шум. ReDimNet2 в замере пропускала знакомых в несколько раз реже при той же доле ложных узнаваний
(docs/voice-memory.md, «Насколько это точно»).

Модель качает приложение вместе с разделением по голосам (`models_manifest.json`, `speaker-voice`);
считается на этом Mac, сеть не нужна. Нет модели или дорожка не в нашем формате — `voices.listen` берёт
векторы FluidAudio, как раньше.
"""
from __future__ import annotations

import wave
from pathlib import Path
from typing import TYPE_CHECKING, Any

if TYPE_CHECKING:
    from .voices import Spans

KEY = "speaker-voice"
LABEL = "ReDimNet2 B3"
# Перевод официальных весов PalabraAI/redimnet2 (MIT) в ONNX. Веса сверены с независимым переводом тех же
# весов в MLX (causal/redimnet2-b3-vb2-vox2-cnc2-lm-mlx): совпали все слои, кроме слитых при переводе.
REPO = "Kong-77/ReDimNet2-B3-B6-ONNX"
REVISION = "96f844aec2acc0864a9e13e9bd88a2e3e3144276"
FILE = "b3.onnx"
MODEL_ID = "redimnet2-b3-192"
RATE = 16_000
CHUNK_S = 6.0
MIN_CHUNK_S = 3.0
MAX_CHUNKS = 10
# Тихие куски внутри реплик (паузы, цифровая тишина) сдвигают вектор: убираем всё тише речи на 35 дБ.
BLOCK = 320
QUIET_RATIO = 10 ** (-35 / 20)
# Кусок, не похожий на остальные, — скорее всего чужая реплика под этой меткой.
OUTLIER_COSINE = 0.35


def model_path() -> Path | None:
    """Скачанная модель нужной ревизии; нет или неполная — None."""
    from . import model_store

    spec = next((s for s in model_store.load_manifest() if s.key == KEY), None)
    if spec is None:
        return None
    hub = model_store.hub_dir()
    if model_store.missing_files(spec, hub):
        return None
    return model_store.snapshot_dir(spec, hub) / FILE


def speech(audio: Path, intervals: list[tuple[float, float]]) -> Any:
    """Речь метки одним куском, не больше `MAX_CHUNKS · CHUNK_S`: сначала длинные реплики, без тишины.

    ValueError — дорожка не PCM16 mono 16 кГц.
    """
    import numpy as np

    need = int(MAX_CHUNKS * CHUNK_S * RATE)
    parts, total = [], 0
    with wave.open(str(audio), "rb") as handle:
        if (handle.getnchannels(), handle.getsampwidth(), handle.getframerate()) != (1, 2, RATE):
            raise ValueError("дорожка не PCM16 mono 16 кГц")
        frames = handle.getnframes()
        for start, end in sorted(intervals, key=lambda item: item[0] - item[1]):
            first = max(0, int(start * RATE))
            count = min(frames, int(end * RATE)) - first
            if count < BLOCK:
                continue
            handle.setpos(first)
            samples = np.frombuffer(handle.readframes(min(count, need)), dtype="<i2").astype(np.float32) / 32768.0
            blocks = samples[: len(samples) - len(samples) % BLOCK].reshape(-1, BLOCK)
            level = np.sqrt(np.mean(np.square(blocks), axis=1))
            voiced = blocks[level > max(float(np.quantile(level, 0.9)) * QUIET_RATIO, 1e-4)].reshape(-1)
            parts.append(voiced)
            total += len(voiced)
            if total >= need:
                break
    return np.concatenate(parts)[:need] if parts else np.zeros(0, np.float32)


def chunks(samples: Any) -> list[Any]:
    size, least = int(CHUNK_S * RATE), int(MIN_CHUNK_S * RATE)
    return [piece for start in range(0, len(samples), size) if len(piece := samples[start:start + size]) >= least]


def center(vectors: Any) -> Any:
    """Среднее нормированных векторов; кусок, далёкий от остальных, не учитывается."""
    import numpy as np

    unit = vectors / np.maximum(np.linalg.norm(vectors, axis=1, keepdims=True), 1e-9)
    mean = unit.mean(axis=0)
    if len(unit) >= 3:
        close = unit @ (mean / max(float(np.linalg.norm(mean)), 1e-9)) >= OUTLIER_COSINE
        if close.any():
            mean = unit[close].mean(axis=0)
    return mean / max(float(np.linalg.norm(mean)), 1e-9)


def embed(path: Path, audio: Path, spans: "Spans") -> dict[str, list[float]]:
    """`{метка: отпечаток}`; метке без внятной речи отпечатка нет. Ошибка чтения дорожки — исключение."""
    import numpy as np
    import onnxruntime as ort

    options = ort.SessionOptions()
    options.intra_op_num_threads = 2
    session = ort.InferenceSession(str(path), options, providers=["CPUExecutionProvider"])
    name = session.get_inputs()[0].name
    result = {}
    for label, intervals in spans.items():
        pieces = chunks(speech(audio, intervals))
        if pieces:
            vectors = np.stack([session.run(None, {name: piece[None]})[0][0] for piece in pieces])
            result[label] = [float(x) for x in center(vectors)]
    return result
