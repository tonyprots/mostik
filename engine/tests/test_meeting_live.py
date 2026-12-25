"""Ремонт говорящих (W17): вся метка — другому говорящему. Данные синтетические, папка — tmp_path."""

from __future__ import annotations

import io
import json

import pytest

from mostik_engine import meeting_speakers as ms
from mostik_engine.personal_glossary import PersonalGlossary
from mostik_engine.server import Engine


def write_meeting(folder):
    folder.mkdir(parents=True, exist_ok=True)
    turns = [
        {"speaker": "Я", "source": "mic", "start": 0.0, "end": 2.0, "text": "Начнём"},
        {"speaker": "Анна", "label": "Собеседник 1", "source": "system", "start": 2.5, "end": 5.0, "text": "Да"},
        {"speaker": "Собеседник 2", "label": "Собеседник 2", "source": "system", "start": 5.5, "end": 8.0,
         "text": "Это я, Анна", "review": True, "speaker_alternatives": [{"label": "Собеседник 1", "share": 0.4}]},
        {"speaker": "Анна + Собеседник 2", "label": "Собеседник 1 + Собеседник 2", "source": "system",
         "start": 8.0, "end": 9.0, "text": "Угу"},
        {"speaker": "Собеседник 3", "label": "Собеседник 3", "source": "system", "start": 9.5, "end": 11.0, "text": "Борис"},
    ]
    document = {
        "id": folder.name, "date": "2026-10-12T15:30", "duration_seconds": 11.0, "marks": [],
        "speaker_names": {"Собеседник 1": "Анна", "Собеседник 2": "Ошибка"},
        "voices": {"suggestions": [{"label": "Собеседник 2", "name": "Вера", "person_id": "p1"}]},
        "turns": [{"id": i, **t} for i, t in enumerate(turns)],
    }
    (folder / "transcript.json").write_text(json.dumps(document, ensure_ascii=False), encoding="utf-8")
    return folder


def test_merge_moves_every_turn_and_collapses_overlap(tmp_path):
    folder = write_meeting(tmp_path / "2026-10-12-153000")
    result = ms.merge_label(folder, "Собеседник 2", "Собеседник 1")
    assert result["moved"] == 2 and result["speaker"] == "Анна"
    document = json.loads((folder / "transcript.json").read_text(encoding="utf-8"))
    turns = document["turns"]
    assert [t["speaker"] for t in turns] == ["Я", "Анна", "Анна", "Анна", "Собеседник 3"]
    assert turns[3]["label"] == "Собеседник 1", "перекрытие «А + А» схлопнулось"
    assert "review" not in turns[2] and "speaker_alternatives" not in turns[2]
    assert "Собеседник 2" not in document["speaker_names"]
    assert document["voices"]["suggestions"] == []
    assert "Собеседник 2" not in document["participants"]
    markdown = (folder / "transcript.md").read_text(encoding="utf-8")
    assert "**Анна** [00:05] Это я, Анна" in markdown


def test_merge_into_unnamed_label_keeps_label_as_name(tmp_path):
    folder = write_meeting(tmp_path / "m")
    ms.merge_label(folder, "Собеседник 3", "Собеседник 2")
    turns = json.loads((folder / "transcript.json").read_text(encoding="utf-8"))["turns"]
    assert turns[4]["label"] == "Собеседник 2" and turns[4]["speaker"] == "Ошибка"


@pytest.mark.parametrize("source,target", [("Я", "Собеседник 1"), ("Собеседник 1", "Я"),
                                           ("Собеседник 9", "Собеседник 1"), ("Собеседник 1", "Собеседник 1")])
def test_merge_refuses_me_unknown_and_same(tmp_path, source, target):
    folder = write_meeting(tmp_path / "m")
    before = (folder / "transcript.json").read_bytes()
    with pytest.raises(ms.SpeakerEditError):
        ms.merge_label(folder, source, target)
    assert (folder / "transcript.json").read_bytes() == before


def test_speaker_merge_command(tmp_path):
    folder = write_meeting(tmp_path / "m")
    out = io.StringIO()
    engine = Engine(out, pool=object(), verifier=type("V", (), {"stop": lambda self: None})(), polishers={},
                    personal=PersonalGlossary(tmp_path / "glossary.yaml", import_transcriber=False))
    engine.handle_line(json.dumps({"cmd": "speaker_merge", "id": 7, "folder": str(folder),
                                   "source": "Собеседник 3", "target": "Собеседник 1"}))
    engine.handle_line(json.dumps({"cmd": "speaker_merge", "id": 8, "folder": str(folder),
                                   "source": "Я", "target": "Собеседник 1"}))
    replies = [json.loads(line) for line in out.getvalue().splitlines()]
    ok = next(r for r in replies if r.get("id") == 7)
    assert ok["ok"] and ok["moved"] == 1 and ok["speaker"] == "Анна"
    failed = next(r for r in replies if r.get("id") == 8)
    assert failed["ok"] is False and failed["code"] == "speaker"


# --- Отмена правок говорящих ------------------------------------------------------------


def _engine(tmp_path, out):
    return Engine(out, pool=object(), verifier=type("V", (), {"stop": lambda self: None})(), polishers={},
                  personal=PersonalGlossary(tmp_path / "glossary.yaml", import_transcriber=False))


def _replies(out):
    return {r["id"]: r for r in map(json.loads, out.getvalue().splitlines()) if "id" in r}


def test_undo_returns_transcript_and_markdown_before_merge(tmp_path):
    folder = write_meeting(tmp_path / "2026-10-12-153000")
    out = io.StringIO()
    engine = _engine(tmp_path, out)
    engine.handle_line(json.dumps({"cmd": "speaker_merge", "id": 1, "folder": str(folder),
                                   "source": "Собеседник 2", "target": "Собеседник 1"}))
    merged = (folder / "transcript.json").read_text(encoding="utf-8")
    engine.handle_line(json.dumps({"cmd": "speaker_merge", "id": 2, "folder": str(folder),
                                   "source": "Собеседник 3", "target": "Собеседник 1"}))
    replies = _replies(out)
    assert replies[1]["undo"] == 1 and replies[2]["undo"] == 2
    engine.handle_line(json.dumps({"cmd": "speaker_undo", "id": 3, "folder": str(folder)}))
    assert _replies(out)[3] == {**_replies(out)[3], "ok": True, "undone": True, "undo": 1}
    assert (folder / "transcript.json").read_text(encoding="utf-8") == merged
    assert "**Собеседник 3** [00:09] Борис" in (folder / "transcript.md").read_text(encoding="utf-8")
    engine.handle_line(json.dumps({"cmd": "speaker_undo", "id": 4, "folder": str(folder)}))
    speakers = [t["speaker"] for t in json.loads((folder / "transcript.json").read_text(encoding="utf-8"))["turns"]]
    assert speakers == ["Я", "Анна", "Собеседник 2", "Анна + Собеседник 2", "Собеседник 3"]
    engine.handle_line(json.dumps({"cmd": "speaker_undo", "id": 5, "folder": str(folder)}))
    assert _replies(out)[5]["ok"] is False and _replies(out)[5]["code"] == "speaker"


def test_failed_or_empty_edit_leaves_nothing_to_undo(tmp_path):
    folder = write_meeting(tmp_path / "m")
    out = io.StringIO()
    engine = _engine(tmp_path, out)
    engine.handle_line(json.dumps({"cmd": "speaker_merge", "id": 1, "folder": str(folder),
                                   "source": "Я", "target": "Собеседник 1"}))
    assert _replies(out)[1]["ok"] is False and ms.undo_depth(folder) == 0
    rename = {"cmd": "speaker_rename", "folder": str(folder), "label": "Собеседник 3", "name": "Борис"}
    engine.handle_line(json.dumps({**rename, "id": 2}))
    # Второй раз то же имя — расшифровка не меняется, второго шага отмены нет.
    engine.handle_line(json.dumps({**rename, "id": 3}))
    assert _replies(out)[2]["undo"] == 1 and _replies(out)[3]["undo"] == 1


def test_undo_keeps_last_twenty_snapshots(tmp_path):
    folder = write_meeting(tmp_path / "m")
    for _ in range(ms.UNDO_KEEP + 5):
        ms.snapshot(folder)
    assert ms.undo_depth(folder) == ms.UNDO_KEEP


def test_undo_keeps_current_title(tmp_path):
    folder = write_meeting(tmp_path / "m")
    ms.snapshot(folder)
    document = json.loads((folder / "transcript.json").read_text(encoding="utf-8"))
    document["title"] = "Новое название"
    ms.save(folder, document)
    ms.undo(folder)
    assert json.loads((folder / "transcript.json").read_text(encoding="utf-8"))["title"] == "Новое название"


def test_undo_keeps_edited_mark(tmp_path):
    folder = write_meeting(tmp_path / "m")
    path = folder / "transcript.json"
    document = json.loads(path.read_text(encoding="utf-8"))
    document["marks"] = [{"at": 1.0, "text": "старая пометка"}]
    ms.save(folder, document)
    ms.snapshot(folder)
    document["marks"] = [{"at": 1.0, "text": "новая пометка"}]
    ms.save(folder, document)
    ms.undo(folder)
    assert json.loads(path.read_text(encoding="utf-8"))["marks"][0]["text"] == "новая пометка"
    assert "новая пометка" in (folder / "transcript.md").read_text(encoding="utf-8")


def test_new_transcript_clears_undo(tmp_path):
    folder = write_meeting(tmp_path / "m")
    ms.snapshot(folder)
    other = folder / "history" / "summary-1.md"
    other.write_text("сводка", encoding="utf-8")
    ms.clear_undo(folder)
    assert ms.undo_depth(folder) == 0 and other.is_file()


def test_forgotten_voice_does_not_return_with_undo(tmp_path):
    from mostik_engine import voices

    folder = write_meeting(tmp_path / "meetings" / "m")
    path = folder / "transcript.json"
    document = json.loads(path.read_text(encoding="utf-8"))
    document["voices"] = {"suggestions": [{"label": "Собеседник 1", "person_id": "p1", "name": "Борис"}], "pending": ["x"]}
    path.write_text(json.dumps(document, ensure_ascii=False), encoding="utf-8")
    ms.snapshot(folder)
    assert voices.drop_person_suggestions(tmp_path / "meetings", None) == 1  # снимок в счёт встреч не идёт
    ms.undo(folder)
    restored = json.loads(path.read_text(encoding="utf-8"))["voices"]
    assert restored["suggestions"] == [] and restored["pending"] == []
