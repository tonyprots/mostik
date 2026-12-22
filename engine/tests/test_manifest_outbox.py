"""ARCH-2 (решение 2026-12-21): движок — единственный писатель manifest.json; журнал патчей приложения.
Решение 6: статус расшифровки `cancelled` и возврат прежней расшифровки после отмены повтора.

Синтетические папки во временном каталоге; приложение изображают прямые записи в журнал.
"""
from __future__ import annotations

import json
import multiprocessing
import threading
import uuid
from pathlib import Path

import pytest

from mostik_engine import manifest_outbox as ob
from mostik_engine import meeting_folder as mf
from mostik_engine import meeting_store as store
from mostik_engine import meeting_cancel
from test_engine_arch import fake_meeting, make_engine
from test_meeting_folder import schema, validate
from test_protocol import send


def folder_in(tmp_path: Path, name: str = "2026-12-21-100000") -> Path:
    folder = tmp_path / name
    folder.mkdir(parents=True, exist_ok=True)
    return folder


def app_patch(folder: Path, patch: dict, *, replace=(), pid: str | None = None) -> str:
    """Как `MeetingFolder.update` в приложении: строка в журнал под замком манифеста."""
    pid = pid or uuid.uuid4().hex
    with mf.manifest_file_lock(folder):
        ob.append(folder, {"id": pid, "patch": patch, "replace": list(replace), "at": mf.now_iso()})
    return pid


def schema_errors(manifest: dict) -> list:
    """Проверка по схеме; учебный валидатор `test_meeting_folder` не умеет null с minimum — подставляем 0."""
    manifest = {**manifest, "duration_seconds": manifest.get("duration_seconds") or 0}
    return validate(manifest, schema("meeting-manifest.schema.json"))


def on_disk(folder: Path) -> dict:
    return json.loads((folder / mf.MANIFEST).read_text(encoding="utf-8"))


# --- порядок и чтение -------------------------------------------------------------------

def test_patches_apply_in_order_and_outbox_is_emptied(tmp_path):
    folder = folder_in(tmp_path)
    app_patch(folder, {"title": "Первое", "recording": {"status": "recording"}})
    app_patch(folder, {"title": "Второе", "recording": {"restarts": 1}})
    app_patch(folder, {"recording": {"status": "complete"}})
    assert not (folder / mf.MANIFEST).exists(), "приложение само манифест не пишет"
    manifest = mf.flush_outbox(folder)
    assert manifest["title"] == "Второе"
    assert manifest["recording"]["status"] == "complete" and manifest["recording"]["restarts"] == 1
    assert manifest["schema"] == mf.SCHEMA and manifest["id"] == folder.name, "базовые поля ставит движок"
    assert not ob.outbox_path(folder).exists(), "применённые строки вычеркнуты"
    assert len(manifest[ob.APPLIED_KEY]) == 3
    assert schema_errors(on_disk(folder)) == []


def test_read_overlays_pending_patches_without_writing(tmp_path):
    folder = folder_in(tmp_path)
    mf.update_manifest(folder, {"title": "Из движка"})
    app_patch(folder, {"title": "Из приложения", "sensitive": True})
    before = (folder / mf.MANIFEST).read_bytes()
    view = mf.read_manifest(folder)
    assert view["title"] == "Из приложения" and view["sensitive"] is True
    assert mf.is_sensitive(folder), "пометка «Только на этом Mac» действует, пока патч ждёт"
    assert (folder / mf.MANIFEST).read_bytes() == before, "чтение не пишет"
    # Встреча, записанная, пока движок не работал: манифеста нет совсем, а MCP её уже видит.
    fresh = folder_in(tmp_path, "2026-12-21-110000")
    app_patch(fresh, {"title": "Новая", "recording": {"status": "recording"}})
    assert mf.read_manifest(fresh)["title"] == "Новая"
    assert mf.read_manifest(fresh)["transcript"]["status"] == "pending"
    assert store.load(fresh).title == "Новая"


def test_engine_patch_goes_after_pending_app_patches(tmp_path):
    folder = folder_in(tmp_path)
    app_patch(folder, {"summary": {"status": "none"}, "title": "Приложение"})
    mf.update_manifest(folder, {"summary": {"status": "done"}})
    manifest = on_disk(folder)
    assert manifest["summary"]["status"] == "done", "свой патч движка — последним"
    assert manifest["title"] == "Приложение"


def test_replace_keys_are_replaced_not_merged(tmp_path):
    folder = folder_in(tmp_path)
    mf.update_manifest(folder, {"call_canary": {"clients": {"meet": {"bundle_id": "old"}}}})
    app_patch(folder, {"call_canary": {"clients": {"zoom": {"bundle_id": "us.zoom.xos"}}}}, replace=["call_canary"])
    app_patch(folder, {"recording": {"restarts": 1}}, replace=["call_canary"])  # ключа нет в патче — не трогаем
    manifest = mf.flush_outbox(folder)
    assert manifest["call_canary"] == {"clients": {"zoom": {"bundle_id": "us.zoom.xos"}}}


# --- сбои и перезапуск ------------------------------------------------------------------

def test_crash_between_outbox_write_and_flush_is_picked_up_on_engine_start(tmp_path):
    """Приложение записало строки и упало, движок не работал: их разбирает `meetings_migrate` при старте."""
    root = tmp_path / "meetings"
    folder = folder_in(root)
    (folder / "mic.wav").write_bytes(b"RIFF" + bytes(100))
    mf.update_manifest(folder, {"title": "Встреча"})
    app_patch(folder, {"recording": {"status": "incomplete"}})
    # Оборванная строка: приложение упало посреди записи в журнал.
    with open(ob.outbox_path(folder), "ab") as handle:
        handle.write('{"id": "torn", "patch": {"title": "Обры'.encode("utf-8"))
    app_patch(folder, {"title": "После обрыва"})
    stats = mf.migrate_all(root)
    assert stats["errors"] == 0
    manifest = on_disk(folder)
    assert manifest["recording"]["status"] == "incomplete" and manifest["title"] == "После обрыва"
    assert not ob.outbox_path(folder).exists()


def test_crash_between_manifest_write_and_outbox_cleanup_never_applies_twice(tmp_path, monkeypatch):
    folder = folder_in(tmp_path)
    app_patch(folder, {"title": "A"})
    app_patch(folder, {"title": "B"})
    monkeypatch.setattr(ob, "drop_applied", lambda folder, ids: None)  # «упали» до вычёркивания
    assert mf.flush_outbox(folder)["title"] == "B"
    monkeypatch.undo()
    assert len(ob.read_entries(folder)) == 2, "строки остались в журнале"
    mf.update_manifest(folder, {"title": "C"})  # движок пишет своё после сбоя
    assert on_disk(folder)["title"] == "C", "старые A и B не наложены второй раз поверх C"
    assert mf.read_manifest(folder)["title"] == "C", "и при чтении тоже"
    mf.flush_outbox(folder)
    assert not ob.outbox_path(folder).exists(), "уже применённые строки просто убраны"


def test_patch_id_is_applied_once_even_if_sent_again(tmp_path):
    folder = folder_in(tmp_path)
    pid = app_patch(folder, {"title": "A"})
    mf.update_manifest(folder, {"title": "A"}, patch_id=pid)  # команда с тем же патчем
    mf.update_manifest(folder, {"title": "B"})
    mf.update_manifest(folder, {"title": "A"}, patch_id=pid)  # повтор команды после перезапуска
    assert on_disk(folder)["title"] == "B"
    # Журнал не записался (диск), патч пришёл только командой — применяется один раз.
    mf.update_manifest(folder, {"title": "inline"}, patch_id="no-outbox")
    mf.update_manifest(folder, {"title": "later"})
    mf.update_manifest(folder, {"title": "inline"}, patch_id="no-outbox")
    assert on_disk(folder)["title"] == "later"


def test_unreadable_manifest_keeps_outbox(tmp_path):
    folder = folder_in(tmp_path)
    (folder / mf.MANIFEST).write_text("{ обрезан", encoding="utf-8")
    app_patch(folder, {"title": "Ждёт"})
    assert mf.flush_outbox(folder) is None
    assert mf.read_manifest(folder) is None
    assert len(ob.read_entries(folder)) == 1, "патч не потерян: ждёт, пока манифест починят"


def test_applied_ids_are_bounded(tmp_path):
    folder = folder_in(tmp_path)
    for index in range(ob.APPLIED_KEEP + 20):
        mf.update_manifest(folder, {"n": index}, patch_id=f"p{index}")
    ids = on_disk(folder)[ob.APPLIED_KEY]
    assert len(ids) == ob.APPLIED_KEEP and ids[-1] == f"p{ob.APPLIED_KEEP + 19}"


# --- одновременные патчи ----------------------------------------------------------------

def _app_process(folder: str, start: int, count: int) -> None:
    for index in range(start, start + count):
        app_patch(Path(folder), {"keys": {f"k{index}": index}})


def test_concurrent_app_patches_and_engine_flushes_lose_nothing(tmp_path):
    folder = folder_in(tmp_path)
    stop = threading.Event()

    def engine_loop() -> None:
        index = 0
        while not stop.is_set():
            mf.flush_outbox(folder)
            mf.update_manifest(folder, {"engine": {f"e{index}": index}})
            index += 1

    flusher = threading.Thread(target=engine_loop)
    flusher.start()
    ctx = multiprocessing.get_context("spawn")
    processes = [ctx.Process(target=_app_process, args=(str(folder), n * 25, 25)) for n in range(3)]
    for process in processes:
        process.start()
    threads = [threading.Thread(target=_app_process, args=(str(folder), 100 + n * 25, 25)) for n in range(2)]
    for thread in threads:
        thread.start()
    for worker in [*processes, *threads]:
        worker.join(60)
    stop.set()
    flusher.join(30)
    manifest = mf.flush_outbox(folder) or on_disk(folder)
    assert len(manifest["keys"]) == 125, "ни один патч приложения не потерян"
    assert len(manifest["engine"]) >= 1


# --- команда manifest_patch ---------------------------------------------------------------

def test_manifest_patch_command(tmp_path):
    eng, sink = make_engine(tmp_path)
    folder = folder_in(tmp_path)
    pid = app_patch(folder, {"title": "Из журнала"})
    send(eng, cmd="manifest_patch", id=5, out_dir=str(folder), patch={"title": "Из журнала"}, patch_id=pid)
    reply = sink.wait(lambda e: e.get("id") == 5)
    assert reply["ok"] and reply["manifest"]["title"] == "Из журнала"
    send(eng, cmd="manifest_patch", id=6, out_dir=str(folder), patch={"audio": {"kept": False}},
         patch_id="inline-1")
    assert sink.wait(lambda e: e.get("id") == 6)["manifest"]["audio"]["kept"] is False
    send(eng, cmd="manifest_patch", id=7, out_dir=str(tmp_path / "нет"), patch={})
    assert sink.wait(lambda e: e.get("id") == 7)["code"] == "bad_request"
    send(eng, cmd="manifest_patch", id=8, out_dir=str(folder), patch=[1])
    assert sink.wait(lambda e: e.get("id") == 8)["code"] == "bad_request"
    send(eng, cmd="manifest_patch", id=9, out_dir=str(folder), patch={}, replace="title")
    assert sink.wait(lambda e: e.get("id") == 9)["code"] == "bad_request"


# --- решение 6: статус cancelled ------------------------------------------------------------

def test_old_failed_cancelled_manifest_migrates_on_read(tmp_path):
    folder = folder_in(tmp_path)
    raw = {**mf.base_manifest(folder), "version": 1,
           "transcript": {"status": "failed", "code": "cancelled", "error": "cancelled", "attempts": 1}}
    (folder / mf.MANIFEST).write_text(json.dumps(raw), encoding="utf-8")
    assert mf.read_manifest(folder)["transcript"]["status"] == "cancelled"
    assert store.load(folder).status == "cancelled", "агенты видят cancelled"
    mf.update_manifest(folder, {})
    assert on_disk(folder)["version"] == mf.VERSION and on_disk(folder)["transcript"]["status"] == "cancelled"
    # Другие сбои миграция не трогает.
    other = folder_in(tmp_path, "2026-12-21-120000")
    (other / mf.MANIFEST).write_text(json.dumps({**raw, "transcript": {"status": "failed", "code": "diarization_memory"}}),
                                     encoding="utf-8")
    assert mf.read_manifest(other)["transcript"]["status"] == "failed"


def test_cancelled_rerun_keeps_previous_transcript(tmp_path, monkeypatch):
    """Отмена повтора: звук и прежняя расшифровка целы, снимок прежнего блока — для «Вернуть»."""
    from mostik_engine import meeting as m

    out = folder_in(tmp_path)
    (out / "transcript.json").write_text('{"turns": [{"speaker": "Я", "text": "старое"}]}', encoding="utf-8")
    (out / "transcript.md").write_text("старое", encoding="utf-8")
    mf.update_manifest(out, {"transcript": {"status": "done", "attempts": 1, "speaker_count": 2, "code": None}})
    token = meeting_cancel.CancelToken()

    def track(command, **kwargs):
        token.cancel()

    monkeypatch.setattr(m, "track_usable", lambda path: (bool(path), 10.0))
    monkeypatch.setattr(m, "run_track", track)
    monkeypatch.setattr(m, "load_segments", lambda output: [])
    meeting_cancel.bind(token)
    try:
        with pytest.raises(meeting_cancel.MeetingCancelled):
            m.run_meeting({"mic": "/m.wav", "system": None, "out_dir": str(out), "language": "ru"}, lambda e: None)
    finally:
        meeting_cancel.bind(None)
    assert (out / "transcript.md").read_text(encoding="utf-8") == "старое", "прежняя расшифровка не тронута"
    transcript = mf.read_manifest(out)["transcript"]
    assert transcript["status"] == "cancelled" and transcript["attempts"] == 2
    assert transcript["previous"]["status"] == "done" and transcript["previous"]["speaker_count"] == 2
    assert mf.has_previous_transcript(out)
    # Повтор после отмены не затирает снимок прежней расшифровки.
    mf.transcript_started(out)
    assert mf.read_manifest(out)["transcript"]["previous"]["speaker_count"] == 2
    # Возврат — патч приложения: блок `transcript` заменяется снимком целиком.
    previous = mf.read_manifest(out)["transcript"]["previous"]
    app_patch(out, {"transcript": {**previous, "restored_at": mf.now_iso()}}, replace=["transcript"])
    restored = mf.flush_outbox(out)["transcript"]
    assert restored["status"] == "done" and "previous" not in restored and restored["speaker_count"] == 2
    assert schema_errors(on_disk(out)) == []


def test_first_run_cancel_has_no_previous(tmp_path):
    out = folder_in(tmp_path)
    mf.update_manifest(out, {"transcript": {"status": "pending"}})
    mf.transcript_started(out)
    mf.transcript_cancelled(out)
    assert mf.read_manifest(out)["transcript"]["status"] == "cancelled"
    assert not mf.has_previous_transcript(out)
    assert schema_errors(on_disk(out)) == []


def test_finished_rerun_drops_previous_snapshot(tmp_path):
    out = folder_in(tmp_path)
    (out / "transcript.json").write_text('{"turns": []}', encoding="utf-8")
    mf.update_manifest(out, {"transcript": {"status": "done", "attempts": 1}})
    mf.transcript_started(out)
    assert mf.read_manifest(out)["transcript"]["previous"]["status"] == "done"
    mf.after_transcript(out, {}, {"turns": [], "language": "ru"})
    assert mf.read_manifest(out)["transcript"]["previous"] is None


def test_cancelled_meeting_in_queue_writes_through_outbox_folder(tmp_path, monkeypatch):
    """Ждущую встречу без манифеста (только журнал приложения) отмена тоже помечает."""
    eng, sink = make_engine(tmp_path)
    release = threading.Event()
    fake_meeting(monkeypatch, lambda payload, emit: (release.wait(5), {"transcript_md": "", "transcript_json": "",
                                                                        "speakers": 0, "seconds": 0})[1])
    first = folder_in(tmp_path, "first")
    second = folder_in(tmp_path, "second")
    app_patch(second, {"title": "Ждёт"})
    send(eng, cmd="meeting", id=10, mic="/m.wav", system="/s.wav", out_dir=str(first), language="ru")
    send(eng, cmd="meeting", id=11, mic="/m.wav", system="/s.wav", out_dir=str(second), language="ru")
    send(eng, cmd="meeting_cancel", id=12, out_dir=str(second))
    assert sink.wait(lambda e: e.get("id") == 12)["cancelled"] == "queued"
    release.set()
    manifest = on_disk(second)
    assert manifest["transcript"]["status"] == "cancelled" and manifest["title"] == "Ждёт"


# --- правки по ревью ---------------------------------------------------------------------

def done_meeting(tmp_path: Path, name: str = "2026-12-21-160000") -> Path:
    out = folder_in(tmp_path, name)
    (out / "transcript.json").write_text(
        '{"turns": [{"speaker": "Анна", "text": "а"}, {"speaker": "Борис", "text": "б"}]}', encoding="utf-8")
    (out / "transcript.md").write_text("готово", encoding="utf-8")
    mf.update_manifest(out, {"transcript": {"status": "done", "attempts": 1, "speaker_count": 2, "code": None}})
    return out


def test_cancel_of_queued_rerun_keeps_previous(tmp_path, monkeypatch):
    """Повтор готовой встречи отменили, пока он ждал в очереди: прогон не начинался, снимок делает сама отмена."""
    eng, sink = make_engine(tmp_path)
    release = threading.Event()
    fake_meeting(monkeypatch, lambda payload, emit: (release.wait(5), {"transcript_md": "", "transcript_json": "",
                                                                        "speakers": 0, "seconds": 0})[1])
    busy = folder_in(tmp_path, "busy")
    out = done_meeting(tmp_path)
    send(eng, cmd="meeting", id=20, mic="/m.wav", system="/s.wav", out_dir=str(busy), language="ru")
    send(eng, cmd="meeting", id=21, mic="/m.wav", system="/s.wav", out_dir=str(out), language="ru")
    send(eng, cmd="meeting_cancel", id=22, out_dir=str(out))
    assert sink.wait(lambda e: e.get("id") == 22)["cancelled"] == "queued"
    release.set()
    transcript = mf.read_manifest(out)["transcript"]
    assert transcript["status"] == "cancelled"
    assert transcript["previous"]["status"] == "done" and transcript["previous"]["speaker_count"] == 2
    assert mf.has_previous_transcript(out), "«Вернуть прежнюю расшифровку» доступна"
    assert schema_errors(on_disk(out)) == []


def test_app_cancel_patch_over_done_keeps_previous(tmp_path):
    """Патч отмены от приложения (`MeetingCancel.manifestPatch`, движок о встрече не знал) тоже не теряет прежнюю."""
    out = done_meeting(tmp_path)
    app_patch(out, {"transcript": {"status": "cancelled", "error": None, "code": None, "cancelled_at": mf.now_iso()}})
    transcript = mf.flush_outbox(out)["transcript"]
    assert transcript["status"] == "cancelled" and transcript["previous"]["status"] == "done"
    assert transcript["previous"]["speaker_count"] == 2


def test_resume_then_cancel_keeps_previous(tmp_path):
    """«Продолжить запись» готовой встречи ставит `pending`; повтор и отмена всё равно оставляют прежнюю."""
    out = done_meeting(tmp_path)
    app_patch(out, {"recording": {"status": "complete"}, "transcript": {"status": "pending", "error": None}})
    mf.flush_outbox(out)
    started = mf.transcript_started(out)["transcript"]
    assert started["previous"]["status"] == "done", "снимок по transcript.json, а не по статусу"
    assert started["previous"]["speaker_count"] == 2
    mf.transcript_cancelled(out)
    assert mf.has_previous_transcript(out)


def test_cancelled_without_snapshot_is_still_restorable(tmp_path):
    """Отменённая встреча без снимка (старая сборка), но с transcript.json: вернуть можно, блок — по файлу."""
    out = done_meeting(tmp_path)
    raw = on_disk(out)
    raw["transcript"] = {"status": "cancelled", "attempts": 2}
    (out / mf.MANIFEST).write_text(json.dumps(raw), encoding="utf-8")
    assert mf.has_previous_transcript(out)
    snap = mf.previous_snapshot(out, mf.read_manifest(out)["transcript"])
    assert snap["status"] == "done" and snap["speaker_count"] == 2 and snap["error"] is None


def test_old_cancelled_rerun_with_transcript_stays_done(tmp_path):
    """Версия 1: отменённый повтор оставлял расшифровку, и список показывал её готовой — обновление её не прячет."""
    out = done_meeting(tmp_path)
    raw = {**on_disk(out), "version": 1,
           "transcript": {"status": "failed", "code": "cancelled", "error": "cancelled", "attempts": 2, "speaker_count": 2}}
    (out / mf.MANIFEST).write_text(json.dumps(raw), encoding="utf-8")
    transcript = mf.read_manifest(out)["transcript"]
    assert transcript["status"] == "done" and transcript["code"] is None and transcript["error"] is None
    assert store.load(out).status == "transcribed", "агенты видят готовую встречу"


def test_read_sees_patch_flushed_between_journal_and_file_reads(tmp_path, monkeypatch):
    """Разбор журнала другим потоком посреди чтения без замка не прячет свежий патч («Только на этом Mac»)."""
    out = folder_in(tmp_path)
    mf.update_manifest(out, {"title": "x"})
    app_patch(out, {"sensitive": True})
    real_entries, real_file = ob.read_entries, mf._read_manifest_file

    # Разбор сразу после чтения журнала (один раз: сам разбор тоже читает журнал).
    flushed = []

    def entries_then_flush(folder):
        result = real_entries(folder)
        if not flushed:
            flushed.append(1)
            monkeypatch.setattr(ob, "read_entries", real_entries)
            mf.flush_outbox(folder)
        return result

    monkeypatch.setattr(ob, "read_entries", entries_then_flush)
    assert mf.is_sensitive(out)
    assert flushed and not ob.has_outbox(out), "разбор действительно вклинился"

    # Разбор сразу после чтения файла (так ломался прежний порядок «файл, потом журнал»).
    out = folder_in(tmp_path, "2026-12-21-170000")
    mf.update_manifest(out, {"sensitive": False})
    app_patch(out, {"sensitive": True})
    calls = []

    def file_then_flush(folder):
        result = real_file(folder)
        if not calls:
            calls.append(1)
            mf.flush_outbox(folder)
        return result

    monkeypatch.setattr(mf, "_read_manifest_file", file_then_flush)
    assert mf.is_sensitive(out)
    assert calls and not ob.has_outbox(out), "разбор вклинился после чтения файла"
    assert mf.read_manifest(out)["sensitive"] is True


# --- слияние с REC-8: сжатый звук и журнал патчей -----------------------------------------

def test_audio_storage_patch_through_outbox_lists_compressed_tracks(tmp_path):
    """Приложение после сжатия шлёт патч `audio.storage` журналом; список дорожек считает движок по папке."""
    folder = folder_in(tmp_path)
    (folder / "mic.flac").write_bytes(b"fLaC")
    (folder / "system.flac").write_bytes(b"fLaC")
    (folder / "mic.2.wav").write_bytes(b"RIFF")
    app_patch(folder, {"audio": {"storage": "flac", "compressed_at": "2026-12-21T10:30:00+03:00",
                                 "original_bytes": 1000, "stored_bytes": 600}})
    manifest = mf.flush_outbox(folder)
    assert manifest["audio"]["storage"] == "flac" and manifest["audio"]["kept"] is True
    assert manifest["audio"]["files"] == ["mic.2.wav", "mic.flac", "system.flac"]
    assert schema_errors(on_disk(folder)) == []
