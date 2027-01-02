"""Общее правило имён: подсказки разных источников → одно имя или честная метка."""
from __future__ import annotations

from test_speaker_context import GROUP, load, meeting
from mostik_engine import meeting_speakers
from mostik_engine.name_evidence import decide, evidence, family, submit

A, B = "Собеседник 1", "Собеседник 2"
PEOPLE = ["Тимур Белов", "Ксения Орлова"]


def names(decision):
    return {label: item.name for label, item in decision.named.items()}


def test_families():
    assert [family(s) for s in ("zoom", "telemost,zoom", "captions:teams", "video:meet", "zoom:roster",
                                "telemost-desktop:count+title", "calendar", "context", "voice", "timeline")] == [
        "window", "window", "captions", "video", "roster", "calendar", "calendar", "context", "voice", "window"]


def test_seen_beats_guess():
    d = decide([evidence(A, "Тимур Белов", "calendar"), evidence(A, "Ксения Орлова", "zoom")], attendees=PEOPLE)
    assert names(d) == {A: "Ксения Орлова"} and d.hints == {A: ["Тимур Белов"]}
    assert d.named[A].source == "zoom"


def test_equal_guesses_conflict_leave_label():
    d = decide([evidence(A, "Тимур Белов", "calendar"), evidence(A, "Ксения Орлова", "context")], attendees=PEOPLE)
    assert names(d) == {} and sorted(d.hints[A]) == sorted(PEOPLE)
    # Так же спорят два увиденных.
    assert names(decide([evidence(A, "Тимур Белов", "zoom"), evidence(A, "Ксения Орлова", "video:zoom")])) == {}


def test_weak_guesses_add_up_across_families_only():
    medium = evidence(A, "Ксюша", "context", "medium")
    assert names(decide([medium], attendees=PEOPLE)) == {}
    assert names(decide([medium, evidence(A, "Ксения Орлова", "context", 0.65)], attendees=PEOPLE)) == {}
    d = decide([medium, evidence(A, "Ксения Орлова", "voice")], attendees=PEOPLE)
    assert names(d) == {A: "Ксения Орлова"} and d.named[A].source == "context"


def test_voice_alone_never_names():
    d = decide([evidence(A, "Тимур Белов", "voice", 0.99)], attendees=PEOPLE)
    assert names(d) == {} and d.hints == {A: ["Тимур Белов"]}


def test_uninvited_guess_blocks_but_does_not_name():
    # В окне один человек, в календаре другой: календарное имя было бы чужим.
    d = decide([evidence(A, "Вера Серова", "zoom:roster"), evidence(A, "Тимур Белов", "calendar")],
               attendees=["Тимур Белов"])
    assert names(d) == {} and d.hints[A] == ["Вера Серова", "Тимур Белов"]
    # Увиденный гость без приглашения — имя.
    assert names(decide([evidence(A, "Вера Серова", "zoom")], attendees=["Тимур Белов"])) == {A: "Вера Серова"}


def test_denial():
    guess, seen = evidence(A, "Тимур Белов", "calendar"), evidence(A, "Тимур Белов", "zoom")
    no = evidence(A, "Тимур Белов", "voice", 0.7, denies=True)
    assert names(decide([guess, no])) == {} and names(decide([seen, no])) == {A: "Тимур Белов"}
    assert names(decide([seen, evidence(A, "Тимур Белов", "voice", 0.95, denies=True)])) == {}


def test_one_name_two_labels():
    both = [evidence(A, "Ксения Орлова", "context"), evidence(B, "Ксения Орлова", "context")]
    assert names(decide(both)) == {}
    assert names(decide([both[0], evidence(A, "Ксюша", "voice"), evidence(B, "Ксения Орлова", "context")],
                        attendees=PEOPLE)) == {}
    assert names(decide([evidence(A, "Ксения Орлова", "zoom"), both[1]])) == {A: "Ксения Орлова"}
    assert names(decide([evidence(A, "Ксения Орлова", "zoom:roster"), evidence(B, "Ксения Орлова", "zoom:roster")])) == {
        A: "Ксения Орлова", B: "Ксения Орлова"}


def test_own_name_and_namesakes():
    assert names(decide([evidence(A, "Олег", "context")], own=["Олег Петров"])) == {}
    # Две Ксении в приглашении: которая — неизвестно.
    assert names(decide([evidence(A, "Ксюша", "context")], attendees=["Ксения Орлова", "Ксения Белая"])) == {}


def test_submit_manual_wins_and_rejected_does_not_return(tmp_path):
    folder = meeting(tmp_path, GROUP, attendees=["Тимур Белов", "Ксения Орлова"])
    meeting_speakers.rename(folder, A, "Вера")
    submit(folder, [evidence(A, "Тимур Белов", "zoom"), evidence(B, "Ксюша", "context")])
    assert load(folder)["speaker_names"] == {A: "Вера", B: "Ксения Орлова"}
    meeting_speakers.unname(folder, B)
    submit(folder, [evidence(B, "Ксюша", "context")])
    assert load(folder)["speaker_names"] == {A: "Вера"}


def test_submit_contradiction_removes_guess_and_new_evidence_replaces_old(tmp_path):
    folder = meeting(tmp_path, GROUP, attendees=PEOPLE)
    submit(folder, [evidence(A, "Тимур Белов", "calendar")])
    assert load(folder)["turns"][1]["speaker"] == "Тимур Белов"
    submit(folder, [evidence(A, "Ксения Орлова", "context")])
    document = load(folder)
    assert document["speaker_names"] == {} and set(document["speaker_hints"][A]) == set(PEOPLE)
    submit(folder, [evidence(A, "Тимур Белов", "context")])
    document = load(folder)
    assert document["speaker_names"] == {A: "Тимур Белов"} and "speaker_hints" not in document


def test_submit_swaps_names_without_merging_labels(tmp_path):
    folder = meeting(tmp_path, GROUP, attendees=PEOPLE)
    submit(folder, [evidence(A, "Тимур Белов", "zoom"), evidence(B, "Ксения Орлова", "zoom")])
    submit(folder, [evidence(A, "Ксения Орлова", "zoom"), evidence(B, "Тимур Белов", "zoom")])
    document = load(folder)
    assert document["speaker_names"] == {A: "Ксения Орлова", B: "Тимур Белов"}
    assert [meeting_speakers.turn_label(t) for t in document["turns"][1:4]] == [A, "Я", B]
    assert document["turns"][3]["speaker"] == "Тимур Белов"
