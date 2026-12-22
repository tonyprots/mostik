"""Открытая русская речь из кэша Hugging Face: Common Voice 17 ru и FLEURS ru_ru (тестовые части).

Ничего не скачивается: читаем то, что уже лежит в `~/.cache/huggingface/hub` (или `$HF_HOME/hub`).

- Common Voice 17 (`fsicoli/common_voice_17_0`, `transcript/ru/test.tsv` + `audio/ru/test/ru_test_0.tar`):
  у каждой записи есть `client_id` — по нему один синтетический участник = один настоящий голос.
- FLEURS (`google/fleurs`, `data/ru_ru/test.tsv` + `audio/test.tar.gz`): в версии на Hugging Face
  нет идентификатора диктора, только пол. Поэтому FLEURS идёт только на дорожку микрофона
  («Я») как добивка длинных реплик: «Я» определяется дорожкой, а не голосом, и смешение
  дикторов FLEURS на микрофоне метрики не искажает (в режиме звонка микрофон не делится по голосам).

Клипы декодируются ffmpeg в PCM16 16 кГц моно, тишина по краям срезается по энергии, громкость
выравнивается. Кэш клипов — `engine/bench/out/meeting-bench/clips/` (в .gitignore).
"""
from __future__ import annotations

import csv
import hashlib
import os
import subprocess
import tarfile
from dataclasses import dataclass
from pathlib import Path
from typing import Iterable

import numpy as np

RATE = 16_000
CV_REPO = "datasets--fsicoli--common_voice_17_0"
FLEURS_REPO = "datasets--google--fleurs"
# Короткая реплика: не больше трёх слов и короче двух секунд после обрезки тишины.
SHORT_WORDS = 3
SHORT_SECONDS = 2.0
TARGET_RMS_DBFS = -24.0


@dataclass(frozen=True)
class Utterance:
    """Строка индекса датасета: что за запись, кто говорит, какой текст."""

    key: str  # cv:<имя файла> | fleurs:<имя файла>
    dataset: str  # cv | fleurs
    member: str  # имя внутри архива
    speaker: str  # client_id (CV) или "fleurs" (диктор неизвестен)
    text: str
    gender: str  # male | female | ""

    @property
    def words(self) -> int:
        return len(self.text.split())


@dataclass(frozen=True)
class Clip:
    """Готовый клип: обрезанный и выровненный по громкости звук на диске."""

    key: str
    dataset: str
    speaker: str
    text: str
    path: Path
    duration: float

    @property
    def short(self) -> bool:
        return len(self.text.split()) <= SHORT_WORDS and self.duration < SHORT_SECONDS


def hub_dir() -> Path:
    base = os.environ.get("HF_HOME")
    return (Path(base) / "hub") if base else Path.home() / ".cache" / "huggingface" / "hub"


def _snapshot(repo: str) -> Path | None:
    root = hub_dir() / repo / "snapshots"
    if not root.is_dir():
        return None
    for snap in sorted(root.iterdir()):
        if snap.is_dir():
            return snap
    return None


def cv_paths() -> tuple[Path, Path] | None:
    snap = _snapshot(CV_REPO)
    if snap is None:
        return None
    tsv, tar = snap / "transcript" / "ru" / "test.tsv", snap / "audio" / "ru" / "test" / "ru_test_0.tar"
    return (tsv, tar) if tsv.is_file() and tar.is_file() else None


def fleurs_paths() -> tuple[Path, Path] | None:
    snap = _snapshot(FLEURS_REPO)
    if snap is None:
        return None
    base = snap / "data" / "ru_ru"
    tsv, tar = base / "test.tsv", base / "audio" / "test.tar.gz"
    return (tsv, tar) if tsv.is_file() and tar.is_file() else None


def available() -> bool:
    return cv_paths() is not None and fleurs_paths() is not None


def _gender(raw: str) -> str:
    raw = (raw or "").lower()
    if raw.startswith("female"):
        return "female"
    if raw.startswith("male"):
        return "male"
    return ""


def load_cv() -> list[Utterance]:
    found = cv_paths()
    if found is None:
        return []
    with found[0].open(encoding="utf-8", newline="") as handle:
        rows = list(csv.DictReader(handle, delimiter="\t", quoting=csv.QUOTE_NONE))
    return [Utterance(f"cv:{row['path']}", "cv", f"ru_test_0/{row['path']}", row["client_id"],
                      " ".join(row["sentence"].split()), _gender(row.get("gender", "")))
            for row in rows if row.get("sentence", "").strip()]


def load_fleurs() -> list[Utterance]:
    found = fleurs_paths()
    if found is None:
        return []
    items = []
    with found[0].open(encoding="utf-8") as handle:
        for line in handle:
            parts = line.rstrip("\n").split("\t")
            if len(parts) < 7 or not parts[2].strip():
                continue
            items.append(Utterance(f"fleurs:{parts[1]}", "fleurs", f"test/{parts[1]}", "fleurs",
                                   " ".join(parts[2].split()), _gender(parts[6])))
    return items


# --- звук ----------------------------------------------------------------------------------


def decode(data: bytes) -> np.ndarray:
    """Любой формат (mp3, float WAV) → float32 16 кГц моно через ffmpeg."""
    result = subprocess.run(
        ["ffmpeg", "-nostdin", "-loglevel", "error", "-i", "pipe:0", "-ac", "1", "-ar", str(RATE),
         "-f", "s16le", "pipe:1"], input=data, capture_output=True, check=True)
    return np.frombuffer(result.stdout, dtype="<i2").astype(np.float32) / 32768.0


MIN_RUN_FRAMES = 4  # 80 мс: щелчок мыши и затравка mp3-декодера короче


def trim(audio: np.ndarray, pad: float = 0.05) -> np.ndarray:
    """Срезать тишину по краям по энергии кадров 20 мс.

    Порог — на 30 дБ ниже громких кадров (95-й перцентиль), но не ниже −50 дБFS. Края — первый
    и последний отрезок выше порога длиной от 80 мс: одиночные щелчки в начале и конце записей
    Common Voice иначе растягивали «речь» эталона на секунду тишины.
    """
    hop = RATE // 50
    frames = len(audio) // hop
    if frames == 0:
        return audio
    rms = np.sqrt((audio[: frames * hop].reshape(frames, hop) ** 2).mean(axis=1) + 1e-12)
    db = 20 * np.log10(rms)
    threshold = max(-50.0, float(np.percentile(db, 95)) - 30.0)
    voiced = db > threshold
    runs: list[tuple[int, int]] = []
    start = None
    for index, flag in enumerate([*voiced, False]):
        if flag and start is None:
            start = index
        elif not flag and start is not None:
            if index - start >= MIN_RUN_FRAMES:
                runs.append((start, index))
            start = None
    if not runs:
        return audio[:0]
    first = max(0, runs[0][0] * hop - int(pad * RATE))
    last = min(len(audio), runs[-1][1] * hop + int(pad * RATE))
    return audio[first:last]


def level(audio: np.ndarray, target_dbfs: float = TARGET_RMS_DBFS) -> np.ndarray:
    rms = float(np.sqrt(np.mean(audio ** 2) + 1e-12))
    gain = 10 ** (target_dbfs / 20) / rms
    out = audio * gain
    peak = float(np.max(np.abs(out))) if out.size else 0.0
    return out * (0.95 / peak) if peak > 0.95 else out


def write_pcm16(path: Path, audio: np.ndarray) -> None:
    import wave

    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(".tmp")
    with wave.open(str(tmp), "wb") as handle:
        handle.setnchannels(1)
        handle.setsampwidth(2)
        handle.setframerate(RATE)
        handle.writeframes((np.clip(audio, -1, 1) * 32767).astype("<i2").tobytes())
    tmp.replace(path)


def read_pcm16(path: Path) -> np.ndarray:
    import wave

    with wave.open(str(path), "rb") as handle:
        return np.frombuffer(handle.readframes(handle.getnframes()), dtype="<i2").astype(np.float32) / 32768.0


def clip_path(cache: Path, key: str) -> Path:
    dataset, name = key.split(":", 1)
    return cache / dataset / (Path(name).stem + ".wav")


def _store(cache: Path, utterance: Utterance, data: bytes) -> None:
    audio = trim(decode(data))
    if audio.size < RATE // 4:
        return
    write_pcm16(clip_path(cache, utterance.key), level(audio))


def extract(utterances: Iterable[Utterance], cache: Path) -> None:
    """Достать нужные клипы из архивов в кэш (то, что уже есть, не трогается)."""
    wanted = [u for u in utterances if not clip_path(cache, u.key).is_file()]
    cv = {u.member: u for u in wanted if u.dataset == "cv"}
    fleurs = {u.member: u for u in wanted if u.dataset == "fleurs"}
    if cv:
        found = cv_paths()
        assert found is not None
        with tarfile.open(found[1], "r:") as archive:  # без сжатия: прямой доступ по оглавлению
            for member in archive.getmembers():
                if member.name in cv:
                    _store(cache, cv[member.name], archive.extractfile(member).read())
    if fleurs:
        found = fleurs_paths()
        assert found is not None
        left = dict(fleurs)
        with tarfile.open(found[1], "r|gz") as archive:  # gzip: один проход потоком
            for member in archive:
                if member.name in left:
                    _store(cache, left.pop(member.name), archive.extractfile(member).read())
                    if not left:
                        break


def load_clip(cache: Path, utterance: Utterance) -> Clip | None:
    path = clip_path(cache, utterance.key)
    if not path.is_file():
        return None
    frames = (path.stat().st_size - 44) // 2
    return Clip(utterance.key, utterance.dataset, utterance.speaker, utterance.text, path, frames / RATE)


def speaker_tag(client_id: str) -> str:
    """Короткий устойчивый идентификатор голоса для эталона (client_id CV и так псевдоним)."""
    return "cv-" + hashlib.sha256(client_id.encode()).hexdigest()[:10]
