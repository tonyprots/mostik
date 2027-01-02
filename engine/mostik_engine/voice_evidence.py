"""Векторы голосов основного прогона диаризации (ASR-3, ASR-2).

FluidAudio при разделении системной дорожки и так считает вектор голоса (WeSpeaker, 256 чисел)
для каждого окна сегментации и центр каждого голоса. transcriber по просьбе движка выгружает их
(`--diarization-embeddings`, правка в `vendor_transcriber`). Этим пользуются:

- голосовая память (`voices.remember_meeting`) — вектор метки берётся из того же прогона, второй
  диаризации с другим порогом нет (`PrecomputedEmbedder`);
- уверенность меток (`speaker_confidence`) — независимый от отрезков сигнал: насколько голос
  реплики ближе к центру своей метки, чем к чужим, и не слились ли в метке два голоса.

Векторы — биометрия, поэтому файл живёт только во временной папке `mostik-voices-*` на время
расшифровки (её стирает и «Стереть отпечатки», если движок убили) и в папку встречи не попадает.
"""

from __future__ import annotations

import contextlib
import json
import math
import shutil
import tempfile
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Iterator

SCHEMA = "mostik.diarization-embeddings"
FILE_NAME = "system-embeddings.json"
# Только для стенда и тестов: папка, где файл переживает расшифровку (кладётся туда в конце и
# берётся оттуда в начале, если дорожка взята из прошлого прогона). В продукте всегда None.
BENCH_DIR: Path | None = None


def _normalize(vector: list[float]) -> list[float]:
    norm = math.sqrt(sum(x * x for x in vector))
    return [x / norm for x in vector] if norm > 0 else list(vector)


def cosine(left: list[float], right: list[float]) -> float:
    if not left or len(left) != len(right):
        return 0.0
    dot = sum(a * b for a, b in zip(left, right))
    norm = math.sqrt(sum(a * a for a in left) * sum(b * b for b in right))
    return dot / norm if norm > 0 else 0.0


def mean(vectors: list[tuple[list[float], float]]) -> list[float] | None:
    """Взвешенное среднее нормированных векторов, затем нормировка."""
    total: list[float] | None = None
    weight_sum = 0.0
    for vector, weight in vectors:
        if weight <= 0 or not vector:
            continue
        unit = _normalize(vector)
        total = [w * weight for w in unit] if total is None else [t + w * weight for t, w in zip(total, unit)]
        weight_sum += weight
    return _normalize(total) if total is not None and weight_sum > 0 else None


def _overlap(a_start: float, a_end: float, b_start: float, b_end: float) -> float:
    return max(0.0, min(a_end, b_end) - max(a_start, b_start))


@dataclass
class Window:
    start: float
    end: float
    speaker: str  # голос FluidAudio (S1, S2…), не метка Mostik
    vector: list[float]


@dataclass
class Evidence:
    """Центры голосов, отрезки и векторы окон одного прогона FluidAudio."""

    centroids: dict[str, list[float]]
    segments: list[dict[str, Any]]
    windows: list[Window]
    threshold: float | None = None
    _raw_to_label: dict[str, str] = field(default_factory=dict)

    # --- метки Mostik ------------------------------------------------------------------------

    def bind(self, diarization: list[dict[str, Any]]) -> dict[str, str]:
        """Голос FluidAudio → метка диаризации transcriber (`speaker_1`…) по общему времени.

        transcriber переименовывает голоса и отдаёт речь «призраков» соседям, поэтому номер
        не совпадает; совпадает время.
        """
        shared: dict[str, dict[str, float]] = {}
        for segment in self.segments:
            for turn in diarization:
                seconds = _overlap(segment["start"], segment["end"], turn["start"], turn["end"])
                if seconds <= 0:
                    continue
                for label in turn["speakers"]:
                    bucket = shared.setdefault(segment["speaker"], {})
                    bucket[label] = bucket.get(label, 0.0) + seconds
        self._raw_to_label = {raw: max(labels.items(), key=lambda kv: (kv[1], kv[0]))[0]
                              for raw, labels in shared.items() if labels}
        return dict(self._raw_to_label)

    def label_centroids(self, diarization: list[dict[str, Any]]) -> dict[str, list[float]]:
        """Центр каждой метки transcriber: центры её голосов FluidAudio, взвешенные по секундам."""
        mapping = self._raw_to_label or self.bind(diarization)
        seconds: dict[str, float] = {}
        for segment in self.segments:
            seconds[segment["speaker"]] = seconds.get(segment["speaker"], 0.0) + segment["end"] - segment["start"]
        parts: dict[str, list[tuple[list[float], float]]] = {}
        for raw, label in mapping.items():
            if raw in self.centroids:
                parts.setdefault(label, []).append((self.centroids[raw], seconds.get(raw, 0.0) or 1.0))
        result = {}
        for label, items in parts.items():
            vector = mean(items)
            if vector is not None:
                result[label] = vector
        return result

    def windows_for_label(self, label: str) -> list[Window]:
        return [w for w in self.windows if self._raw_to_label.get(w.speaker) == label]

    def vector_for(self, start: float, end: float, *, min_overlap: float = 0.3) -> tuple[list[float] | None, float]:
        """Голос отрезка: окна, чья активность пересекает его, взвешенные по пересечению.

        Возвращает (вектор, секунды пересечения); окон нет — (None, 0).
        """
        found = []
        for window in self.windows:
            seconds = _overlap(start, end, window.start, window.end)
            if seconds >= min(min_overlap, max(end - start, 0.0) * 0.5):
                found.append((window.vector, seconds))
        if not found:
            return None, 0.0
        return mean(found), sum(seconds for _, seconds in found)

    def fluid_segments(self) -> list[dict[str, Any]]:
        """Отрезки в виде вывода `fluidaudiocli process` — для `voices.label_vectors`."""
        return [{"startTimeSeconds": s["start"], "endTimeSeconds": s["end"], "speakerId": s["speaker"],
                 "embedding": self.centroids.get(s["speaker"])}
                for s in self.segments if self.centroids.get(s["speaker"])]


def load(path: Path | None) -> Evidence | None:
    """Файл, который пишет transcriber; нет файла или он битый — None (тогда сигнал не используется)."""
    if path is None:
        return None
    try:
        payload = json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    if not isinstance(payload, dict) or payload.get("schema") != SCHEMA:
        return None
    try:
        centroids = {str(k): [float(x) for x in v] for k, v in (payload.get("centroids") or {}).items() if v}
        segments = [{"start": float(s["start"]), "end": float(s["end"]), "speaker": str(s["speaker"])}
                    for s in payload.get("segments") or [] if float(s["end"]) > float(s["start"])]
        windows = [Window(float(w["start"]), float(w["end"]), str(w["speaker"]), [float(x) for x in w["vector"]])
                   for w in payload.get("windows") or [] if w.get("vector") and float(w["end"]) > float(w["start"])]
    except (KeyError, TypeError, ValueError):
        return None
    threshold = payload.get("threshold")
    return Evidence(centroids, segments, windows, float(threshold) if threshold is not None else None)


def recompute(audio: Path, target: Path, *, timeout: float = 900.0,
              run: Any = None) -> Evidence | None:
    """Запасной путь: векторов основного прогона нет (дорожка взята готовой из прошлой попытки).

    Один прогон FluidAudio на дорожке с тем же порогом, что у диаризации встречи, с выгрузкой векторов
    окон — тем же кодом transcriber (`write_embeddings`). Результат — в `target` (временная папка
    расшифровки). Не вышло — None: уверенность тогда считается только по отрезкам.
    `run` — для тестов: `(command, env, timeout) → None` вместо subprocess.
    """
    import os
    import subprocess

    from . import fluid_offline, isolation, paths, privacy
    from .voices import MAIN_THRESHOLD, FluidAudioEmbedder

    try:
        paths.setup_import_path()
        binary, detail = FluidAudioEmbedder()._resolve()
        if binary is None:
            raise RuntimeError(f"voice model unavailable: {detail}")
        from audio_transcription.audio import add_noise_floor  # type: ignore
        from audio_transcription.diarization_worker import write_embeddings  # type: ignore

        target = Path(target)
        output, exported = target.with_name("fluid-recompute.json"), target.with_name("fluid-recompute-windows.json")
        noisy = target.with_name("fluid-recompute.wav")
        command = fluid_offline.no_network_prefix() + [
            str(binary), "process", str(add_noise_floor(Path(audio), noisy)), "--mode", "offline",
            "--threshold", str(MAIN_THRESHOLD), "--output", str(output), "--export-embeddings", str(exported),
            "--compute-units", "cpu-only"]
        prefix = (["/usr/bin/nice", "-n", "10"] if os.path.exists("/usr/bin/nice") else []) + (
            ["/usr/sbin/taskpolicy", "-b"] if os.path.exists("/usr/sbin/taskpolicy") else [])
        env = isolation.child_env(privacy.offline_env())
        if run is not None:
            run(prefix + command, env, timeout)
        else:
            subprocess.run(prefix + command, check=True, capture_output=True, timeout=timeout, env=env)
        payload = json.loads(output.read_text(encoding="utf-8"))
        write_embeddings(target, payload, exported, MAIN_THRESHOLD)
        output.unlink(missing_ok=True)
        noisy.unlink(missing_ok=True)
    except Exception as error:  # noqa: BLE001
        from . import crash_report

        crash_report.stderr_line(f"meeting: voice evidence recompute failed — {type(error).__name__}")
        return None
    return load(target)


@contextlib.contextmanager
def scratch() -> Iterator[Path]:
    """Временная папка для векторов на время расшифровки; удаляется при любом исходе.

    Префикс `mostik-voices-`: если движок убьют, «Стереть отпечатки» уберёт брошенное
    (`voices._drop_voice_scratch`), а идущую расшифровку не тронет (`_ACTIVE_SCRATCH`).
    """
    from . import voices

    path = tempfile.mkdtemp(prefix="mostik-voices-")
    voices._ACTIVE_SCRATCH.add(path)
    bench = BENCH_DIR
    try:
        Path(path).chmod(0o700)
        if bench is not None and (Path(bench) / FILE_NAME).is_file():
            shutil.copy2(Path(bench) / FILE_NAME, Path(path) / FILE_NAME)
        yield Path(path)
    finally:
        voices._ACTIVE_SCRATCH.discard(path)
        if bench is not None and (Path(path) / FILE_NAME).is_file():
            Path(bench).mkdir(parents=True, exist_ok=True)
            shutil.copy2(Path(path) / FILE_NAME, Path(bench) / FILE_NAME)
        shutil.rmtree(path, ignore_errors=True)


class PrecomputedEmbedder:
    """`voices.VoiceEmbedder` поверх векторов основного прогона: без второго запуска FluidAudio."""

    model_id = "fluidaudio-wespeaker-v2-256"

    def __init__(self, evidence: Evidence) -> None:
        self.evidence = evidence

    def available(self) -> tuple[bool, str]:
        return True, "векторы основного прогона диаризации"

    def embed(self, audio: Path, spans: dict[str, list[tuple[float, float]]]) -> dict[str, list[float]]:
        from . import voices

        return voices.label_vectors(self.evidence.fluid_segments(), spans)


def two_means(vectors: list[list[float]], *, iterations: int = 12) -> tuple[list[float], list[float], list[int]] | None:
    """Делит векторы одной метки на две группы по косинусу: (центр 1, центр 2, номер группы у каждого).

    Старт — самый далёкий от общего центра вектор и самый далёкий от него. Меньше четырёх
    векторов — None: делить нечего.
    """
    if len(vectors) < 4:
        return None
    units = [_normalize(v) for v in vectors]
    center = mean([(v, 1.0) for v in units])
    if center is None:
        return None
    first = min(range(len(units)), key=lambda i: cosine(units[i], center))
    second = min(range(len(units)), key=lambda i: cosine(units[i], units[first]))
    a, b = units[first], units[second]
    groups = [0] * len(units)
    for _ in range(iterations):
        groups = [0 if cosine(v, a) >= cosine(v, b) else 1 for v in units]
        new_a = mean([(v, 1.0) for v, g in zip(units, groups) if g == 0])
        new_b = mean([(v, 1.0) for v, g in zip(units, groups) if g == 1])
        if new_a is None or new_b is None:
            return None
        if new_a == a and new_b == b:
            break
        a, b = new_a, new_b
    return a, b, groups
