"""REC-4: офлайн-вычитание эха собеседников из микрофона и сигнальная маска для `split_echo`."""

from __future__ import annotations

import json
import wave
from pathlib import Path

import numpy as np
import pytest

from mostik_engine import echo_cancel as ec
from mostik_engine import meeting as m

RATE = ec.RATE


def write(path: Path, audio: np.ndarray) -> None:
    with wave.open(str(path), "wb") as handle:
        handle.setnchannels(1)
        handle.setsampwidth(2)
        handle.setframerate(RATE)
        handle.writeframes((np.clip(audio, -1, 1) * 32767).astype("<i2").tobytes())


def read(path: Path) -> np.ndarray:
    with wave.open(str(path), "rb") as handle:
        return np.frombuffer(handle.readframes(handle.getnframes()), dtype="<i2").astype(np.float64) / 32768


def speechlike(rng: np.random.Generator, seconds: float, bursts: list[tuple[float, float]], level: float) -> np.ndarray:
    """Окрашенный шум с огибающей слогов — только в отрезках `bursts`."""
    n = int(seconds * RATE)
    noise = rng.standard_normal(n)
    noise = np.convolve(noise, np.ones(4) / 4, mode="same")  # чуть темнее белого
    envelope = np.zeros(n)
    t = np.arange(n) / RATE
    for a, b in bursts:
        inside = (t >= a) & (t < b)
        envelope[inside] = 0.6 + 0.4 * np.sin(2 * np.pi * 4 * t[inside]) ** 2
    out = noise * envelope
    return out / (np.sqrt(np.mean(out[envelope > 0] ** 2)) + 1e-12) * level


def room(rng: np.random.Generator, delay_s: float) -> np.ndarray:
    n = int(0.2 * RATE)
    ir = rng.standard_normal(n) * np.exp(-6.9 * np.arange(n) / n)
    ir[0] = 1.0
    ir /= np.sqrt(np.sum(ir ** 2))
    return np.concatenate([np.zeros(int(delay_s * RATE)), ir])


def call(tmp_path: Path, *, echo: bool, seconds: float = 60.0, delay_s: float = 0.08, seed: int = 1):
    """Папка встречи: собеседник и я по очереди (с перебиванием), эхо — по желанию."""
    rng = np.random.default_rng(seed)
    remote_turns = [(1, 9), (15, 23), (29, 37), (43, 51)]
    own_turns = [(9.5, 14.5), (21, 28.5), (37.5, 42.5), (51.5, 58)]  # 21–23 — двойной разговор
    system = speechlike(rng, seconds, remote_turns, 0.1) + rng.standard_normal(int(seconds * RATE)) * 1e-4
    owner = speechlike(rng, seconds, own_turns, 0.05)
    mic = owner + rng.standard_normal(len(owner)) * 3e-4
    if echo:
        mic = mic + np.convolve(system, room(rng, delay_s))[: len(system)] * 0.1
    folder = tmp_path / ("echo" if echo else "clean")
    folder.mkdir()
    write(folder / "mic.wav", mic)
    write(folder / "system.wav", system)
    return folder, owner, remote_turns, own_turns


def spans_mask(n: int, spans: list[tuple[float, float]], trim: float = 0.3) -> np.ndarray:
    mask = np.zeros(n, dtype=bool)
    for a, b in spans:
        mask[int((a + trim) * RATE):int((b - trim) * RATE)] = True
    return mask


def test_gcc_phat_finds_delay():
    rng = np.random.default_rng(0)
    ref = rng.standard_normal(RATE * 2)
    mic = np.concatenate([np.zeros(800), ref])[: len(ref)] * 0.2
    lag, strength = ec.gcc_phat(mic, ref, -160, 4000)
    assert lag == 800 and strength > ec.PEAK_STRENGTH


def test_cancels_echo_and_keeps_my_voice(tmp_path):
    folder, _, remote, own = call(tmp_path, echo=True)
    out = tmp_path / "clean.wav"
    result = ec.process(folder / "mic.wav", folder / "system.wav", folder, out)
    assert result.applied and result.delay_ms == pytest.approx(80, abs=15)
    mic, cleaned = read(folder / "mic.wav"), read(out)
    assert len(cleaned) == len(mic)
    only_remote = spans_mask(len(mic), [(1, 9), (15, 21), (29, 37), (43, 51)])
    only_me = spans_mask(len(mic), [(9.5, 14.5), (23.5, 28.5), (37.5, 42.5), (51.5, 58)])
    erle = 10 * np.log10(np.sum(mic[only_remote] ** 2) / np.sum(cleaned[only_remote] ** 2))
    kept = 10 * np.log10(np.sum(cleaned[only_me] ** 2) / np.sum(mic[only_me] ** 2))
    assert erle > 15  # эхо ослаблено
    assert abs(kept) < 0.5  # мой голос там, где я один, не тронут
    # Маска: эхо объяснено, моя речь — нет.
    explained = spans_mask(len(mic), result.explained, trim=0.0)
    assert explained[only_remote].mean() > 0.6
    assert explained[only_me].mean() < 0.05
    assert result.to_dict()["applied"] is True and result.to_dict()["explained_seconds"] > 10


def test_no_echo_leaves_microphone_alone(tmp_path):
    folder, *_ = call(tmp_path, echo=False)
    out = tmp_path / "clean.wav"
    result = ec.process(folder / "mic.wav", folder / "system.wav", folder, out)
    assert not result.applied and result.reason == "no_echo"
    assert result.windows > 0 and not out.exists()


def test_reference_follows_track_sync(tmp_path):
    """Опора берётся по прямой из sync.jsonl: system = slope · mic + offset."""
    system = np.zeros(RATE * 40)
    system[RATE * 20] = 0.5  # щелчок на 20-й секунде системной дорожки
    write(tmp_path / "system.wav", system)
    from mostik_engine import track_sync

    piece = track_sync.Piece(0.0, track_sync.Alignment(slope=1.0, offset=0.5, pairs=5, span=40))
    ref = ec.Reference(ec.Track(tmp_path / "system.wav"), [piece])
    chunk = ref.read(0, RATE * 30, 0.0)
    # 20-я секунда системы — это 19,5-я секунда микрофона.
    assert int(np.argmax(np.abs(chunk))) == pytest.approx(int(19.5 * RATE), abs=1)


def test_unreadable_or_foreign_format_is_skipped(tmp_path):
    assert ec.process(tmp_path / "nope.wav", tmp_path / "nope2.wav", tmp_path, tmp_path / "o.wav").reason == "unreadable"
    with wave.open(str(tmp_path / "stereo.wav"), "wb") as handle:
        handle.setnchannels(2)
        handle.setsampwidth(2)
        handle.setframerate(48000)
        handle.writeframes(b"\0" * 400)
    result = ec.process(tmp_path / "stereo.wav", tmp_path / "stereo.wav", tmp_path, tmp_path / "o.wav")
    assert not result.applied and result.reason == "unreadable"


def seg(start, end, text):
    return {"start": start, "end": end, "text": text, "speakers": []}


def test_split_echo_uses_signal_mask_for_garbled_echo():
    # Эхо распознано неточно: текст похож меньше порога 0,6.
    mic = [seg(10.0, 13.0, "бюджет на квартал согласуем вечером всем"), seg(20.0, 22.0, "а я думаю иначе")]
    system = [seg(10.0, 13.2, "бюджет на квартал утвердим в пятницу утром"),
              seg(19.5, 22.5, "думаю иначе чем вы")]
    assert m.ECHO_SIGNAL_SIMILARITY <= m.echo_score(mic[0]["text"], system[0]["text"]) < m.ECHO_SIMILARITY
    kept, _, dropped = m.split_echo(mic, system)
    assert dropped == 0 and len(kept) == 2
    explained = [{"start": 9.8, "end": 13.1}]
    kept, _, dropped = m.split_echo(mic, system, explained=explained)
    assert dropped == 1 and [s["text"] for s in kept] == ["а я думаю иначе"]
    # Маска не покрывает мою реплику — её не трогаем, даже если слова похожи.
    assert m.explained_share(mic[1], explained) == 0.0


def test_run_meeting_transcribes_cleaned_microphone(tmp_path, monkeypatch):
    """Эхо найдено — микрофон распознаётся из очищенного файла, итог в transcript.json."""
    folder, *_ = call(tmp_path, echo=True)
    out = tmp_path / "2026-12-21-100000"
    audio_used: dict[str, str] = {}

    def run_track(command, **kwargs):
        audio_used[kwargs["track"]] = str(kwargs["audio"])
        if kwargs["track"] == "mic":
            assert Path(kwargs["audio"]).is_file()

    monkeypatch.setattr(m, "run_track", run_track)
    monkeypatch.setattr(m, "diarization_problem", lambda **kw: None)
    monkeypatch.setattr(m, "load_segments", lambda output: [])
    m.run_meeting({"mic": str(folder / "mic.wav"), "system": str(folder / "system.wav"), "out_dir": str(out),
                   "language": "ru"}, lambda event: None)
    data = json.loads((out / "transcript.json").read_text(encoding="utf-8"))
    assert data["echo_cancel"]["applied"] is True
    assert audio_used["mic"].endswith("mic-echo.wav") and audio_used["system"].endswith("system.wav")
    assert not (out / m.SCRATCH_DIR).exists()  # очищенный звук не остаётся в папке встречи
    params = json.loads((out / "mic-transcript" / m.RUN_PARAMS).read_text(encoding="utf-8"))
    assert params["echo_cancel"] == ec.VERSION

    # Режим стенда «только маска»: микрофон сырой, сигнальная маска считается.
    audio_used.clear()
    m.run_meeting({"mic": str(folder / "mic.wav"), "system": str(folder / "system.wav"), "out_dir": str(out),
                   "language": "ru", "echo_cancel": "mask"}, lambda event: None)
    assert audio_used["mic"] == str(folder / "mic.wav")
    assert json.loads((out / "transcript.json").read_text(encoding="utf-8"))["echo_cancel"]["applied"] is True

    audio_used.clear()
    m.run_meeting({"mic": str(folder / "mic.wav"), "system": str(folder / "system.wav"), "out_dir": str(out),
                   "language": "ru", "echo_cancel": False}, lambda event: None)
    assert audio_used["mic"] == str(folder / "mic.wav")
    assert "echo_cancel" not in json.loads((out / "transcript.json").read_text(encoding="utf-8"))


# --------------------------------------------------------------------------
# Ветки, которых стенд с идеальным sync.jsonl не проверял (ревью REC-4)
# --------------------------------------------------------------------------


def sync_marks(path: Path, sessions: list[tuple[str, float, float, float]], step: float = 10.0) -> None:
    """sync.jsonl: записи (session, начало и конец на шкале микрофона, сдвиг system − mic) с метками раз в `step` с."""
    lines = []
    for session, start, end, offset in sessions:
        position = start
        while position <= end + 1e-9:
            host = 1000.0 + position
            lines.append({"track": "mic", "sample": int(position * RATE), "host_time": host, "rate": RATE,
                          "session": session})
            lines.append({"track": "system", "sample": int((position + offset) * RATE), "host_time": host,
                          "rate": RATE, "session": session})
            position += step
    path.write_text("".join(json.dumps(line) + "\n" for line in lines), encoding="utf-8")


def dialogue(rng, seconds: float, remote_turns, own_turns):
    system = speechlike(rng, seconds, remote_turns, 0.1) + rng.standard_normal(int(seconds * RATE)) * 1e-4
    owner = speechlike(rng, seconds, own_turns, 0.05)
    return system, owner + rng.standard_normal(len(owner)) * 3e-4


def leak(system: np.ndarray, rng, delay_s: float) -> np.ndarray:
    return np.convolve(system, room(rng, delay_s))[: len(system)] * 0.1


def erle_on(mic, cleaned, spans) -> float:
    sel = spans_mask(len(mic), spans)
    return float(10 * np.log10(np.sum(mic[sel] ** 2) / np.sum(cleaned[sel] ** 2)))


def test_delay_groups_become_schedule_instead_of_nan():
    """Две равные группы задержек: медиана между ними раньше давала пустую группу и NaN."""
    found = [(3.0 + 6 * i, 0.03, 0) for i in range(5)] + [(33.0 + 6 * i, 0.15, 0) for i in range(5)]
    system = ec.Track.__new__(ec.Track)
    schedule = ec._schedule(found, ec.Reference(system, []), 60.0)
    assert schedule is not None and schedule.delays == (0.03, 0.15)
    assert schedule.starts[1] == pytest.approx(30.0)
    # Одиночный выброс внутри участка не рвёт его.
    noisy = found[:2] + [(15.0, 0.4, 0)] + found[2:]
    assert ec._schedule(noisy, ec.Reference(system, []), 60.0).delays == (0.03, 0.15)


def test_output_switch_mid_meeting_follows_both_delays(tmp_path):
    """Динамики (30 мс) → колонка Bluetooth (330 мс): разница больше фильтра в 320 мс."""
    rng = np.random.default_rng(3)
    remote = [(1, 9), (15, 23), (29, 37), (43, 51), (57, 65), (71, 79), (85, 93), (99, 107)]
    own = [(9.5, 14.5), (23.5, 28.5), (37.5, 42.5), (51.5, 56.5), (65.5, 70.5), (79.5, 84.5), (93.5, 98.5)]
    system, mic = dialogue(rng, 110.0, remote, own)
    half = 54 * RATE
    first, second = leak(system, rng, 0.03), leak(system, rng, 0.33)
    mic = mic + np.concatenate([first[:half], second[half:]])
    write(tmp_path / "mic.wav", mic)
    write(tmp_path / "system.wav", system)
    out = tmp_path / "clean.wav"
    result = ec.process(tmp_path / "mic.wav", tmp_path / "system.wav", tmp_path, out)
    assert result.applied and result.delay_segments == 2
    raw, cleaned = read(tmp_path / "mic.wav"), read(out)
    assert erle_on(raw, cleaned, [(1, 9), (15, 23), (29, 37), (43, 51)]) > 15
    assert erle_on(raw, cleaned, [(57, 65), (71, 79), (85, 93), (99, 107)]) > 15


def test_reference_keeps_pieces_without_line_on_identity(tmp_path):
    """Продолжение без прямой: шкалы совпадают (как в shift_segments), а не прямая соседней записи."""
    from mostik_engine import track_sync

    system = np.zeros(RATE * 60)
    system[RATE * 50] = 0.5
    write(tmp_path / "system.wav", system)
    pieces = [track_sync.Piece(0.0, track_sync.Alignment(slope=1.0, offset=0.3, pairs=5, span=40)),
              track_sync.Piece(40.0, None)]
    ref = ec.Reference(ec.Track(tmp_path / "system.wav"), pieces)
    chunk = ref.read(0, RATE * 60, 0.0)
    assert int(np.argmax(np.abs(chunk))) == pytest.approx(50 * RATE, abs=1)
    # Участок без задержки (NaN) — опоры нет.
    muted = ref.read(0, RATE * 60, ec.DelaySchedule((0.0, 40.0), (0.0, float("nan"))))
    assert not np.any(muted[40 * RATE:])


def test_continuation_without_line_gets_its_own_delay(tmp_path):
    """Первая запись сдвинута на 0,3 с (прямая есть), продолжение коротко и без прямой — шкалы совпадают."""
    rng = np.random.default_rng(4)
    remote = [(1, 9), (15, 23), (29, 37), (43, 51), (57, 59.5), (61, 69), (75, 83)]
    own = [(9.5, 14.5), (23.5, 28.5), (37.5, 42.5), (51.5, 56.5), (69.5, 74.5)]
    system, mic = dialogue(rng, 86.0, remote, own)
    wet = leak(system, rng, 0.08)
    shift, cut = int(0.3 * RATE), 60 * RATE
    echo = np.concatenate([wet[shift:cut + shift], wet[cut:]])  # до 60 с: mic t ↔ system t + 0,3
    mic = mic + echo[: len(mic)]
    write(tmp_path / "mic.wav", mic)
    write(tmp_path / "system.wav", system)
    sync_marks(tmp_path / "sync.jsonl", [("a", 0.0, 50.0, 0.3), ("b", 60.0, 70.0, 0.0)])
    out = tmp_path / "clean.wav"
    result = ec.process(tmp_path / "mic.wav", tmp_path / "system.wav", tmp_path, out)
    assert result.applied and result.delay_ms == pytest.approx(80, abs=15)
    raw, cleaned = read(tmp_path / "mic.wav"), read(out)
    assert erle_on(raw, cleaned, [(61, 69), (75, 83)]) > 12


def test_own_voice_returned_by_remote_does_not_steal_delay(tmp_path):
    """Без sync.jsonl мой голос, вернувшийся от собеседника (−250 мс), не перебивает эхо колонок (+80 мс)."""
    rng = np.random.default_rng(5)
    remote = [(1, 9), (15, 23), (29, 37), (43, 51)]
    own = [(9.5, 14.5), (23.5, 28.5), (37.5, 42.5), (51.5, 58)]
    system, mic = dialogue(rng, 60.0, remote, own)
    back = int(0.25 * RATE)
    system = system + 0.5 * np.concatenate([np.zeros(back), mic[:-back]])
    mic = mic + leak(system, rng, 0.08)
    write(tmp_path / "mic.wav", mic)
    write(tmp_path / "system.wav", system)
    out = tmp_path / "clean.wav"
    result = ec.process(tmp_path / "mic.wav", tmp_path / "system.wav", tmp_path, out)
    assert result.applied and result.delay_ms == pytest.approx(80, abs=15)
    assert result.erle_db > 10
    raw, cleaned = read(tmp_path / "mic.wav"), read(out)
    assert erle_on(raw, cleaned, [(1, 9), (15, 21), (29, 37), (43, 51)]) > 12


def test_useless_filter_is_not_reported_as_applied(tmp_path, monkeypatch):
    """Задержка вне фильтра: ERLE около нуля — шаг не применён, файла нет, микрофон распознаётся сырым."""
    folder, *_ = call(tmp_path, echo=True)
    real = ec.estimate_delay

    def wrong(mic, ref, **kwargs):
        found = real(mic, ref, **kwargs)
        return ec.DelayEstimate(0.5, found.windows, found.confident, ec.DelaySchedule.constant(0.5))

    monkeypatch.setattr(ec, "estimate_delay", wrong)
    out = tmp_path / "clean.wav"
    result = ec.process(folder / "mic.wav", folder / "system.wav", folder, out)
    assert not result.applied and result.reason == "low_erle" and result.erle_db < ec.MIN_ERLE_DB
    assert not out.exists() and "explained_seconds" not in result.to_dict()


def test_noise_floor_ignores_digital_silence_and_continuous_talk():
    rng = np.random.default_rng(6)
    blocks = 4000
    ref_power = np.where(np.arange(blocks) % 400 < 300, 1e-3, 1e-9)  # собеседник с паузами
    mic_power = 1e-3 * 0.01 * (ref_power > 1e-6) + 1e-6 * rng.uniform(0.5, 1.5, blocks)
    plain = ec.gate(mic_power, ref_power)
    holed = mic_power.copy()
    holed[:400] = 0.0  # 10 % записи — точные нули (разрыв, пауза M4)
    with_zeros = ec.gate(holed, ref_power)
    assert plain is not None and with_zeros is not None
    assert with_zeros.noise == pytest.approx(plain.noise, rel=0.5)
    assert not with_zeros.adapt[:400].any()
    # Собеседник говорит без пауз: пол не ложится на эхо, учиться есть на чём.
    nonstop = np.full(blocks, 1e-3)
    echo_only = 1e-5 * rng.uniform(0.8, 1.2, blocks) + 1e-7
    rule = ec.gate(echo_only, nonstop)
    assert rule is not None and rule.adapt.mean() > 0.5
    # Маска: точные нули не тянут пол кадров вниз.
    energy = np.concatenate([np.zeros(50), np.full(100, 1e-2), np.full(100, 1e-4)])
    spans = ec.explained_spans(energy, energy * 0.01, 0.256)
    assert spans == [(12.8, 38.4)]


def test_memory_does_not_grow_with_meeting_length(tmp_path):
    """Остатки проходов — memmap, выбор и запись — кусками: пик памяти почти не растёт с длиной."""
    import tracemalloc

    peaks = []
    for minutes in (1, 3):
        rng = np.random.default_rng(7)
        seconds = 60.0 * minutes
        remote = [(a, a + 8) for a in np.arange(1, seconds - 10, 14)]
        own = [(a + 8.5, a + 13.5) for a in np.arange(1, seconds - 14, 14)]
        system, mic = dialogue(rng, seconds, remote, own)
        mic = mic + leak(system, rng, 0.08)
        folder = tmp_path / f"m{minutes}"
        folder.mkdir()
        write(folder / "mic.wav", mic)
        write(folder / "system.wav", system)
        del system, mic
        tracemalloc.start()
        result = ec.process(folder / "mic.wav", folder / "system.wav", folder, folder / "clean.wav")
        peaks.append(tracemalloc.get_traced_memory()[1])
        tracemalloc.stop()
        assert result.applied
    assert peaks[1] < 1.4 * peaks[0]


def test_drift_line_follows_clock_drift_and_ignores_reflection_hops():
    """Без прямой задержка уходит по часам; пик GCC-PHAT прыгает между прямым звуком и отражениями."""
    rng = np.random.default_rng(8)
    times = np.arange(2.0, 300.0, 6.0)
    hops = rng.choice([0.0, 0.0, 0.0, 0.0028, 0.0035, 0.009], len(times))
    drifting = [(t, 0.05 + 1e-4 * t + h) for t, h in zip(times, hops)]
    delay, rate = ec._drift_line(drifting, 0.0)
    assert rate == pytest.approx(1e-4, rel=0.1) and delay == pytest.approx(0.05, abs=0.0005)
    still = [(t, 0.05 + h) for t, h in zip(times, hops)]
    assert ec._drift_line(still, 0.0)[1] == 0.0  # шум оценки не выдаётся за уход
    schedule = ec.DelaySchedule((0.0,), (0.05,), (1e-4,))
    assert schedule.at(np.array([100.0]))[0] == pytest.approx(0.06)
    assert schedule.shifted(-0.01).at(np.array([100.0]))[0] == pytest.approx(0.05)


def test_no_sync_with_clock_drift_still_cancels(tmp_path):
    """Нет sync.jsonl, часы микрофона быстрее на 100 миллионных: путь эха сдвигается на сэмпл за 0,6 с."""
    rng = np.random.default_rng(9)
    seconds = 150.0
    remote = [(a, a + 8) for a in np.arange(1.0, seconds - 10, 14)]
    own = [(a + 8.5, a + 13.5) for a in np.arange(1.0, seconds - 14, 14)]
    system, mic_world = dialogue(rng, seconds, remote, own)
    mic_world = mic_world + leak(system, rng, 0.08)
    drift = 1e-4
    clock = np.arange(int(len(mic_world) / (1 + drift))) * (1 + drift)
    mic = np.interp(clock, np.arange(len(mic_world)), mic_world)
    write(tmp_path / "mic.wav", mic)
    write(tmp_path / "system.wav", system)
    out = tmp_path / "clean.wav"
    result = ec.process(tmp_path / "mic.wav", tmp_path / "system.wav", tmp_path, out)
    assert result.applied and result.erle_db > 12
    raw, cleaned = read(tmp_path / "mic.wav"), read(out)
    late = [(a / (1 + drift), b / (1 + drift)) for a, b in remote if a > 60]
    assert erle_on(raw, cleaned, late) > 15


def test_cancel_during_echo_stops_meeting_before_transcriber(tmp_path, monkeypatch):
    """ARCH-4 × REC-4: «Отменить расшифровку» во время вычитания эха не ждёт конца прохода."""
    from mostik_engine import meeting_cancel
    from mostik_engine import meeting_folder as mf

    folder, *_ = call(tmp_path, echo=True)
    out = tmp_path / "2026-12-21-100000"
    token = meeting_cancel.CancelToken()
    real_estimate = ec.estimate_delay
    passes: list[bool] = []

    def estimate_then_cancel(*args, **kwargs):
        result = real_estimate(*args, **kwargs)
        token.cancel()  # человек нажал «Отменить», пока идёт проход фильтра
        return result

    real_pass = ec._cancel_pass

    def counting_pass(*args, **kwargs):
        passes.append(kwargs.get("backward", False))
        return real_pass(*args, **kwargs)

    monkeypatch.setattr(ec, "estimate_delay", estimate_then_cancel)
    monkeypatch.setattr(ec, "_cancel_pass", counting_pass)
    monkeypatch.setattr(m, "run_track", lambda command, **kwargs: pytest.fail("transcriber после отмены"))
    monkeypatch.setattr(m, "diarization_problem", lambda **kw: None)
    meeting_cancel.bind(token)
    try:
        with pytest.raises(meeting_cancel.MeetingCancelled):
            m.run_meeting({"mic": str(folder / "mic.wav"), "system": str(folder / "system.wav"),
                           "out_dir": str(out), "language": "ru"}, lambda event: None)
    finally:
        meeting_cancel.bind(None)
    assert passes == [], "отмена срабатывает до проходов фильтра, а не после них"
    assert (mf.read_manifest(out) or {}).get("transcript", {}).get("status") == "cancelled"
    assert not (out / m.SCRATCH_DIR).exists()


def test_echo_failure_still_falls_back_but_cancel_is_not_swallowed(tmp_path, monkeypatch):
    from mostik_engine import meeting_cancel

    folder, *_ = call(tmp_path, echo=True)

    def boom(*args, **kwargs):
        raise ValueError("сбой")

    monkeypatch.setattr(ec, "process", boom)
    assert m._cancel_echo(folder / "mic.wav", folder / "system.wav", folder).reason == "failed"

    def cancelled(*args, **kwargs):
        raise meeting_cancel.MeetingCancelled()

    monkeypatch.setattr(ec, "process", cancelled)
    with pytest.raises(meeting_cancel.MeetingCancelled):
        m._cancel_echo(folder / "mic.wav", folder / "system.wav", folder)


def test_echo_failure_log_has_type_only(tmp_path, monkeypatch, capsys):
    folder, *_ = call(tmp_path, echo=True)

    def unreadable(*args, **kwargs):
        raise FileNotFoundError(2, "No such file", "/Users/demo/Library/Application Support/Mostik/meetings/x/mic.wav")

    monkeypatch.setattr(ec, "process", unreadable)
    lines: list[str] = []
    monkeypatch.setattr(m.crash_report, "stderr_line", lines.append)
    assert m._cancel_echo(folder / "mic.wav", folder / "system.wav", folder).reason == "failed"
    assert lines == ["meeting: echo cancel failed — FileNotFoundError"]
