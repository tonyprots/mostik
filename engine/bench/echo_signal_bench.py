"""Стенд эха по сигналу (REC-4): ветки `echo_cancel`, которых нет в корпусе встреч, и вред моей речи.

Берёт встречи корпуса без эха (`build --echo-profile off`): там `mic.wav` — моя речь и шум комнаты
на часах микрофона, `system.wav` — собеседники. Это и есть эталон «микрофон без эха». К нему
добавляется эхо одного из вариантов, `echo_cancel.process` его вычитает, и счёт идёт по сигналу,
без распознавания:

- `erle_true_db` — насколько ослаблено само эхо там, где говорит только собеседник
  (энергия «микрофон − эталон» до и после);
- `owner_sdr_db` — моя речь в двойном разговоре и там, где говорю только я: эталон против
  отличия от него («очищенный − эталон») до шага и после. Рост — эхо снято, падение — шаг испортил
  мою речь. Это прямая мера вреда, а не косвенная через WER.

Варианты:
- `normal` — линейное эхо встречи (задержка, ослабление и комната из её сценария), честный sync.jsonl;
- `jump` — посреди встречи вывод сменился: задержка +150 мс и другая комната (динамики → колонка);
- `nosync` — то же, что `normal`, но sync.jsonl нет (старые встречи);
- `ownback` — мой голос вернулся от собеседника без наушников (через 250 мс, −6 дБ) и сыграл из
  колонок вместе с ним; sync.jsonl нет;
- `continuation` — запись с продолжением: первая часть сдвинута на 0,3 с (своя прямая), последние
  25 с — продолжение с двумя метками (прямой нет, шкалы совпадают);
- `off` — эха нет (контроль: шаг не включается);
- `ownback-off` — мой голос вернулся от собеседника, а колонки молчат (наушники у меня): шаг не
  должен ничего вычесть;
- `hard` — микрофон той же встречи из корпуса `corpus-hard-echo` (маленький динамик, громко,
  смена пути на середине; `build --echo-profile hard`). Голоса и системная дорожка у профилей
  совпадают, поэтому микрофон без эха — тот же эталон.

Запуск из engine/:

    python bench/echo_signal_bench.py                       # все варианты, корпус corpus-no-echo
    python bench/echo_signal_bench.py --variant jump --variant nosync
    python bench/echo_signal_bench.py --module /tmp/old/echo_cancel.py --label before   # другая версия шага

Звук вариантов собирается во временной папке и удаляется сразу после счёта; итог —
`bench/out/echo-signal/<label>.json`.
"""
from __future__ import annotations

import argparse
import importlib.util
import json
import shutil
import sys
import time
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE.parent))

from meetbench import render  # noqa: E402
from meetbench.sources import write_pcm16  # noqa: E402
from mostik_engine import track_sync  # noqa: E402

RATE = 16_000
VARIANTS = ("normal", "jump", "nosync", "ownback", "continuation", "off", "ownback-off", "hard")
HARD_CORPUS = HERE / "out" / "meeting-bench" / "corpus-hard-echo"
CORPUS = HERE / "out" / "meeting-bench" / "corpus-no-echo"
OUT = HERE / "out" / "echo-signal"
JUMP_S = 0.15
OWN_RETURN_S = 0.25
OWN_RETURN_GAIN = 0.5
CONTINUATION_SHIFT_S = 0.3
CONTINUATION_TAIL_S = 25.0
# Края реплик эталона неточны (паузы внутри, сдвиг шкал), поэтому участки подрезаются.
TRIM_S = 0.3


def load_module(path: str | None):
    if not path:
        from mostik_engine import echo_cancel
        return echo_cancel
    spec = importlib.util.spec_from_file_location("mostik_engine.echo_cancel_alt", path)
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


def read(path: Path) -> np.ndarray:
    import wave

    with wave.open(str(path), "rb") as handle:
        return np.frombuffer(handle.readframes(handle.getnframes()), dtype="<i2").astype(np.float32) / 32768


def leak(system: np.ndarray, delay_s: float, atten_db: float, rt60: float, seed: int) -> np.ndarray:
    """Колонки → микрофон на шкале системной дорожки."""
    from scipy.signal import fftconvolve

    ir = render.reverb_ir(rt60, np.random.default_rng(seed))
    wet = fftconvolve(system, ir)[: len(system)].astype(np.float32)
    shift = int(delay_s * RATE)
    return np.concatenate([np.zeros(shift, dtype=np.float32), wet])[: len(system)] * 10 ** (-atten_db / 20)


def to_mic(audio: np.ndarray, sc: dict, length: int) -> np.ndarray:
    """Звук со шкалы системной дорожки — на часы микрофона, как в `render.render`."""
    out = render.resample_clock(audio, sc["drift_s_per_hour"] / 3600.0, sc["mic_offset_s"])
    return np.pad(out, (0, max(0, length - len(out))))[:length]


def mask(turns: list[dict], n: int, trim: float = TRIM_S) -> np.ndarray:
    m = np.zeros(n, dtype=bool)
    for turn in turns:
        for a, b in turn.get("segments") or [[turn["start"], turn["end"]]]:
            lo, hi = int((a + trim) * RATE), int((b - trim) * RATE)
            if hi > lo:
                m[max(0, lo):min(n, hi)] = True
    return m


def continuation_sync(folder: Path, length_s: float, cut_s: float) -> None:
    """Две записи: первая со сдвигом +0,3 с к настоящей прямой, продолжение — две метки на шкале 1:1."""
    line = track_sync.fit(track_sync.pairs(track_sync.read(folder)))
    lines = []
    position = 0.0
    while position <= cut_s - 5:
        host = 5000.0 + position
        lines.append({"track": "mic", "sample": int(position * RATE), "host_time": host, "rate": RATE, "session": "a"})
        lines.append({"track": "system", "sample": int((line.map(position) + CONTINUATION_SHIFT_S) * RATE),
                      "host_time": host, "rate": RATE, "session": "a"})
        position += 10.0
    for position in (cut_s, min(length_s, cut_s + 10.0)):
        host = 9000.0 + position
        lines.append({"track": "mic", "sample": int(position * RATE), "host_time": host, "rate": RATE, "session": "b"})
        lines.append({"track": "system", "sample": int(position * RATE), "host_time": host, "rate": RATE,
                      "session": "b"})
    (folder / "sync.jsonl").write_text("".join(json.dumps(x) + "\n" for x in lines), encoding="utf-8")


def build_variant(source: Path, folder: Path, variant: str) -> tuple[np.ndarray, np.ndarray]:
    """Папка варианта; вернуть (эталон микрофона без эха, системную дорожку)."""
    ref = json.loads((source / "reference.json").read_text(encoding="utf-8"))
    sc = ref["scenario"]
    clean = read(source / "mic.wav")
    system = read(source / "system.wav")
    folder.mkdir(parents=True, exist_ok=True)
    shutil.copy(source / "sync.jsonl", folder / "sync.jsonl")
    seed = int(sc.get("echo_delay_ms", 50) * 1000) + len(clean)
    # RT60 в reference.json не пишется — комната средняя для всех встреч.
    delay, atten, rt60 = sc["echo_delay_ms"] / 1000, sc["echo_atten_db"], sc.get("echo_rt60_s", 0.25)
    played = system
    if variant in ("ownback", "ownback-off"):
        # Мой голос у собеседника вернулся в звонок: он в системной дорожке через 250 мс.
        back = int(OWN_RETURN_S * RATE)
        mine = np.pad(clean, (0, max(0, len(system) - len(clean))))[: len(system)]
        played = system + OWN_RETURN_GAIN * np.concatenate([np.zeros(back, dtype=np.float32), mine[:-back]])
    echo = np.zeros(len(clean), dtype=np.float32)
    if variant in ("normal", "nosync", "ownback", "continuation"):
        echo = to_mic(leak(played, delay, atten, rt60, seed), sc, len(clean))
    elif variant == "jump":
        first = to_mic(leak(played, delay, atten, rt60, seed), sc, len(clean))
        second = to_mic(leak(played, delay + JUMP_S, atten, max(0.15, rt60 * 0.8), seed + 1), sc, len(clean))
        half = len(clean) // 2
        echo = np.concatenate([first[:half], second[half:]])
    if variant == "continuation":
        cut = len(clean) - int(CONTINUATION_TAIL_S * RATE)
        shift = int(CONTINUATION_SHIFT_S * RATE)
        early = np.pad(echo, (0, shift))[shift:shift + cut]  # mic t ↔ system t + 0,3 с
        echo = np.concatenate([early, echo[cut:]])
        continuation_sync(folder, len(clean) / RATE, cut / RATE)
    if variant in ("nosync", "ownback", "ownback-off"):
        (folder / "sync.jsonl").unlink()
    if variant == "hard":
        hard = read(HARD_CORPUS / source.name / "mic.wav")
        echo = np.pad(hard, (0, max(0, len(clean) - len(hard))))[: len(clean)] - clean
    write_pcm16(folder / "mic.wav", clean + echo)
    write_pcm16(folder / "system.wav", played)
    return clean, system


def db(num: float, den: float) -> float | None:
    if num <= 0 or den <= 0:
        return None
    return round(10 * np.log10(num / den), 2)


def measure(ec, source: Path, variant: str, work: Path) -> dict:
    folder = work / variant / source.name
    clean, _ = build_variant(source, folder, variant)
    ref = json.loads((source / "reference.json").read_text(encoding="utf-8"))
    mic = read(folder / "mic.wav")
    started = time.monotonic()
    out = folder / "clean.wav"
    result = ec.process(folder / "mic.wav", folder / "system.wav", folder, out)
    row = {"meeting": source.name, "variant": variant, "seconds": round(time.monotonic() - started, 1),
           "result": result.to_dict()}
    cleaned = read(out) if out.exists() else mic
    n = min(len(mic), len(cleaned), len(clean))
    mic, cleaned, clean = mic[:n], cleaned[:n], clean[:n]
    owner = mask([t for t in ref["turns"] if t["speaker"] == "owner"], n)
    remote = mask([t for t in ref["turns"] if t["speaker"] != "owner"], n)
    before, after = mic - clean, cleaned - clean
    only_remote, only_me, both = remote & ~owner, owner & ~remote, owner & remote
    row["erle_true_db"] = db(float(np.sum(before[only_remote] ** 2)), float(np.sum(after[only_remote] ** 2)))
    for name, sel in (("doubletalk", both), ("only_me", only_me)):
        signal = float(np.sum(clean[sel] ** 2))
        row[f"owner_sdr_{name}_before_db"] = db(signal, float(np.sum(before[sel] ** 2)))
        row[f"owner_sdr_{name}_after_db"] = db(signal, float(np.sum(after[sel] ** 2)))
    row["doubletalk_seconds"] = round(float(both.sum()) / RATE, 1)
    shutil.rmtree(folder)
    return row


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--corpus", default=str(CORPUS))
    parser.add_argument("--variant", action="append", choices=VARIANTS)
    parser.add_argument("--module", help="другой файл echo_cancel.py (например, версия до правки)")
    parser.add_argument("--label", default="current")
    args = parser.parse_args()
    ec = load_module(args.module)
    corpus = Path(args.corpus)
    meetings = sorted(p for p in corpus.iterdir() if (p / "reference.json").is_file())
    OUT.mkdir(parents=True, exist_ok=True)
    work = OUT / f"work-{args.label}"
    rows = []
    try:
        for variant in args.variant or VARIANTS:
            for source in meetings:
                try:
                    row = measure(ec, source, variant, work)
                except Exception as error:  # noqa: BLE001 — сбой шага — тоже результат стенда
                    row = {"meeting": source.name, "variant": variant, "error": f"{type(error).__name__}: {error}"}
                    shutil.rmtree(work / variant / source.name, ignore_errors=True)
                rows.append(row)
                print(json.dumps(row, ensure_ascii=False), flush=True)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    (OUT / f"{args.label}.json").write_text(json.dumps(rows, ensure_ascii=False, indent=1), encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
