"""REC-2: выравнивание дорожек встречи по `sync.jsonl` на синтетическом уходе часов."""

from __future__ import annotations

import json
from pathlib import Path

import pytest

from mostik_engine import meeting as m
from mostik_engine import track_sync as ts

RATE = 16_000


def write_marks(folder: Path, *, drift_ppm: float = 0.0, offset: float = 0.0, minutes: float = 30,
                session: str = "s1", host_start: float = 5_000.0, start: float = 0.0,
                pause: tuple[float, float] | None = None, reset: bool = False) -> Path:
    """Метки раз в 10 с на дорожку. Микрофон идёт по часам Мака: секунда записи `t` — его позиция.
    Системная дорожка в тот же момент стоит на `t * (1 + drift) + offset`; её метки берутся на 3,7 с
    позже микрофонных — буферы дорожек приходят не одновременно.

    `start` — секунда записи первой метки (продолжение встречи), `pause` — (с какой секунды записи,
    сколько секунд) обе дорожки стоят, а часы Мака идут. `reset` — продолжение, как его пишет
    приложение: обе дорожки начинают с `start`, и уход копится заново от начала записи.
    """
    scale = 1 + drift_ppm / 1_000_000
    lines: list[str] = []
    t = start
    while t <= start + minutes * 60:
        for track, lag in (("mic", 0.0), ("system", 3.7)):
            at = t + lag
            host = host_start + (at - start) + (pause[1] if pause and at >= pause[0] else 0.0)
            base = start if reset else 0.0
            position = at if track == "mic" else base + (at - base) * scale + offset
            lines.append(json.dumps({"track": track, "sample": int(round(position * RATE)), "host_time": host,
                                     "rate": RATE, "session": session, "file": f"{track}.wav"}))
        t += 10
    path = folder / ts.FILE_NAME
    with path.open("a", encoding="utf-8") as handle:
        handle.write("\n".join(lines) + "\n")
    return path


def test_fit_recovers_drift_and_offset(tmp_path):
    write_marks(tmp_path, drift_ppm=100, offset=0.4)  # 0,36 с в час — верх наблюдаемого ухода
    align = ts.alignment(tmp_path)
    assert align is not None
    assert align.slope == pytest.approx(1.0001, abs=2e-6)
    assert align.offset == pytest.approx(0.4, abs=0.002)
    assert align.pairs >= 150
    # Через час: 0,4 + 0,36 с.
    assert align.map(3600) - 3600 == pytest.approx(0.76, abs=0.005)


def test_pause_between_marks_is_not_bridged(tmp_path):
    # Пауза 7 с между метками: часы Мака идут, дорожки стоят — такую пару не интерполируем.
    write_marks(tmp_path, drift_ppm=-80, offset=-0.2, pause=(605, 7))
    align = ts.alignment(tmp_path)
    assert align is not None
    assert align.slope == pytest.approx(1 - 80e-6, abs=3e-6)
    assert align.offset == pytest.approx(-0.2, abs=0.003)


def test_sessions_are_not_mixed(tmp_path):
    # Продолжение после перезагрузки: часы Мака начались заново и пересекаются с первой записью,
    # а позиции дорожек продолжаются с 600-й секунды. Пары — только внутри своей записи.
    write_marks(tmp_path, drift_ppm=50, offset=0.1, minutes=10, session="a", host_start=1_000)
    write_marks(tmp_path, drift_ppm=50, offset=0.1, minutes=10, session="b", host_start=1_002, start=600)
    marks = ts.read(tmp_path)
    assert {mark.session for mark in marks} == {"a", "b"}
    pieces = ts.pieces(marks)
    assert [piece.start for piece in pieces] == [0.0, 600.0]
    assert all(piece.align is not None for piece in pieces)
    assert sum(piece.align.pairs for piece in pieces) == len(ts.pairs(marks))
    for piece in pieces:
        assert piece.align.span == pytest.approx(600, abs=15), "пары каждой записи — по своим часам"
        for t in (piece.start + 5, piece.start + 590):
            assert piece.align.map(t) == pytest.approx(t * (1 + 50e-6) + 0.1, abs=0.003)


def test_continuation_resets_relation(tmp_path):
    # Продолжение (W16, REC-6): обе дорожки начинают с одного смещения, уход копится заново —
    # отношение «пила». Одна прямая на всю встречу внесла бы ошибку там, где всё совпадало.
    write_marks(tmp_path, drift_ppm=100, minutes=60, session="a", host_start=1_000)
    write_marks(tmp_path, drift_ppm=100, minutes=60, session="b", host_start=9_000, start=3601, reset=True)
    segments = [{"start": 5.0, "end": 6.0, "text": "раз", "speakers": []},
                {"start": 3590.0, "end": 3591.0, "text": "два", "speakers": []},
                {"start": 3602.0, "end": 3603.0, "text": "три", "speakers": []},
                {"start": 7190.0, "end": 7191.0, "text": "четыре", "speakers": []}]
    shifted, summary = ts.apply(tmp_path, segments, duration=7201)
    assert summary["applied"] is True
    assert [item["mic_from"] for item in summary["sessions"]] == [0.0, 3601.0]
    starts = [item["start"] for item in shifted]
    assert starts[0] == pytest.approx(5.0, abs=0.003), "начало первой записи не сдвигается"
    assert starts[1] == pytest.approx(3590 * 1.0001, abs=0.003)
    assert starts[2] == pytest.approx(3602.0, abs=0.003), "сразу после продолжения — тоже без сдвига"
    assert starts[3] == pytest.approx(3601 + 3589 * 1.0001, abs=0.003)


def test_session_without_pairs_is_left_alone(tmp_path):
    # У продолжения нет меток системной дорожки (она не писалась): его реплики не трогаем.
    write_marks(tmp_path, drift_ppm=100, offset=0.5, minutes=30, session="a", host_start=1_000)
    lines = [json.dumps({"track": "mic", "sample": int((1800 + 10 * i) * RATE), "host_time": 9_000 + 10 * i,
                         "rate": RATE, "session": "b", "file": "mic-2.wav"}) for i in range(30)]
    with (tmp_path / ts.FILE_NAME).open("a", encoding="utf-8") as handle:
        handle.write("\n".join(lines) + "\n")
    segments = [{"start": 100.0, "end": 101.0, "text": "а", "speakers": []},
                {"start": 1900.0, "end": 1901.0, "text": "б", "speakers": []}]
    shifted, summary = ts.apply(tmp_path, segments, duration=2100)
    assert summary["applied"] is True
    assert summary["sessions"][1] == {"mic_from": 1800.0, "applied": False}
    assert shifted[0]["start"] == pytest.approx(100.51, abs=0.003)
    assert shifted[1] is segments[1]


def test_outlier_is_dropped(tmp_path):
    # Отброшенный буфер: одна метка системной дорожки уехала на 2 с.
    path = write_marks(tmp_path, drift_ppm=0, offset=0.3, minutes=10)
    lines = path.read_text(encoding="utf-8").splitlines()
    index = next(i for i, line in enumerate(lines) if json.loads(line)["track"] == "system" and json.loads(line)["sample"] > 200 * RATE)
    item = json.loads(lines[index])
    item["sample"] += 2 * RATE
    lines[index] = json.dumps(item)
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    align = ts.alignment(tmp_path)
    assert align is not None
    assert align.offset == pytest.approx(0.3, abs=0.003)


def test_broken_and_short_input(tmp_path):
    assert ts.alignment(tmp_path) is None, "нет файла"
    (tmp_path / ts.FILE_NAME).write_text('{"track":"mic"\nмусор\n{"track":"x","sample":1,"host_time":1}\n', encoding="utf-8")
    assert ts.read(tmp_path) == [], "битые строки (обрыв на падении) пропускаются"
    assert ts.alignment(tmp_path) is None
    (tmp_path / ts.FILE_NAME).unlink()
    write_marks(tmp_path, minutes=0.25)
    assert ts.alignment(tmp_path) is None, "меньше 30 с записи — не верим"


def test_implausible_correction_is_refused(tmp_path):
    write_marks(tmp_path, offset=25)
    assert ts.alignment(tmp_path) is None, "сдвиг 25 с — сбой данных, а не часы"
    (tmp_path / ts.FILE_NAME).unlink()
    write_marks(tmp_path, drift_ppm=5_000)
    assert ts.alignment(tmp_path) is None, "уход 18 с в час — не часы"


def test_apply_shifts_mic_segments_and_words(tmp_path):
    write_marks(tmp_path, drift_ppm=100, offset=0.5)
    segments = [{"start": 3000.0, "end": 3002.0, "text": "да", "speakers": [],
                 "words": [{"start": 3000.0, "end": 3000.4, "word": "да"}, "без времени"]}]
    shifted, summary = ts.apply(tmp_path, segments, duration=3600)
    assert summary["applied"] is True
    assert summary["drift_ppm"] == pytest.approx(100, abs=2)
    assert summary["offset_seconds"] == pytest.approx(0.5, abs=0.003)
    assert shifted[0]["start"] == pytest.approx(3000.8, abs=0.01)
    assert shifted[0]["words"][0]["start"] == pytest.approx(3000.8, abs=0.01)
    assert shifted[0]["words"][1] == "без времени"
    assert segments[0]["start"] == 3000.0, "вход не меняется"


def test_apply_without_file_keeps_everything(tmp_path):
    segments = [{"start": 1.0, "end": 2.0, "text": "а", "speakers": []}]
    assert ts.apply(tmp_path, segments, 60) == (segments, None)


def test_apply_reports_negligible_and_missing(tmp_path):
    write_marks(tmp_path, drift_ppm=0, offset=0.001)
    segments = [{"start": 1.0, "end": 2.0, "text": "а", "speakers": []}]
    same, summary = ts.apply(tmp_path, segments, 1800)
    assert same is segments and summary["applied"] is False and summary["reason"] == "negligible"
    (tmp_path / ts.FILE_NAME).write_text("\n", encoding="utf-8")
    _, summary = ts.apply(tmp_path, segments, 1800)
    assert summary == {"applied": False, "reason": "not_enough_marks"}


def test_alignment_changes_merge_order(tmp_path):
    # Через час без выравнивания «Я» (по часам микрофона) встаёт раньше реплики собеседника,
    # на которую отвечает; после переноса на шкалу системной дорожки — после неё.
    write_marks(tmp_path, drift_ppm=0, offset=0.9, minutes=60)
    mic = [{"start": 3600.2, "end": 3601.0, "text": "Согласен", "speakers": []}]
    system = [{"start": 3600.6, "end": 3601.5, "text": "Тогда решили", "speakers": ["S1"]}]
    before = m.merge_tracks(mic, system)
    assert [turn["source"] for turn in before] == ["mic", "system"]
    shifted, _ = ts.apply(tmp_path, mic, 3600)
    after = m.merge_tracks(shifted, system)
    assert [turn["source"] for turn in after] == ["system", "mic"]


def test_run_meeting_aligns_tracks_and_reports(tmp_path, monkeypatch):
    """`run_meeting` без моделей: со `sync.jsonl` реплика «Я» встаёт после ответа собеседника, в
    `transcript.json` — `track_sync`, файл по схеме; без файла — порядок и документ как раньше."""
    from test_meeting_folder import schema, validate

    def seg(start, end, text, speakers=None):
        return {"start": start, "end": end, "text": text, "speakers": speakers or []}

    segments = {
        "mic": [seg(3600.2, 3601.0, "Согласен")],
        "system": [seg(3600.6, 3601.5, "Тогда решили", ["speaker_0"])],
    }
    monkeypatch.setattr(m, "track_usable", lambda path: (bool(path), 3700.0))
    monkeypatch.setattr(m, "run_track", lambda command, **kwargs: None)
    monkeypatch.setattr(m, "load_segments", lambda output: [dict(s) for s in segments[output.name.split("-")[0]]])

    plain = tmp_path / "2026-12-21-100000"
    m.run_meeting({"mic": "/m.wav", "system": "/s.wav", "out_dir": str(plain)}, lambda event: None)
    data = json.loads((plain / "transcript.json").read_text(encoding="utf-8"))
    assert [turn["source"] for turn in data["turns"]] == ["mic", "system"]
    assert "track_sync" not in data

    synced = tmp_path / "2026-12-21-110000"
    synced.mkdir()
    write_marks(synced, drift_ppm=0, offset=0.9, minutes=62)
    m.run_meeting({"mic": "/m.wav", "system": "/s.wav", "out_dir": str(synced)}, lambda event: None)
    data = json.loads((synced / "transcript.json").read_text(encoding="utf-8"))
    assert [turn["source"] for turn in data["turns"]] == ["system", "mic"]
    assert data["track_sync"]["applied"] is True
    assert data["track_sync"]["offset_seconds"] == pytest.approx(0.9, abs=0.003)
    assert validate(data, schema("meeting-transcript.schema.json")) == []
