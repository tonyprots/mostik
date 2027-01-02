"""Все источники имён на одной встрече: окно звонка мельком, календарь, разговор и голос вместе."""
from __future__ import annotations

import json

from test_calendar_names import IVAN, manifest

from mostik_engine import meeting, meeting_folder
from mostik_engine import name_evidence as ne

A, B = "Собеседник 1", "Собеседник 2"
MARIA = "Мария Орлова"


def transcribe(folder, monkeypatch, attendees, replies, glimpses=()):
    """`replies` — [(голос | None — мой микрофон, текст)], по 20 с; `glimpses` — [(секунда, кто подсвечен)] на 2 с."""
    folder.mkdir()
    meeting_folder.update_manifest(folder, {**manifest("call_id"), "attendees": [{"name": n, "self": False} for n in attendees]})
    rows = []
    for at, name in glimpses:
        row = {"self": ["Антон Петров"], "unmuted": [], "present": [], "count": None, "title": None, "source": "zoom"}
        rows += [{**row, "at": at, "active": [name]}, {**row, "at": at + 2, "active": []}]
    (folder / "speaker-timeline.jsonl").write_text("\n".join(json.dumps(r, ensure_ascii=False) for r in rows), encoding="utf-8")
    tracks = {"system": [], "mic": []}
    for i, (voice, text) in enumerate(replies):
        tracks["system" if voice else "mic"].append(
            {"start": i * 20, "end": i * 20 + 19, "text": text, "speakers": [voice or "me"]})
    monkeypatch.setattr(meeting, "track_usable", lambda path: (bool(path), 400.0))
    monkeypatch.setattr(meeting, "diarization_problem", lambda **kw: None)
    monkeypatch.setattr(meeting, "run_track", lambda command, **kw: None)
    monkeypatch.setattr(meeting, "load_segments",
                        lambda output: tracks["system" if output.name.startswith("system") else "mic"])
    meeting.run_meeting({"mic": "/m.wav", "system": "/s.wav", "out_dir": str(folder), "attendees": attendees,
                         "owner": "Антон Петров"}, lambda event: None)
    document = json.loads((folder / "transcript.json").read_text(encoding="utf-8"))
    return document


PLAIN = [("v0", f"Реплика {i} про разное.") if i % 2 else (None, "Понятно, дальше.") for i in range(12)]
TALK = [(None, "Мария, что со сроками?"), ("v0", "Сроки прежние, успеваем."), (None, "Спасибо, Мария."),
        ("v0", "Пожалуйста."), (None, "Мария, а бюджет?"), ("v0", "Бюджет согласован."), (None, "Хорошо, понял."),
        ("v0", "Тогда до завтра.")]


def test_two_glimpses_beat_the_calendar_and_the_talk(tmp_path, monkeypatch):
    window = transcribe(tmp_path / "a", monkeypatch, [IVAN], PLAIN, [(25, MARIA), (65, MARIA)])
    assert window["speaker_names"] == {A: MARIA} and window["speaker_name_sources"] == {A: "zoom"}
    both = transcribe(tmp_path / "b", monkeypatch, [IVAN], TALK, [(25, IVAN), (65, IVAN)])
    assert both["speaker_names"] == {A: IVAN} and both["speaker_hints"] == {A: ["Мария"]}


def test_calendar_and_talk_agree_or_leave_the_label(tmp_path, monkeypatch):
    assert transcribe(tmp_path / "a", monkeypatch, [MARIA], TALK)["speaker_names"] == {A: MARIA}
    argue = transcribe(tmp_path / "b", monkeypatch, [IVAN], TALK)
    assert argue["speaker_names"] == {} and sorted(argue["speaker_hints"][A]) == [IVAN, "Мария"]
    # Один момент в окне имени не даёт, но календарному имени уже не верим.
    once = transcribe(tmp_path / "c", monkeypatch, [IVAN], PLAIN, [(25, MARIA)])
    assert once["speaker_names"] == {} and once["speaker_hints"] == {A: [IVAN]}


def test_window_names_one_and_the_last_invited_is_only_suggested(tmp_path, monkeypatch):
    two = [("v0", "Реплика."), ("v1", "Другая реплика.")] * 6
    document = transcribe(tmp_path / "a", monkeypatch, [IVAN, MARIA], two, [(5, IVAN), (45, IVAN)])
    assert document["speaker_names"] == {A: IVAN} and document["speaker_hints"] == {B: [MARIA]}


def test_voice_checks_a_name_seen_twice():
    seen = ne.evidence(A, IVAN, "zoom", 0.87)
    assert ne.decide([seen, ne.evidence(A, IVAN, "voice", denies=True)]).named[A].name == IVAN
    assert ne.decide([seen, ne.evidence(A, IVAN, "voice", 0.9, denies=True)]).named == {}
