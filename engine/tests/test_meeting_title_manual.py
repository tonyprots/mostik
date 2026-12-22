"""Название встречи, введённое человеком, и событие, снятое со встречи.

Чужое событие календаря (запись после другого звонка получила название идущего события) чинится
в приложении; движок обязан не вернуть его обратно: сводка, расшифровка из очереди и миграция не
перебивают `title_source: manual`, а снятое событие не отдаёт название и участников из команды.
Все встречи синтетические, в tmp_path.
"""
from __future__ import annotations

import json

from test_meeting_ai import FakeBackend, turns_of, write_meeting
from test_meeting_templates import topic_answer
from test_protocol import engine, send  # noqa: F401 — фикстура engine
from mostik_engine import index as ix
from mostik_engine import meeting_ai as mai
from mostik_engine import meeting_folder as mf
from mostik_engine import meeting_store


def test_summary_topic_never_replaces_manual_title(tmp_path):
    folder = write_meeting(tmp_path / "2026-12-22-100000", turns_of(4), title=None)
    mf.update_manifest(folder, {"title": "Разбор релиза", "title_source": "manual"})
    backends = {"claude": FakeBackend(topic_answer(["Бюджет"], topic="бюджет на мониторы"))}
    reply = mai.run_meeting_ai({"folder": str(folder), "backend": "claude"}, backends, None)
    manifest = mf.read_manifest(folder)
    assert manifest["title"] == "Разбор релиза" and manifest["title_source"] == "manual"
    assert reply["title"] == "Разбор релиза" and reply["title_source"] == "manual"
    # Прежнее имя того же значения тоже защищено.
    mf.update_manifest(folder, {"title_source": "user"})
    assert mai.apply_topic_title(folder, "Другая тема") == ("Разбор релиза", "user")


def test_transcript_from_queue_keeps_manual_title(tmp_path):
    folder = tmp_path / "2026-12-22-100000"
    folder.mkdir()
    mf.update_manifest(folder, {"title": "Разбор релиза", "title_source": "manual"})
    transcript = {"title": "Планирование Гамма", "turns": [], "duration_seconds": 10, "language": "ru"}
    manifest = mf.after_transcript(folder, {"attendees": []}, transcript)
    assert manifest["title"] == "Разбор релиза" and manifest["title_source"] == "manual"
    # Обычная встреча — как раньше: название события и источник «календарь».
    other = tmp_path / "2026-12-22-110000"
    other.mkdir()
    manifest = mf.after_transcript(other, {"attendees": []}, transcript)
    assert manifest["title"] == "Планирование Гамма" and manifest["title_source"] == "calendar"


def test_calendar_overrides_follow_manifest(tmp_path):
    folder = tmp_path / "2026-12-22-100000"
    folder.mkdir()
    event_people = ["Ада Условная"]
    # Ничего не тронуто — команда как есть (95 % встреч).
    mf.update_manifest(folder, {"title": "Планирование Гамма", "title_source": "calendar",
                                "calendar": {"event_id": "p", "title": "Планирование Гамма", "match": "time"}})
    assert mf.calendar_overrides(folder, "Планирование Гамма", event_people) == ("Планирование Гамма", event_people)
    # «Не эта встреча» после остановки: событие снято — ни названия, ни участников из команды.
    mf.update_manifest(folder, {"calendar": None, "attendees": [], "title": None, "title_source": "default",
                                "calendar_detached": True})
    assert mf.calendar_overrides(folder, "Планирование Гамма", event_people) == (None, [])
    # Вопрос «Это …?» без ответа — тоже ничего от события.
    pending = tmp_path / "2026-12-22-110000"
    pending.mkdir()
    mf.update_manifest(pending, {"calendar_suggestion": {"event_id": "p", "title": "Планирование Гамма"}})
    assert mf.calendar_overrides(pending, "Планирование Гамма", event_people) == (None, [])
    # Выбрано человеком — название и участники из манифеста.
    mf.update_manifest(pending, {"calendar": {"event_id": "q", "title": "Нужная", "match": "manual"},
                                 "attendees": [{"name": "Ян Пример", "self": False}], "calendar_suggestion": None,
                                 "title": "Нужная", "title_source": "calendar"})
    assert mf.calendar_overrides(pending, "Планирование Гамма", event_people) == (
        "Нужная", [{"name": "Ян Пример", "self": False}])
    # Ручное название главнее всего.
    mf.update_manifest(pending, {"title": "Свой заголовок", "title_source": "manual"})
    assert mf.calendar_overrides(pending, None, [])[0] == "Свой заголовок"


def test_retitled_command_updates_transcript_meeting_md_index_and_store(tmp_path, engine):
    eng, sink = engine
    root = tmp_path / "meetings"
    folder = write_meeting(root / "2026-12-22-100000", turns_of(3), title="Планирование Гамма")
    mf.update_manifest(folder, {"title": "Планирование Гамма", "title_source": "calendar"})
    mf.write_meeting_md(folder)
    index = ix.AskIndex(tmp_path / "index.sqlite")
    index.refresh([], meetings=root)
    assert index.retriever().search("реплика", k=1)[0].file_title == "Планирование Гамма"

    mf.update_manifest(folder, {"title": "Разбор релиза", "title_source": "manual"})
    send(eng, cmd="meeting_retitled", id=7, folder=str(folder))
    reply = sink.wait(lambda line: line.get("id") == 7)
    assert reply["title"] == "Разбор релиза" and reply["title_source"] == "manual"
    transcript = json.loads((folder / "transcript.json").read_text(encoding="utf-8"))
    assert transcript["title"] == "Разбор релиза"
    assert "Разбор релиза" in (folder / "meeting.md").read_text(encoding="utf-8")
    assert "Разбор релиза" in (folder / "transcript.md").read_text(encoding="utf-8")
    # Поиск и «Спросить» перечитывают изменённую расшифровку, MCP и архив читают манифест.
    index.refresh([], meetings=root)
    assert index.retriever().search("реплика", k=1)[0].file_title == "Разбор релиза"
    assert meeting_store.load(folder).title == "Разбор релиза"

    send(eng, cmd="meeting_retitled", id=8, folder=str(tmp_path / "нет"))
    assert sink.wait(lambda line: line.get("id") == 8).get("event") == "error"


def test_schema_knows_manual_title_and_calendar_correction():
    from test_meeting_folder import schema, validate

    manifest = schema("meeting-manifest.schema.json")["properties"]
    assert validate("manual", manifest["title_source"]) == []
    assert validate("manual", manifest["calendar"]["properties"]["match"]) == []
    suggestion = {"event_id": "p", "title": "Планирование Гамма", "start": "2026-12-22T10:00:00+03:00",
                  "end": "2026-12-22T11:00:00+03:00", "link": None, "attendees": ["Ада Условная"], "agenda": []}
    assert validate(suggestion, manifest["calendar_suggestion"]) == []
    assert validate(None, manifest["calendar_suggestion"]) == []
    assert validate(True, manifest["calendar_detached"]) == []
    assert validate(["telemost:11111111111"], manifest["call_ids"]) == []


def test_continued_recording_takes_event_from_manifest(tmp_path):
    """REC-6 и «Продолжить»: команда без события, а в манифесте оно решено при первом старте."""
    folder = tmp_path / "2026-12-22-100000"
    folder.mkdir()
    people = [{"name": "Ада Условная", "self": False}]
    mf.update_manifest(folder, {"title": "Планирование Гамма", "title_source": "calendar", "attendees": people,
                                "calendar": {"event_id": "p", "title": "Планирование Гамма", "match": "time"}})
    assert mf.calendar_overrides(folder, None, []) == ("Планирование Гамма", people)
    # Встреча без события — как раньше, пусто.
    bare = tmp_path / "2026-12-22-110000"
    bare.mkdir()
    mf.update_manifest(bare, {"title": None, "title_source": "default"})
    assert mf.calendar_overrides(bare, None, []) == (None, [])


def _named_meeting(folder):
    """Расшифрованная встреча, где «Собеседник 1» назван по календарю чужого события."""
    turns = turns_of(3)
    for turn in turns:
        if turn["speaker"] != "Я":
            turn["label"] = turn["speaker"]
            turn["speaker"] = "Ада Условная"
    write_meeting(folder, turns, title="Чужое событие")
    document = json.loads((folder / "transcript.json").read_text(encoding="utf-8"))
    labels = sorted({t["label"] for t in turns if t.get("label")})
    document.update({"attendees": ["Ада Условная"], "speaker_names": {label: "Ада Условная" for label in labels},
                     "speaker_name_sources": {label: "calendar" for label in labels}})
    (folder / "transcript.json").write_text(json.dumps(document, ensure_ascii=False), encoding="utf-8")
    mf.update_manifest(folder, {"title": "Чужое событие", "title_source": "calendar",
                                "attendees": [{"name": "Ада Условная", "self": False}],
                                "calendar": {"event_id": "p", "title": "Чужое событие", "match": "time"}})
    return labels


def _detach(folder):
    mf.update_manifest(folder, {"calendar": None, "attendees": [], "agenda": [], "calendar_detached": True,
                                "calendar_suggestion": None, "title": None, "title_source": "default"})


def test_detach_on_transcribed_meeting_clears_event_people(tmp_path):
    folder = tmp_path / "2026-12-22-100000"
    labels = _named_meeting(folder)
    assert labels and "Ада Условная" in meeting_store.load(folder).attendees
    _detach(folder)
    mf.sync_title(folder)
    document = json.loads((folder / "transcript.json").read_text(encoding="utf-8"))
    assert document["title"] is None and document["attendees"] == []
    assert document["speaker_names"] == {} and document["speaker_name_sources"] == {}
    assert all(t["speaker"] != "Ада Условная" for t in document["turns"])
    assert "Ада Условная" not in document["participants"]
    # Без события список участников — по репликам, как у любой встречи без календаря.
    assert "Ада Условная" not in meeting_store.load(folder).attendees
    assert "Ада Условная" not in (folder / "meeting.md").read_text(encoding="utf-8")
    assert "Ада Условная" not in (folder / "transcript.md").read_text(encoding="utf-8")


def test_detach_keeps_names_from_call_window_and_person(tmp_path):
    folder = tmp_path / "2026-12-22-100000"
    labels = _named_meeting(folder)
    document = json.loads((folder / "transcript.json").read_text(encoding="utf-8"))
    document["speaker_name_sources"] = {label: "manual" for label in labels}
    (folder / "transcript.json").write_text(json.dumps(document, ensure_ascii=False), encoding="utf-8")
    _detach(folder)
    mf.sync_title(folder)
    document = json.loads((folder / "transcript.json").read_text(encoding="utf-8"))
    assert document["attendees"] == []
    assert set(document["speaker_names"].values()) == {"Ада Условная"}, "имя, введённое человеком, остаётся"


def test_chosen_event_replaces_transcript_attendees(tmp_path):
    folder = tmp_path / "2026-12-22-100000"
    _named_meeting(folder)
    mf.update_manifest(folder, {"calendar": {"event_id": "q", "title": "Нужная", "match": "manual"},
                                "attendees": [{"name": "Ян Пример", "self": False}], "calendar_detached": False,
                                "title": "Нужная", "title_source": "calendar"})
    mf.sync_title(folder)
    document = json.loads((folder / "transcript.json").read_text(encoding="utf-8"))
    assert document["title"] == "Нужная" and document["attendees"] == ["Ян Пример"]
    assert document["speaker_names"] == {}, "догадка по чужому событию снята"
    # Нетронутое событие (95 % встреч) — расшифровка как была.
    other = tmp_path / "2026-12-22-110000"
    _named_meeting(other)
    mf.sync_title(other)
    document = json.loads((other / "transcript.json").read_text(encoding="utf-8"))
    assert document["attendees"] == ["Ада Условная"] and document["speaker_names"]


def test_rename_or_detach_while_transcribing_reaches_transcript(tmp_path):
    """Название прочитано `calendar_overrides`, потом переименовали — `after_transcript` чинит расшифровку."""
    folder = tmp_path / "2026-12-22-100000"
    write_meeting(folder, turns_of(3), title="Планирование Гамма")
    mf.update_manifest(folder, {"title": "Разбор релиза", "title_source": "manual"})
    transcript = json.loads((folder / "transcript.json").read_text(encoding="utf-8"))
    manifest = mf.after_transcript(folder, {"attendees": []}, transcript)
    assert manifest["title"] == "Разбор релиза"
    assert json.loads((folder / "transcript.json").read_text(encoding="utf-8"))["title"] == "Разбор релиза"
    assert (folder / "transcript.md").read_text(encoding="utf-8").startswith("# Разбор релиза")

    # Событие сняли посреди расшифровки: в манифест от него ничего не возвращается, расшифровка без людей.
    other = tmp_path / "2026-12-22-110000"
    _named_meeting(other)
    _detach(other)
    transcript = json.loads((other / "transcript.json").read_text(encoding="utf-8"))
    manifest = mf.after_transcript(other, {"attendees": [{"name": "Ада Условная", "self": False}]}, transcript)
    assert manifest["attendees"] == [] and manifest.get("title") is None
    assert "Ада Условная" not in meeting_store.load(other).attendees
    assert json.loads((other / "transcript.json").read_text(encoding="utf-8"))["title"] is None


# --- слияние с w5-data: движок — единственный писатель, правки приложения идут журналом -----------

def _journal_rename(folder, title):
    """Как `MeetingFolder.update` в приложении: строка в журнал папки, сам manifest.json не трогается."""
    from mostik_engine import manifest_outbox as ob

    with mf.manifest_file_lock(folder):
        ob.append(folder, {"id": f"rename-{title}", "patch": {"title": title, "title_source": "manual"},
                           "replace": [], "at": mf.now_iso()})


def test_rename_in_journal_wins_over_engine_patch_read_earlier(tmp_path, monkeypatch):
    """Переименование легло в журнал после того, как after_transcript прочитал манифест, но до его записи."""
    folder = tmp_path / "2026-12-22-100000"
    folder.mkdir()
    mf.update_manifest(folder, {"title": "Планирование Гамма", "title_source": "calendar"})
    real_read = mf.read_manifest
    calls = {"n": 0}

    def read_then_rename(path):
        manifest = real_read(path)
        calls["n"] += 1
        if calls["n"] == 1:  # первое чтение в after_transcript — ещё без правки
            _journal_rename(folder, "Разбор релиза")
        return manifest

    monkeypatch.setattr(mf, "read_manifest", read_then_rename)
    transcript = {"title": "Планирование Гамма", "turns": [], "duration_seconds": 10, "language": "ru"}
    manifest = mf.after_transcript(folder, {"attendees": []}, transcript)
    assert manifest["title"] == "Разбор релиза" and manifest["title_source"] == "manual"
    on_disk = json.loads((folder / mf.MANIFEST).read_text(encoding="utf-8"))
    assert on_disk["title"] == "Разбор релиза" and on_disk["title_source"] == "manual"
    # Тема из сводки тоже не перебивает ручное название, а явная миграция в `user` проходит.
    assert mf.update_manifest(folder, {"title": "Бюджет", "title_source": "summary"})["title"] == "Разбор релиза"
    assert mf.update_manifest(folder, {"title_source": "user"})["title_source"] == "user"


def test_retitled_command_flushes_journal_first(tmp_path, engine):
    eng, sink = engine
    folder = write_meeting(tmp_path / "2026-12-22-100000", turns_of(2), title="Планирование Гамма")
    mf.update_manifest(folder, {"title": "Планирование Гамма", "title_source": "calendar"})
    _journal_rename(folder, "Разбор релиза")
    send(eng, cmd="meeting_retitled", id=9, folder=str(folder))
    reply = sink.wait(lambda line: line.get("id") == 9)
    assert reply["title"] == "Разбор релиза" and reply["title_source"] == "manual"
    on_disk = json.loads((folder / mf.MANIFEST).read_text(encoding="utf-8"))
    assert on_disk["title"] == "Разбор релиза", "журнал разобран до ответа"
    assert not (folder / ".manifest-outbox.jsonl").exists()
    assert json.loads((folder / mf.TRANSCRIPT_JSON).read_text(encoding="utf-8"))["title"] == "Разбор релиза"


def test_topic_title_reports_manual_rename_from_outbox(tmp_path, monkeypatch):
    """Переименование человеком легло в журнал после чтения манифеста: ответ — ручное название."""
    from mostik_engine import manifest_outbox

    folder = tmp_path / "2026-12-22-120000"
    folder.mkdir()
    mf.update_manifest(folder, {"title": None, "title_source": "default"})
    real_read = mf.read_manifest

    def read_then_rename(path):
        manifest = real_read(path)
        manifest_outbox.append(path, {"id": "rename-1",
                                      "patch": {"title": "Ручное имя", "title_source": "manual"}})
        return manifest

    monkeypatch.setattr(mf, "read_manifest", read_then_rename)
    assert mai.apply_topic_title(folder, "тема из сводки") == ("Ручное имя", "manual")
    manifest = real_read(folder)
    assert manifest["title"] == "Ручное имя" and manifest["title_source"] == "manual"


def test_retitle_does_not_overwrite_fresh_transcript(tmp_path, monkeypatch):
    """meeting_retitled прочитал старый transcript.json, а повтор в этот момент пишет новый: новый остаётся."""
    import threading

    folder = write_meeting(tmp_path / "2026-12-22-130000", turns_of(2), title="Старое")
    mf.update_manifest(folder, {"title": "Ручное имя", "title_source": "manual"})
    fresh = {"title": "Ручное имя", "language": "ru", "marks": [], "duration_seconds": 50,
             "turns": turns_of(5)}
    real_read_json = mf.read_json
    writer: list[threading.Thread] = []

    def write_fresh() -> None:
        # Как финал run_meeting: запись нового документа под замком расшифровки этой встречи.
        with mf.transcript_lock(folder):
            (folder / "transcript.json").write_text(json.dumps(fresh, ensure_ascii=False), encoding="utf-8")

    def read_then_race(path):
        data = real_read_json(path)
        if path.name == "transcript.json" and not writer:
            writer.append(threading.Thread(target=write_fresh))
            writer[0].start()
            writer[0].join(timeout=0.5)  # без замка новый документ лёг бы здесь, до записи старого
        return data

    monkeypatch.setattr(mf, "read_json", read_then_race)
    mf.sync_title(folder)
    writer[0].join(timeout=10)
    assert not writer[0].is_alive()
    saved = json.loads((folder / "transcript.json").read_text(encoding="utf-8"))
    assert len(saved["turns"]) == 5, "новая расшифровка не затёрта старой"


def test_meeting_final_write_holds_transcript_lock(tmp_path, monkeypatch):
    import threading

    from mostik_engine import meeting as m

    out = tmp_path / "2026-12-22-140000"
    held: list[bool] = []

    def after_transcript(folder, payload, transcript):
        other: list[bool] = []
        probe = threading.Thread(target=lambda: other.append(mf.transcript_lock(folder).acquire(timeout=0.05)))
        probe.start()
        probe.join()
        held.append(other == [False])
        return {}

    monkeypatch.setattr(m.folder_contract, "after_transcript", after_transcript)
    monkeypatch.setattr(m, "track_usable", lambda path: (False, 0.0))
    m.run_meeting({"mic": str(tmp_path / "mic.wav"), "system": str(tmp_path / "system.wav"),
                   "out_dir": str(out), "language": "ru"}, lambda event: None)
    assert held == [True], "запись transcript.json и after_transcript — под замком расшифровки"
