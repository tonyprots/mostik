"""Отпечаток голоса владельца из его же диктовок (ASR-5). Опция, выключена по умолчанию.

Зачем: в режиме комнаты одна дорожка — микрофон — делится по голосам, и «Я» там не размечено.
Если в Настройках включено «Узнавать мой голос по диктовкам», движок после диктовки считает вектор
голоса (та же модель WeSpeaker из FluidAudio, что у разделения встреч) и держит средний вектор
владельца. На очной встрече метка, чей голос с ним совпал, становится «Я».

Что хранится — `<MOSTIK_HOME>/voices/owner.json` (папка 0700, файл 0600): до `MAX_SAMPLES`
векторов по 256 чисел и сколько секунд речи за каждым. Звук диктовки не сохраняется: временный WAV
живёт в папке `mostik-voices-*` только на время расчёта. Выключение опции удаляет файл
(`forget`). «Забыть всех» и «Стереть отпечатки» стирают и его (он лежит в `voices/`); расчёт,
начатый до стирания, образец не запишет (эпоха `voices.epoch`). Опция при этом остаётся
включённой — отпечаток наберётся заново со следующих диктовок. Голос собеседников сюда не попадает: учимся только на диктовке — это всегда сам владелец.

Пороги сверены на стенде встреч (`docs/bench-meetings.md`, раздел «Голос владельца»).
"""

from __future__ import annotations

import json
import os
import subprocess
import time
import wave
from pathlib import Path
from typing import Any, Callable

from .paths import mostik_home

SCHEMA = "mostik.owner-voice"
VERSION = 1
MODEL = "fluidaudio-wespeaker-v2-256"
# Диктовка короче — вектор шумный, не учимся.
MIN_SPEECH_SECONDS = 4.0
# Образцов не больше: новый вытесняет самый старый.
MAX_SAMPLES = 20
# Учимся не чаще: расчёт вектора — прогон FluidAudio на клипе, пусть и короткий.
LEARN_EVERY_S = 300.0
# После стольких образцов учимся реже: отпечаток уже устоялся.
SETTLED_SAMPLES = 8
SETTLED_EVERY_S = 3600.0
# Метка встречи — «Я», если косинус её центра с отпечатком не ниже порога и опережает следующую метку.
# Стенд (очные встречи, отпечаток по записям, которых нет во встрече): владелец 0,60–0,79, чужой голос
# до 0,53 — порог между ними, запас у своего голоса мал (docs/bench-meetings.md, ASR-5).
MATCH_THRESHOLD = 0.6
MATCH_MARGIN = 0.15
# Отпечаток используется, только когда за ним столько секунд речи: на стенде отпечаток из ~10 с
# отложенных записей однажды совпал с чужим голосом (0,77), а верные набирали от 11 до 27 с.
MIN_PRINT_SECONDS = 15.0
ME = "Я"


def store_path(root: Path | None = None) -> Path:
    return (Path(root) if root else mostik_home() / "voices") / "owner.json"


def load(root: Path | None = None) -> dict[str, Any] | None:
    try:
        data = json.loads(store_path(root).read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    if not isinstance(data, dict) or data.get("schema") != SCHEMA or not isinstance(data.get("samples"), list):
        return None
    return data


def vector(root: Path | None = None, *, min_seconds: float = MIN_PRINT_SECONDS) -> list[float] | None:
    """Отпечаток владельца — среднее образцов, взвешенное по секундам речи.

    Нет образцов или речи за ними меньше `min_seconds` (отпечаток ещё не устоялся) — None.
    """
    from .voice_evidence import mean

    data = load(root)
    if not data:
        return None
    samples = [(s["vector"], float(s.get("seconds") or 1.0)) for s in data["samples"]
               if s.get("model") == MODEL and s.get("vector")]
    if sum(seconds for _, seconds in samples) < min_seconds:
        return None
    return mean(samples)


def status(root: Path | None = None) -> dict[str, Any]:
    data = load(root) or {"samples": []}
    samples = data["samples"]
    return {"samples": len(samples), "seconds": round(sum(float(s.get("seconds") or 0) for s in samples), 1),
            "updated": data.get("updated")}


def add_sample(values: list[float], seconds: float, root: Path | None = None, *, now: float | None = None,
               since: int | None = None) -> dict | None:
    """Новый образец. `since` — эпоха голосовой памяти до расчёта: если с тех пор стёрли отпечатки
    («Забыть всех», «Стереть отпечатки»), образец не пишется и возвращается None."""
    from .voices import LOCK, _write_private, current, normalize

    with LOCK:  # под тем же замком, что и стирание: запись либо до него (сотрётся), либо откажется
        if not current(since):
            return None
        data = load(root) or {"schema": SCHEMA, "version": VERSION, "samples": []}
        data["samples"] = [*data["samples"], {"vector": [round(x, 6) for x in normalize(values)], "model": MODEL,
                                              "seconds": round(float(seconds), 1)}][-MAX_SAMPLES:]
        data["schema"], data["version"] = SCHEMA, VERSION
        data["updated"] = time.strftime("%Y-%m-%dT%H:%M:%S%z", time.localtime(now))
        data["learned_at"] = float(now if now is not None else time.time())
        _write_private(store_path(root), data)
        return status(root)


def forget(root: Path | None = None) -> bool:
    """Выключили опцию — отпечаток стирается целиком."""
    try:
        store_path(root).unlink()
        return True
    except FileNotFoundError:
        return False


def due(root: Path | None = None, *, now: float | None = None) -> bool:
    """Пора ли учиться на следующей диктовке (не чаще `LEARN_EVERY_S`, устоявшийся — реже)."""
    data = load(root)
    if not data:
        return True
    gap = SETTLED_EVERY_S if len(data["samples"]) >= SETTLED_SAMPLES else LEARN_EVERY_S
    try:
        learned = float(data.get("learned_at") or 0)
    except (TypeError, ValueError):
        learned = 0.0  # испорченная отметка — учимся, следующая запись её перепишет
    return (now if now is not None else time.time()) - learned >= gap


# --------------------------------------------------------------------------
# Вектор голоса из клипа
# --------------------------------------------------------------------------


def dominant_vector(fluid_payload: dict[str, Any]) -> tuple[list[float], float] | None:
    """Вывод `fluidaudiocli process` → центр голоса, у которого больше всего речи, и его секунды."""
    seconds: dict[str, float] = {}
    centers: dict[str, list[float]] = {}
    for segment in fluid_payload.get("segments") or []:
        speaker = str(segment.get("speakerId"))
        start, end = float(segment.get("startTimeSeconds", 0)), float(segment.get("endTimeSeconds", 0))
        if end <= start or not segment.get("embedding"):
            continue
        seconds[speaker] = seconds.get(speaker, 0.0) + end - start
        centers.setdefault(speaker, [float(x) for x in segment["embedding"]])
    if not seconds:
        return None
    best = max(seconds, key=lambda key: seconds[key])
    return centers[best], seconds[best]


def fluid_embed(wav: Path, *, timeout: float = 120.0) -> dict[str, Any]:
    """Прогон FluidAudio на клипе: без сети, на CPU, с пониженным приоритетом."""
    from . import fluid_offline, isolation, privacy
    from .voices import MAIN_THRESHOLD, FluidAudioEmbedder

    binary, detail = FluidAudioEmbedder()._resolve()
    if binary is None:
        raise RuntimeError(f"voice model unavailable: {detail}")
    output = wav.with_suffix(".json")
    command = fluid_offline.no_network_prefix() + [
        str(binary), "process", str(wav), "--mode", "offline", "--threshold", str(MAIN_THRESHOLD),
        "--output", str(output), "--compute-units", "cpu-only"]
    prefix = (["/usr/bin/nice", "-n", "10"] if os.path.exists("/usr/bin/nice") else []) + (
        ["/usr/sbin/taskpolicy", "-b"] if os.path.exists("/usr/sbin/taskpolicy") else [])
    env = isolation.child_env(privacy.offline_env())
    subprocess.run(prefix + command, check=True, capture_output=True, timeout=timeout, env=env)
    return json.loads(output.read_text(encoding="utf-8"))


def learn_from_pcm(pcm: bytes, *, sample_rate: int = 16_000, root: Path | None = None,
                   embed: Callable[[Path], dict[str, Any]] = fluid_embed, now: float | None = None,
                   since: int | None = None) -> dict | None:
    """Диктовка (PCM16 моно) → образец отпечатка. Короткая, без речи или отпечатки стёрты после
    `since` (эпоха `voices.epoch()` до расчёта) — None, файл не меняется."""
    if len(pcm) // 2 < MIN_SPEECH_SECONDS * sample_rate:
        return None
    from .voice_evidence import scratch

    with scratch() as folder:
        wav = folder / "dictation.wav"
        with wave.open(str(wav), "wb") as handle:
            handle.setnchannels(1)
            handle.setsampwidth(2)
            handle.setframerate(sample_rate)
            handle.writeframes(pcm)
        found = dominant_vector(embed(wav))
    if found is None or found[1] < MIN_SPEECH_SECONDS:
        return None
    return add_sample(found[0], found[1], root, now=now, since=since)


def learn_from_wav(path: Path, *, root: Path | None = None,
                   embed: Callable[[Path], dict[str, Any]] = fluid_embed, now: float | None = None) -> dict | None:
    """То же для готового WAV (PCM16 моно 16 кГц) — для стенда и тестов."""
    with wave.open(str(path), "rb") as handle:
        rate = handle.getframerate()
        pcm = handle.readframes(handle.getnframes())
    return learn_from_pcm(pcm, sample_rate=rate, root=root, embed=embed, now=now)


# --------------------------------------------------------------------------
# Встреча
# --------------------------------------------------------------------------


def match_label(centroids: dict[str, list[float]], owner: list[float] | None) -> tuple[str, float, float] | None:
    """Метка, чей центр совпал с отпечатком: (метка, косинус, косинус следующей); нет — None."""
    from .voice_evidence import cosine

    if not owner or not centroids:
        return None
    scored = sorted(((cosine(vector, owner), label) for label, vector in centroids.items()), reverse=True)
    best, label = scored[0]
    second = scored[1][0] if len(scored) > 1 else 0.0
    if best < MATCH_THRESHOLD or best - second < MATCH_MARGIN:
        return None
    return label, round(best, 3), round(second, 3)


def mark_room_owner(turns: list[dict[str, Any]], evidence: Any, diarization: list[dict[str, Any]] | None,
                    labels: dict[str, str], owner: list[float] | None) -> dict[str, Any] | None:
    """Очная встреча: реплики метки с голосом владельца становятся «Я».

    `labels` — `{сырой id диаризации: «Собеседник N»}`. Исходная метка остаётся в `label`, видимое
    имя — «Я», источник — `speaker_name_source: "owner_voice"`. Возвращает `{label, score, second}`
    или None, если совпадения нет. Вызывающий записывает решение и в `speaker_names[label] = "Я"`
    (источник `owner_voice`): так метка в окне встречи — «Я», а не безымянный собеседник, и
    правка имени или «Убрать имя» работают как у любой метки.
    """
    if evidence is None or not diarization or not owner:
        return None
    centroids = {labels[raw]: vector for raw, vector in evidence.label_centroids(diarization).items() if raw in labels}
    found = match_label(centroids, owner)
    if found is None:
        return None
    label, score, second = found
    for turn in turns:
        parts = str(turn.get("label") or "").split(" + ")
        if turn.get("source") != "mic" or label not in parts:
            continue
        if len(parts) > 1:
            # Перекрытие с владельцем: «Я + Собеседник 2» — проверку не снимаем, спорная часть другая.
            names = str(turn.get("speaker") or "").split(" + ")
            if len(names) == len(parts):
                turn["speaker"] = " + ".join(ME if part == label else name for part, name in zip(parts, names))
            continue
        turn["speaker"] = ME
        turn["speaker_name_source"] = "owner_voice"
        turn.pop("review", None)
        turn.pop("review_reason", None)
        turn.pop("speaker_alternatives", None)
    return {"label": label, "score": score, "second": second}

