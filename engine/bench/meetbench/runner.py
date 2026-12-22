"""Прогон встреч стенда через настоящий конвейер движка — `meeting.run_meeting`, ту же функцию,
что зовёт команда `meeting` сервера, с тем же видом команды, что шлёт приложение
(`EngineClient.meeting`: участники без владельца, имя владельца, название, `speakers`).

Окружение прогона отделено: свой `MOSTIK_HOME` (пустой словарь, голосовая память выключена),
свой `HOME` со ссылкой на модели FluidAudio, модели распознавания — из настоящего кэша HF,
`fluidaudiocli` — из `vendor/fluidaudio/` репозитория (или основного checkout для worktree).

Варианты ASR-1 (ничего в продукте не включают):
- `none` — как сейчас в приложении: число говорящих не передаётся;
- `exact` — `speakers` = истинное число собеседников (эталон): движок передаёт `--expected-speakers`,
  transcriber — `--num-speakers` в FluidAudio;
- `max` — `speakers` не передаётся, а `max_speakers` = K, где K — число собеседников по календарю
  (с не пришедшими): движок передаёт `--max-speakers`, transcriber — его же в FluidAudio;
- `one` — `speakers` = 1 при любом числе собеседников: нарочно слитые голоса, проверка очереди
  на проверку (ASR-2) — она не должна быть пустой, когда два голоса слились;
- `rule` — команда как у приложения после ASR-1: подсказку числа голосов считает сам движок
  (`speaker_timeline.speaker_count_hint`, включается полем `speaker_hint`), стенд ничего не добавляет;
- `room-off`, `room-owner` — очные встречи (`room.py`, корпус `corpus-room/`): без отпечатка голоса
  владельца и с ним (ASR-5). Для `room-owner` отпечаток учится на `enroll-*.wav` той же функцией,
  что после диктовки в приложении (`owner_voice.learn_from_wav`).

`--tracks-from <версия>`: расшифровки дорожек (и векторы голосов) берутся из прогона той же
встречи и того же варианта другой версии кода — штатным повтором дорожки движка. Так правка
постобработки (имена, уверенность, лента) меряется за секунды. Годится, только если код
transcriber и диаризации между версиями не менялся — за это отвечает тот, кто зовёт.

Кэш: `runs/<версия кода>/<вариант>/<встреча>/`; версия — хеш исходников движка, transcriber,
бинарника и кода стенда (runner.py); ключ прогона — ещё звук встречи и команда.
Готовый прогон не повторяется; расшифровка микрофона (не зависит от варианта) переиспользуется
между вариантами через штатный повтор дорожки движка, если сосед посчитан по тому же звуку.
"""
from __future__ import annotations

import hashlib
import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path
from typing import Any, Callable

ENGINE = Path(__file__).resolve().parents[2]
VARIANTS = ("none", "exact", "max", "one", "rule", "room-off", "room-owner")
WRAPPER = Path(__file__).resolve().parent / "fluid_wrapper.sh"
# Код стенда, который собирает команду и окружение прогона, — тоже часть версии.
BENCH_FILES = (WRAPPER, Path(__file__).resolve())
TRACK_FILES = ("manifest.json", "sync.jsonl", "speaker-timeline.jsonl", "speaker-captions.jsonl", "reference.json",
               "reference.tsv")


def repo_root() -> Path:
    return ENGINE.parent


def find_fluidaudio() -> Path | None:
    explicit = os.environ.get("MOSTIK_BENCH_FLUIDAUDIO")
    candidates = [Path(explicit)] if explicit else []
    candidates.append(repo_root() / "vendor" / "fluidaudio" / "fluidaudiocli")
    try:
        common = subprocess.run(["git", "-C", str(repo_root()), "rev-parse", "--git-common-dir"],
                                capture_output=True, text=True, check=True).stdout.strip()
        common_path = Path(common) if Path(common).is_absolute() else repo_root() / common
        candidates.append(common_path.resolve().parent / "vendor" / "fluidaudio" / "fluidaudiocli")
    except (OSError, subprocess.CalledProcessError):
        pass
    for path in candidates:
        if path.is_file() and os.access(path, os.X_OK):
            return path.resolve()
    return None


def _hash_tree(digest: "hashlib._Hash", root: Path, pattern: str) -> None:
    for path in sorted(root.rglob(pattern)):
        if "__pycache__" in path.parts:
            continue
        digest.update(str(path.relative_to(root)).encode())
        digest.update(path.read_bytes())


def code_version(fluid: Path | None) -> str:
    digest = hashlib.sha256()
    _hash_tree(digest, ENGINE / "mostik_engine", "*.py")
    _hash_tree(digest, ENGINE / "vendor_transcriber", "*.py")
    for path in BENCH_FILES:
        digest.update(path.read_bytes() if path.is_file() else b"")
    if fluid is not None:
        stat = fluid.stat()
        digest.update(f"{fluid.name}:{stat.st_size}:{int(stat.st_mtime)}".encode())
    return digest.hexdigest()[:12]


def audio_key(folder: Path) -> str:
    digest = hashlib.sha256()
    for name in ("mic.wav", "system.wav", "manifest.json", "sync.jsonl", "speaker-timeline.jsonl"):
        path = folder / name
        if path.is_file():
            digest.update(name.encode())
            digest.update(path.read_bytes())
    return digest.hexdigest()[:12]


def payload_for(folder: Path, variant: str, ref: dict[str, Any] | None) -> tuple[dict[str, Any], str | None]:
    """Команда `meeting` как у приложения и добавка аргументов FluidAudio для варианта `max`."""
    manifest = json.loads((folder / "manifest.json").read_text(encoding="utf-8"))
    attendees = manifest.get("attendees") or []
    owner = next((a["name"] for a in attendees if isinstance(a, dict) and a.get("self")), None)
    others = [a["name"] if isinstance(a, dict) else str(a) for a in attendees
              if not (isinstance(a, dict) and a.get("self"))]
    speakers = None
    extra = None
    if variant == "exact":
        remote = [s for s in (ref or {}).get("speakers", []) if s.get("role") == "remote"]
        speakers = len(remote) or None
    elif variant == "one":
        speakers = 1
    title = (manifest.get("calendar") or {}).get("title") or manifest.get("title")
    payload = {"language": manifest.get("language") or "ru", "speakers": speakers, "marks": [], "title": title,
               "attendees": others, "owner": owner, "diarize": True}
    if variant == "max":
        payload["max_speakers"] = max(1, len(others))
    elif variant.startswith("room-"):
        payload["owner_voice"] = variant == "room-owner"
    elif variant == "rule":
        payload["speaker_hint"] = True
    return payload, extra


def sibling_matches(sibling: Path, mic_key: str) -> bool:
    """Готов ли прогон соседнего варианта по тому же звуку и той же версии кода."""
    done = sibling / ".bench-done"
    if not done.is_file():
        return False
    key = done.read_text().strip()
    return key == mic_key or key.startswith(mic_key + "-")


def prepare_env(base: Path, fluid: Path) -> None:
    """Отдельные HOME и MOSTIK_HOME в процессе стенда; модели — настоящие."""
    real_home = Path.home()
    hf = os.environ.get("HF_HOME") or str(real_home / ".cache" / "huggingface")
    home = base / "home"
    support = home / "Library" / "Application Support"
    support.mkdir(parents=True, exist_ok=True)
    link = support / "FluidAudio"
    real_models = real_home / "Library" / "Application Support" / "FluidAudio"
    if not link.exists() and real_models.is_dir():
        link.symlink_to(real_models)
    mostik_home = base / "mostik-home"
    mostik_home.mkdir(parents=True, exist_ok=True)
    os.environ.update({
        "HF_HOME": hf, "HOME": str(home), "MOSTIK_HOME": str(mostik_home), "MOSTIK_IMPORT_TRANSCRIBER": "0",
        "MOSTIK_BENCH_FLUID_REAL": str(fluid),
    })
    os.environ.setdefault("MOSTIK_TRANSCRIBER_PYTHON", sys.executable)


def _link(src: Path, dst: Path) -> None:
    if dst.exists():
        dst.unlink()
    try:
        os.link(src, dst)
    except OSError:
        shutil.copy2(src, dst)


def parse_options(items: list[str] | None) -> dict[str, Any]:
    """`ключ=значение` → добавки к команде `meeting` (значение — JSON, иначе строка)."""
    options: dict[str, Any] = {}
    for item in items or []:
        key, _, raw = item.partition("=")
        try:
            options[key] = json.loads(raw)
        except ValueError:
            options[key] = raw
    return options


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for block in iter(lambda: handle.read(1 << 20), b""):
            digest.update(block)
    return digest.hexdigest()


def _reuse_tracks(source: Path, run_dir: Path, folder: Path) -> list[str]:
    """Готовые дорожки из прогона другой версии кода (`--reuse-from`), если их звук тот же.

    Звук сверяется по sha256 из манифеста дорожки transcriber с `mic.wav` / `system.wav` встречи,
    поэтому системная дорожка берётся и у корпуса с другим микрофоном (профили эха). Годится,
    только когда правка не трогает само распознавание дорожек. Движок примет готовую дорожку
    штатным повтором, только если совпали и параметры её прогона: микрофон, очищенный от эха,
    записан с `echo_cancel` в параметрах, и сырой прогон он не возьмёт — распознает заново.
    """
    taken = []
    for track in ("system", "mic"):
        name = f"{track}-transcript"
        try:
            recorded = json.loads((source / name / "manifest.json").read_text(encoding="utf-8"))["source"]["sha256"]
        except (OSError, ValueError, KeyError, TypeError):
            continue
        audio = folder / f"{track}.wav"
        if audio.is_file() and not (run_dir / name).exists() and recorded == _sha256(audio):
            shutil.copytree(source / name, run_dir / name)
            taken.append(name)
    return taken


def run_one(folder: Path, variant: str, runs: Path, version: str, *,
            log: Callable[[str], None] = print, tracks_from: str | None = None,
            options: dict[str, Any] | None = None, label: str | None = None,
            reuse_from: str | None = None) -> Path:
    """Прогнать одну встречу одним вариантом; вернуть папку прогона (с transcript.json).

    `tracks_from` — версия кода, у прогона которой взять обе дорожки и векторы голосов (только
    постобработка); `options` — добавки к команде `meeting` (например, `echo_cancel: false`);
    `label` — своя папка прогона рядом с вариантом; `reuse_from` — версия кода, у прогона которой
    брать готовые дорожки с тем же звуком.
    """
    from mostik_engine import meeting, voice_evidence

    folder = Path(folder)
    ref_path = folder / "reference.json"
    ref = json.loads(ref_path.read_text(encoding="utf-8")) if ref_path.is_file() else None
    payload, extra = payload_for(folder, variant, ref)
    payload.update(options or {})
    # Ключ: версия кода, звук встречи и сама команда (без путей). Расшифровка микрофона от
    # варианта не зависит, ей достаточно первых двух частей.
    mic_key = f"{version}-{audio_key(folder)}"
    command = json.dumps({"payload": payload, "extra": extra}, ensure_ascii=False, sort_keys=True)
    key = f"{mic_key}-{hashlib.sha256(command.encode()).hexdigest()[:12]}"
    run_dir = runs / version / (f"{variant}+{label}" if label else variant) / folder.name
    done = run_dir / ".bench-done"
    if done.is_file() and done.read_text().strip() == key and (run_dir / "transcript.json").is_file():
        log(f"{folder.name} [{variant}]: из кэша")
        return run_dir
    if run_dir.exists():
        shutil.rmtree(run_dir)
    run_dir.mkdir(parents=True)
    for name in ("mic.wav", "system.wav"):
        if (folder / name).is_file():
            _link(folder / name, run_dir / name)
    for name in TRACK_FILES:
        if (folder / name).is_file() and name not in ("reference.json", "reference.tsv"):
            shutil.copy2(folder / name, run_dir / name)
    # Микрофон от варианта не зависит: готовая дорожка другого варианта — штатный повтор движка.
    # Только если сосед посчитан по тому же звуку и коду: движок сверяет лишь размер wav.
    source = runs / tracks_from / variant / folder.name if tracks_from else None
    if source is not None and (source / ".bench-done").is_file():
        # Постобработка без нового распознавания: обе дорожки и векторы голосов из другой версии.
        for name in ("mic-transcript", "system-transcript", "bench-evidence"):
            if (source / name).is_dir():
                shutil.copytree(source / name, run_dir / name)
    # С добавками к команде микрофон может быть другим звуком (очищенным от эха) — не берём.
    for other in VARIANTS if not options else ():
        if (run_dir / "mic-transcript").is_dir():
            break
        sibling = runs / version / other / folder.name
        if other != variant and sibling_matches(sibling, mic_key) and (sibling / "mic-transcript").is_dir():
            shutil.copytree(sibling / "mic-transcript", run_dir / "mic-transcript")
            if variant.startswith("room-") and (sibling / "bench-evidence").is_dir():
                # Очная встреча: векторы голосов — у дорожки микрофона, она и переиспользуется.
                shutil.copytree(sibling / "bench-evidence", run_dir / "bench-evidence")
            break
    if reuse_from:
        taken = _reuse_tracks(runs / reuse_from / variant / folder.name, run_dir, folder)
        if taken:
            log(f"{folder.name} [{variant}]: из {reuse_from} взяты {', '.join(taken)}")
    if extra:
        os.environ["TRANSCRIBER_FLUIDAUDIO_BIN"] = str(WRAPPER)
        os.environ["MOSTIK_BENCH_FLUID_EXTRA"] = extra
    else:
        os.environ["TRANSCRIBER_FLUIDAUDIO_BIN"] = os.environ["MOSTIK_BENCH_FLUID_REAL"]
        os.environ.pop("MOSTIK_BENCH_FLUID_EXTRA", None)
    payload.update({"mic": str(run_dir / "mic.wav"), "system": str(run_dir / "system.wav"), "out_dir": str(run_dir),
                    "offline": True, "learn": False, "voice_memory": False})
    enrolled = None
    if variant.startswith("room-"):
        from mostik_engine import owner_voice

        owner_voice.forget()
        if variant == "room-owner":
            for wav in sorted(folder.glob("enroll-*.wav")):
                enrolled = owner_voice.learn_from_wav(wav) or enrolled
    started = time.monotonic()
    voice_evidence.BENCH_DIR = run_dir / "bench-evidence"
    try:
        result = meeting.run_meeting(payload, lambda event: None)
    finally:
        voice_evidence.BENCH_DIR = None
    seconds = time.monotonic() - started
    (run_dir / "bench-run.json").write_text(json.dumps({
        "variant": variant, "payload": {k: v for k, v in payload.items() if k not in ("mic", "system", "out_dir")},
        "fluid_extra": extra, "seconds": round(seconds, 1), "speakers": result.get("speakers"),
        "owner_voice_enrolled": enrolled,
    }, ensure_ascii=False, indent=2), encoding="utf-8")
    for name in ("mic.wav", "system.wav"):
        (run_dir / name).unlink(missing_ok=True)
    done.write_text(key)
    log(f"{folder.name} [{variant}]: {seconds:.0f} с, собеседников {result.get('speakers')}")
    return run_dir
