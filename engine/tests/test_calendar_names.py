"""Имя собеседника из календаря: ставим, только когда сошлось всё; иначе — подсказка или ничего."""
from __future__ import annotations

import pytest

from mostik_engine import calendar_names as cn

ME = {"name": "Антон Петров", "self": True}
IVAN = "Иван Сидоров"


def turns(**seconds):
    at, result = 0.0, []
    for label, length in seconds.items():
        result.append({"source": "system", "label": label, "start": at, "end": at + length})
        at += length
    return [*result, {"source": "mic", "label": "Я", "start": at, "end": at + 30}]


def manifest(match="time", started="2026-12-01T12:02:00+03:00", **calendar):
    return {"started": started, "calendar": {"match": match, "start": "2026-12-01T12:00:00+03:00",
                                             "end": "2026-12-01T12:30:00+03:00", **calendar}}


def window(*present, count=None, own=("Антон Петров",)):
    return [{"at": 1.0, "active": [], "unmuted": [], "self": list(own), "present": [*own, *present],
             "count": count, "title": None, "source": "zoom"}]


def run(people, meta=None, events=(), voices=None, named=None, own=("Антон Петров",)):
    attendees = [item if isinstance(item, dict) else {"name": item, "self": False} for item in people]
    event = cn.read_event(attendees, meta, list(events), own)
    return cn.decide(turns(**(voices or {"S1": 60})), event, list(events), own=own, named=named), event


@pytest.mark.parametrize("meta", [None, manifest(), manifest("call_id"), manifest("title"), manifest("manual")])
def test_one_on_one_is_named(meta):
    assert run([ME, IVAN], meta)[0].names == {"S1": IVAN}


def test_window_confirms_even_late_or_ambiguous_event():
    late = manifest(started="2026-12-01T12:25:00+03:00", rivals=1)
    for name in (IVAN, "Ivan Sidorov", "Ваня Сидоров", "Иван С."):
        assert run([ME, IVAN], late, window(name))[0].names == {"S1": IVAN}, name


@pytest.mark.parametrize("meta, reason", [
    (manifest(rivals=1), "rivals"),
    (manifest(started="2026-12-01T12:25:00+03:00"), "off_time"),
    (manifest(started="2026-12-01T11:30:00+03:00"), "off_time"),
])
def test_doubtful_event_only_suggests(meta, reason):
    decision, event = run([ME, IVAN], meta)
    assert (decision.names, decision.hints, decision.reason) == ({}, {"S1": [IVAN]}, reason)
    assert not event.trusted


def test_doubts_do_not_touch_event_found_by_call_code():
    assert run([ME, IVAN], manifest("call_id", started="2026-12-01T12:25:00+03:00", rivals=2))[0].names == {"S1": IVAN}


def test_someone_else_in_window():
    decision, event = run([ME, IVAN], manifest(), window("Мария Орлова"))
    assert decision.names == {} and decision.hints == {"S1": [IVAN]} and not event.trusted
    # По коду звонка событие то самое, просто пришёл другой: имя всё равно не ставим.
    decision, event = run([ME, IVAN], manifest("call_id"), window("Мария Орлова"))
    assert decision.names == {} and decision.hints == {"S1": [IVAN]} and event.trusted


def test_more_people_than_invited():
    for events in (window(count=3), window(IVAN, "Мария Орлова")):
        decision, _ = run([ME, IVAN], manifest("call_id"), events)
        assert decision.names == {} and decision.hints == {"S1": [IVAN]} and decision.reason == "many_people"
    decision, _ = run([ME, IVAN], manifest("call_id"), voices={"S1": 60, "S2": 20})
    assert decision.names == {} and decision.hints == {"S1": [IVAN]} and decision.reason == "many_voices"


def test_own_tile_not_recognised_does_not_veto():
    # Кто в окне я, неизвестно: вторая плитка может быть моей.
    events = window("Anton P", IVAN, own=())
    assert run([ME, IVAN], manifest(), events, own=())[0].names == {"S1": IVAN}


def test_group_is_not_guessed_but_last_one_is_suggested():
    people = [ME, IVAN, "Мария Орлова"]
    assert run(people, manifest("call_id"))[0] == cn.Decision(reason="not_one_invited")
    decision, _ = run(people, manifest("call_id"), voices={"S1": 60, "S2": 60}, named={"S1": "Мария Орлова"})
    assert decision.names == {} and decision.hints == {"S2": [IVAN]}
    # Двое без имени на одного оставшегося — кто из них он, неизвестно.
    decision, _ = run(people, manifest("call_id"), voices={"S1": 60, "S2": 60, "S3": 9}, named={"S1": "Мария Орлова"})
    assert decision.names == {} and decision.hints == {}


def test_bots_lists_and_owner_are_not_interlocutors():
    assert run([ME, IVAN, "Fireflies.ai Notetaker"])[0].names == {"S1": IVAN}
    assert run([ME, "team@example.com"])[0].names == {}
    assert run([ME, "Команда продукта"])[0].names == {}
    assert run(["anton.petrov@example.com", IVAN])[0].names == {"S1": IVAN}
    # Тёзка — не я: приглашён один, и это не владелец.
    assert run(["Антон Лосев"], own=("Антон",))[0].names == {"S1": "Антон Лосев"}


@pytest.mark.parametrize("raw, shown", [
    ("petr.ivanov@example.com", "Petr Ivanov"), ("pivanov@example.com", "pivanov"),
    ("petr.ivanov1@example.com", "petr.ivanov1"), ("Пётр  Иванов", "Пётр Иванов"),
])
def test_display_of_email(raw, shown):
    assert cn.display(raw) == shown


def test_same_human():
    assert cn.same_human("Петя Иванов", "Пётр Иванов") and cn.same_human("Ксюша", "Ксения Орлова")
    assert not cn.same_human("Мария Смирнова", "Мария Иванова") and not cn.same_human("Павел К.", "Павел Орлов")
    assert not cn.same_human("Алексей", "Александр Орлов") and cn.same_human("Лёша", "Алексей Орлов")
    assert not cn.same_human("iPhone", "Иван Сидоров")


# --- вся расшифровка: календарь вместе с окном звонка ----------------------------------------

def transcribe(folder, monkeypatch, attendees, *, meta=None, events=(), voices=1):
    import json

    from mostik_engine import meeting, meeting_folder

    folder.mkdir()
    if meta:
        meeting_folder.update_manifest(folder, {**meta, "attendees": [{"name": n, "self": False} for n in attendees]})
    if events:
        (folder / "speaker-timeline.jsonl").write_text("\n".join(json.dumps(e, ensure_ascii=False) for e in events),
                                                       encoding="utf-8")

    def segment(start, end, text, speaker):
        return {"start": start, "end": end, "text": text, "speakers": [speaker]}

    system = [segment(3 + i * 10, 11 + i * 10, f"Реплика номер {i} про разное.", f"v{i % voices}") for i in range(4)]
    monkeypatch.setattr(meeting, "track_usable", lambda path: (bool(path), 50.0))
    monkeypatch.setattr(meeting, "diarization_problem", lambda **kw: None)
    monkeypatch.setattr(meeting, "run_track", lambda command, **kw: None)
    monkeypatch.setattr(meeting, "load_segments", lambda output: system if output.name.startswith("system") else [
        segment(0, 2, "Добрый день, начнём.", "me")])
    meeting.run_meeting({"mic": "/m.wav", "system": "/s.wav", "out_dir": str(folder), "attendees": attendees,
                         "owner": "Антон Петров"}, lambda event: None)
    return json.loads((folder / "transcript.json").read_text(encoding="utf-8"))


def test_transcript_names_by_calendar_and_window(tmp_path, monkeypatch):
    label = "Собеседник 1"
    good = transcribe(tmp_path / "a", monkeypatch, ["petr.ivanov@example.com"], meta=manifest())
    assert good["speaker_names"] == {label: "Petr Ivanov"} and good["speaker_name_sources"] == {label: "calendar"}
    # Чужое событие: имя даёт окно звонка, приглашённый — только подсказка.
    other = transcribe(tmp_path / "b", monkeypatch, [IVAN], meta=manifest(), events=window("Мария Орлова"))
    assert other["speaker_names"] == {label: "Мария Орлова"} and other["calendar_doubt"] == "other_person"
    assert other["speaker_hints"] == {label: [IVAN]}
    late = transcribe(tmp_path / "c", monkeypatch, [IVAN], meta=manifest(rivals=1))
    assert late["speaker_names"] == {} and late["speaker_hints"] == {label: [IVAN]}


def test_choosing_event_by_hand_names_and_detaching_unnames(tmp_path, monkeypatch):
    import json

    from mostik_engine import meeting_folder as mf

    folder, label = tmp_path / "m", "Собеседник 1"
    transcribe(folder, monkeypatch, ["Ян Пример"], meta=manifest(rivals=1))

    def sync(patch):
        mf.update_manifest(folder, patch)
        mf.sync_title(folder)
        return json.loads((folder / "transcript.json").read_text(encoding="utf-8"))

    chosen = sync({"calendar": {"event_id": "q", "match": "manual"}, "attendees": [{"name": IVAN, "self": False}]})
    assert chosen["speaker_names"] == {label: IVAN} and "speaker_hints" not in chosen and "calendar_doubt" not in chosen
    assert {t["speaker"] for t in chosen["turns"]} == {"Я", IVAN}
    gone = sync({"calendar": None, "attendees": [], "calendar_detached": True})
    assert gone["speaker_names"] == {} and "speaker_hints" not in gone and "speaker_evidence" not in gone
    assert {t["speaker"] for t in gone["turns"]} == {"Я", label}


def test_manual_name_survives_event_change(tmp_path, monkeypatch):
    import json

    from mostik_engine import meeting_folder as mf
    from mostik_engine import meeting_speakers

    folder, label = tmp_path / "m", "Собеседник 1"
    transcribe(folder, monkeypatch, ["Ян Пример"], meta=manifest())
    meeting_speakers.rename(folder, label, "Ада")
    mf.update_manifest(folder, {"calendar": {"event_id": "q", "match": "manual"}, "attendees": [{"name": IVAN, "self": False}]})
    mf.sync_title(folder)
    assert json.loads((folder / "transcript.json").read_text(encoding="utf-8"))["speaker_names"] == {label: "Ада"}


def test_confirming_the_same_doubtful_event_names(tmp_path, monkeypatch):
    import json

    from mostik_engine import meeting_folder as mf
    from mostik_engine import meeting_speakers

    folder, label = tmp_path / "m", "Собеседник 1"
    before = transcribe(folder, monkeypatch, [IVAN], meta=manifest(rivals=1))
    assert before["speaker_names"] == {} and before["calendar_doubt"] == "rivals"
    mf.update_manifest(folder, {"calendar": {"match": "manual"}})

    def sync():
        mf.sync_title(folder)
        return json.loads((folder / "transcript.json").read_text(encoding="utf-8"))

    after = sync()
    assert after["speaker_names"] == {label: IVAN} and "calendar_doubt" not in after
    # Имя, которое человек потом убрал, следующая сверка не возвращает.
    meeting_speakers.unname(folder, label)
    assert sync()["speaker_names"] == {}
