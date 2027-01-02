from __future__ import annotations

import json
import os
import subprocess
import sys
import tempfile
import time
import wave
from pathlib import Path
from typing import Any

from .audio import add_noise_floor
from .backends import BackendMissing, _PinnedLoad, load_with_hub_fallback
from .catalog import bundled_binary_problem, fluidaudio_binary_path
from .diarization import partition_turns
from .fluid_models import ModelsUnavailable, ensure as ensure_fluid_models, ensure_binary as ensure_fluid_binary
from .models import Diarization, SpeakerTurn
from .exiting import exit_after_flush


def _write_json(path: Path, payload: dict[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    descriptor, temporary = tempfile.mkstemp(
        prefix=f".{path.name}-", suffix=".tmp", dir=path.parent
    )
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as handle:
            json.dump(payload, handle, ensure_ascii=False, indent=2)
            handle.write("\n")
        os.replace(temporary, path)
    except Exception:
        try:
            os.unlink(temporary)
        except FileNotFoundError:
            pass
        raise


def _fluid_binary(config: dict[str, Any]) -> Path:
    path = fluidaudio_binary_path(config.get("binary"))
    if path is None and not config.get("binary"):
        try:
            path = ensure_fluid_binary(offline=bool(config.get("offline", False)))
        except ModelsUnavailable as error:
            raise BackendMissing(str(error)) from error
    if path is None:
        raise FileNotFoundError(
            "Не найден fluidaudiocli. Укажите --fluidaudio-bin или установите "
            "бинарник в bin/macos-arm64/fluidaudiocli внутри скилла"
        )
    problem = bundled_binary_problem(path)
    if problem:
        raise RuntimeError(problem)
    return path


def _run_sortformer(
    audio_path: Path,
    config: dict[str, Any],
    progress_path: Path,
) -> Diarization:
    try:
        from mlx_audio.vad import load
    except ImportError as error:
        raise BackendMissing(
            "Диаризация Sortformer требует mlx-audio на Apple Silicon"
        ) from error

    started = time.monotonic()
    _write_json(progress_path, {"stage": "loading", "completed": 0})
    pinned = _PinnedLoad(str(config["model_name"]))
    model = load_with_hub_fallback(
        # Path, а не str: MLX узнаёт семейство по имени репозитория в пути.
        lambda: load(pinned.path() or str(config["model_name"])),
        offline=bool(config.get("offline", False)),
        label="Sortformer",
    )
    _write_json(progress_path, {"stage": "loaded", "completed": 0})
    with wave.open(str(audio_path), "rb") as source:
        duration = source.getnframes() / source.getframerate()
    chunk_seconds = float(config.get("chunk_seconds", 30.0))
    total = max(1, int((duration + chunk_seconds - 1e-9) // chunk_seconds))
    raw_turns: list[SpeakerTurn] = []
    for index, output in enumerate(
        model.generate_stream(
            str(audio_path),
            chunk_duration=chunk_seconds,
            threshold=float(config.get("threshold", 0.4)),
            min_duration=float(config.get("min_duration", 0.25)),
            merge_gap=float(config.get("merge_gap", 0.2)),
        ),
        start=1,
    ):
        raw_turns.extend(
            SpeakerTurn(float(item.start), float(item.end), (str(item.speaker),))
            for item in output.segments
        )
        _write_json(
            progress_path,
            {"stage": "inference", "completed": index, "total": total},
        )
    turns = partition_turns(raw_turns)
    return Diarization(
        model=str(config["model_name"]),
        elapsed_seconds=time.monotonic() - started,
        turns=turns,
        metadata={
            "backend": "sortformer",
            "process_isolated": True,
            "threshold": float(config.get("threshold", 0.4)),
            "chunk_seconds": chunk_seconds,
            "max_speakers": 4,
            "weights": pinned.metadata(),
            "raw_turns": [turn.to_dict() for turn in raw_turns],
        },
    )


def _run_fluidaudio(
    audio_path: Path,
    config: dict[str, Any],
    progress_path: Path,
    result_path: Path,
) -> Diarization:
    binary = _fluid_binary(config)
    output_path = result_path.with_name("fluidaudio-output.json")
    threshold = float(config.get("threshold", 0.7))
    started = time.monotonic()
    _write_json(progress_path, {"stage": "loading", "completed": 0})
    # Модели ставим сами и с закреплённой ревизии: иначе бинарник скачал бы
    # последний коммит репозитория, а мерили мы конкретный.
    try:
        ensure_fluid_models(offline=bool(config.get("offline", False)))
    except ModelsUnavailable as error:
        raise BackendMissing(str(error)) from error
    # Правка Mostik: полная тишина между репликами дробит один голос на несколько.
    noisy_path = result_path.with_name("fluidaudio-input.wav")
    command = [
        str(binary),
        "process",
        str(add_noise_floor(audio_path, noisy_path)),
        "--mode",
        "offline",
        "--threshold",
        str(threshold),
        "--output",
        str(output_path),
    ]
    # Известное число голосов — подсказка модели, а не только выбор backend:
    # на записях вдвоём число угадано в 95% против 82% без неё
    # (experiments/diarization-natural).
    if config.get("num_speakers"):
        command += ["--num-speakers", str(int(config["num_speakers"]))]
    elif config.get("max_speakers"):
        # Правка Mostik: верхняя граница числа голосов (участники по календарю) — подсказка,
        # которая не заставляет модель делить голос, если людей пришло меньше.
        command += ["--max-speakers", str(int(config["max_speakers"]))]
    embeddings_path = config.get("embeddings_path")
    exported = result_path.with_name("fluidaudio-embeddings.json")
    if embeddings_path:
        # Правка Mostik: векторы голосов того же прогона — для уверенности меток и голосовой
        # памяти, без второй диаризации. Пишутся вне папки результата (её путь задаёт вызывающий).
        command += ["--export-embeddings", str(exported)]
    process = subprocess.Popen(
        command,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    heartbeat = 0
    try:
        while process.poll() is None:
            heartbeat += 1
            _write_json(
                progress_path,
                {"stage": "inference", "completed": heartbeat, "total": None},
            )
            time.sleep(1.0)
        stdout, stderr = process.communicate()
    except BaseException:
        if process.poll() is None:
            process.terminate()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
        raise
    finally:
        noisy_path.unlink(missing_ok=True)
    if process.returncode != 0:
        detail = stderr.strip() or stdout.strip() or f"код {process.returncode}"
        raise RuntimeError(f"FluidAudio завершился с ошибкой: {detail}")
    payload = json.loads(output_path.read_text(encoding="utf-8"))
    raw_turns = [
        SpeakerTurn(
            float(item["startTimeSeconds"]),
            float(item["endTimeSeconds"]),
            (str(item["speakerId"]),),
        )
        for item in payload.get("segments", [])
        if float(item["endTimeSeconds"]) > float(item["startTimeSeconds"])
    ]
    turns = partition_turns(raw_turns)
    if embeddings_path:
        write_embeddings(Path(embeddings_path), payload, exported, threshold)
    quality_scores = [
        float(item["qualityScore"])
        for item in payload.get("segments", [])
        if item.get("qualityScore") is not None
    ]
    return Diarization(
        model="FluidAudio Community-1 offline",
        elapsed_seconds=time.monotonic() - started,
        turns=turns,
        metadata={
            "backend": "fluidaudio",
            "process_isolated": True,
            "threshold": threshold,
            "num_speakers": config.get("num_speakers"),
            "max_speakers": None if config.get("num_speakers") else config.get("max_speakers"),
            "reported_speaker_count": int(payload.get("speakerCount", len({speaker for turn in raw_turns for speaker in turn.speakers}))),
            "processing_seconds": payload.get("processingTimeSeconds"),
            "average_quality_score": (
                sum(quality_scores) / len(quality_scores) if quality_scores else None
            ),
            "raw_turns": [turn.to_dict() for turn in raw_turns],
        },
    )


EMBEDDINGS_SCHEMA = "mostik.diarization-embeddings"


def _vector(values: Any) -> list[float] | None:
    try:
        vector = [round(float(x), 5) for x in values]
    except (TypeError, ValueError):
        return None
    return vector or None


def write_embeddings(target: Path, payload: dict[str, Any], exported: Path, threshold: float) -> None:
    """Правка Mostik: центры голосов и векторы окон FluidAudio → компактный JSON с правами 0600.

    `centroids` — вектор каждого голоса (`speakerId` FluidAudio), `segments` — его отрезки,
    `windows` — векторы окон сегментации (10 с, шаг 2 с) с отрезком активности и голосом.
    Номер кластера окна `k` у FluidAudio — голос `S{k+1}`. Сбой выгрузки не роняет диаризацию.
    """
    centroids: dict[str, list[float]] = {}
    segments = []
    for item in payload.get("segments", []):
        speaker = str(item.get("speakerId"))
        vector = _vector(item.get("embedding") or [])
        if vector and speaker not in centroids:
            centroids[speaker] = vector
        segments.append({"start": float(item["startTimeSeconds"]), "end": float(item["endTimeSeconds"]),
                         "speaker": speaker, "quality": item.get("qualityScore")})
    windows = []
    try:
        raw = json.loads(exported.read_text(encoding="utf-8")) if exported.is_file() else []
    except (OSError, ValueError):
        raw = []
    for item in raw if isinstance(raw, list) else []:
        vector = _vector(item.get("embedding256") or [])
        if vector is None or item.get("cluster") is None:
            continue
        windows.append({"start": float(item.get("startTime", 0.0)), "end": float(item.get("endTime", 0.0)),
                        "speaker": f"S{int(item['cluster']) + 1}", "vector": vector})
    try:
        exported.unlink()
    except OSError:
        pass
    target.parent.mkdir(parents=True, exist_ok=True)
    descriptor, temporary = tempfile.mkstemp(prefix=f".{target.name}-", suffix=".tmp", dir=target.parent)
    try:
        with os.fdopen(descriptor, "w", encoding="utf-8") as handle:
            json.dump({"schema": EMBEDDINGS_SCHEMA, "version": 1, "threshold": threshold,
                       "centroids": centroids, "segments": segments, "windows": windows}, handle)
        os.chmod(temporary, 0o600)
        os.replace(temporary, target)
    except Exception:
        try:
            os.unlink(temporary)
        except FileNotFoundError:
            pass


def main(argv: list[str] | None = None) -> int:
    arguments = list(sys.argv[1:] if argv is None else argv)
    if len(arguments) != 3:
        print("Ожидались request.json, result.json и progress.json", file=sys.stderr)
        return 2
    request_path, result_path, progress_path = map(Path, arguments)
    try:
        payload = json.loads(request_path.read_text(encoding="utf-8"))
        config = dict(payload["config"])
        audio_path = Path(payload["audio_path"])
        backend = str(payload.get("backend", "sortformer"))
        if bool(config.get("offline", False)):
            os.environ.setdefault("HF_HUB_OFFLINE", "1")
            os.environ.setdefault("TRANSFORMERS_OFFLINE", "1")
        if backend == "sortformer":
            diarization = _run_sortformer(audio_path, config, progress_path)
        elif backend == "fluidaudio":
            diarization = _run_fluidaudio(
                audio_path,
                config,
                progress_path,
                result_path,
            )
        else:
            raise ValueError(f"Неизвестный backend диаризации: {backend}")
        _write_json(result_path, diarization.to_dict())
    except BackendMissing as error:
        print(str(error), file=sys.stderr)
        return 3
    except Exception as error:
        print(f"Диаризация завершилась с ошибкой: {error}", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    exit_after_flush(main())
