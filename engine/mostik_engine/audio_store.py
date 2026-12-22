"""Дорожки встречи в любом формате хранения (REC-8).

Приложение пишет встречу в WAV (PCM16, 16 кГц, моно), а после удачной расшифровки перекодирует
дорожки в FLAC (`mic.flac`) или Opus в CAF (`mic.caf`). Имена в `recording.segments` манифеста,
в `sync.jsonl` и в команде `meeting` остаются прежними (`mic.wav`, `mic.2.wav`): файл ищется по основе
имени. Всё, что читает звук встречи (повтор расшифровки, «без голосов», голосовая память, стенд),
получает обычный WAV: сжатая дорожка декодируется во временную папку встречи системным
`/usr/bin/afconvert`. Своего декодера FLAC и Opus у движка нет и ffmpeg в сборке нет — новых
зависимостей это не добавляет. Число сэмплов после декодирования то же (FLAC — бит в бит,
Opus/CAF хранит точное число кадров), поэтому метки `sync.jsonl` остаются верными.
"""
from __future__ import annotations

import re
import subprocess
import wave
from pathlib import Path

from . import crash_report, isolation, meeting_cancel

AFCONVERT = "/usr/bin/afconvert"
AFINFO = "/usr/bin/afinfo"
# Порядок предпочтения: WAV — исходник, пока он есть (сбой посреди замены оставляет оба файла).
EXTENSIONS = (".wav", ".flac", ".caf")
COMPRESSED = frozenset({".flac", ".caf"})
AUDIO_RE = re.compile(r"^(mic|system)(\.\d+)?\.(wav|flac|caf)$")
SAMPLE_RATE = 16_000
DECODE_TIMEOUT = 600


class AudioDecodeError(RuntimeError):
    """Сжатую дорожку не удалось декодировать — расшифровка падает с понятной причиной."""

    code = "bad_audio"  # как у нечитаемого звука диктовки: у приложения уже есть фраза для него


def is_audio_name(name: str) -> bool:
    return bool(AUDIO_RE.match(name))


def resolve(path: str | Path | None) -> Path | None:
    """Файл дорожки на диске: имя как есть, иначе та же основа с `.flac` или `.caf`. None — нет звука."""
    if not path:
        return None
    candidate = Path(path)
    if candidate.is_file():
        return candidate
    base = candidate.name[: -len(candidate.suffix)] if candidate.suffix else candidate.name  # `mic.2.wav` → `mic.2`
    for suffix in EXTENSIONS:
        other = candidate.with_name(base + suffix)
        if other != candidate and other.is_file():
            return other
    return None


def is_compressed(path: Path) -> bool:
    return path.suffix.lower() in COMPRESSED


def decode_to_wav(source: Path, target: Path) -> Path:
    """Сжатая дорожка → PCM16 16 кГц моно WAV с 44-байтным заголовком. Ошибка — `AudioDecodeError`.

    `afconvert` пишет WAV со служебным блоком `FLLR` перед данными, а склейка сегментов и починка
    заголовка (`repair_wav_header`) рассчитаны на 44 байта, как у рекордера. Поэтому декодированное
    переписывается каноническим заголовком.
    """
    target.parent.mkdir(parents=True, exist_ok=True)
    raw = target.with_name(f".{target.name}.afconvert")
    for path in (target, raw):
        path.unlink(missing_ok=True)
    command = [AFCONVERT, "-f", "WAVE", "-d", f"LEI16@{SAMPLE_RATE}", "-c", "1", str(source), str(raw)]
    try:
        returncode, stderr = _run_decoder(command)
    except (OSError, subprocess.TimeoutExpired) as error:
        raw.unlink(missing_ok=True)
        raise AudioDecodeError(f"{source.name}: {type(error).__name__}") from error
    except meeting_cancel.MeetingCancelled:
        raw.unlink(missing_ok=True)
        raise
    try:
        if returncode != 0 or not raw.is_file():
            # Сообщение уходит в engine.log и приложению: из вывода afconvert — только признаки,
            # сырой stderr несёт путь к папке встречи с логином.
            detail = crash_report.diagnostic(stderr.decode("utf-8", "replace"))
            raise AudioDecodeError(f"{source.name}: afconvert exit {returncode} {detail}".strip())
        try:
            with wave.open(str(raw), "rb") as reader, wave.open(str(target), "wb") as writer:
                writer.setnchannels(1)
                writer.setsampwidth(2)
                writer.setframerate(SAMPLE_RATE)
                while True:
                    block = reader.readframes(SAMPLE_RATE * 10)
                    if not block:
                        break
                    writer.writeframesraw(block)
        except (wave.Error, EOFError, OSError) as error:
            target.unlink(missing_ok=True)
            raise AudioDecodeError(f"{source.name}: {type(error).__name__}") from error
    finally:
        raw.unlink(missing_ok=True)
    return target


def _run_decoder(command: list[str]) -> tuple[int, bytes]:
    """`afconvert` под токеном отмены встречи (ARCH-4): «Отменить» останавливает и декодирование.

    Своя группа процессов — `CancelToken` шлёт сигнал группе. Отмена пришла — `MeetingCancelled`.
    """
    cancel = meeting_cancel.current()
    if cancel is not None:
        cancel.check()
    process = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                               stderr=subprocess.PIPE, start_new_session=True,
                               env=isolation.tool_env())  # Р4-1: детям — белый список окружения
    if cancel is not None:
        cancel.attach(process)
    try:
        _, stderr = process.communicate(timeout=DECODE_TIMEOUT)
    except subprocess.TimeoutExpired:
        process.kill()
        process.communicate()
        raise
    finally:
        if cancel is not None:
            cancel.detach()
    if cancel is not None:
        cancel.check()
    return process.returncode, stderr or b""


def as_wav(path: str | Path | None, scratch: Path, name: str | None = None) -> Path | None:
    """Путь, который можно читать модулем `wave`: WAV — как есть, сжатая — декодированная копия в `scratch`."""
    actual = resolve(path)
    if actual is None:
        return None
    if not is_compressed(actual):
        return actual
    return decode_to_wav(actual, scratch / (name or f"{actual.stem}.decoded.wav"))


def materialize(payload: dict, scratch: Path) -> dict:
    """Поля `mic` и `system` команды `meeting` → читаемые WAV. Нет файла ни в каком формате — как было."""
    result = dict(payload)
    for track in ("mic", "system"):
        value = payload.get(track)
        if not value:
            continue
        actual = as_wav(value, scratch, f"{track}.decoded.wav")
        if actual is not None:
            result[track] = str(actual)
    return result


def seconds(path: Path) -> float:
    """Длительность дорожки: WAV — по размеру (заголовок 44 байта), сжатая — по `afinfo`."""
    try:
        if not is_compressed(path):
            return max(0, path.stat().st_size - 44) / (SAMPLE_RATE * 2)
    except OSError:
        return 0.0
    try:
        out = subprocess.run([AFINFO, str(path)], capture_output=True, timeout=30, check=False,
                             env=isolation.tool_env()).stdout.decode("utf-8", "replace")
    except (OSError, subprocess.TimeoutExpired):
        return 0.0
    frames = re.search(r"audio (\d+) valid frames", out)
    if frames:
        return int(frames.group(1)) / SAMPLE_RATE
    estimated = re.search(r"estimated duration:\s*([\d.]+)", out)
    return float(estimated.group(1)) if estimated else 0.0
