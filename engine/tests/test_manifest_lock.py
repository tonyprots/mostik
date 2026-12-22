"""ARCH-2: межпроцессный замок манифеста встречи (`.manifest.lock`).

Синтетические папки в tmp_path. Несколько процессов пишут свои ключи в один манифест —
ни один патч не теряется; занятый замок не вешает запись навсегда.
"""
from __future__ import annotations

import fcntl
import json
import multiprocessing
import os
import threading
import time
from pathlib import Path

from mostik_engine import meeting_folder as mf

FOLDER_NAME = "2026-12-01-100000"


def _writer(folder: str, prefix: str, count: int) -> None:
    for index in range(count):
        mf.update_manifest(Path(folder), {"marks_test": {f"{prefix}{index}": index}})


def test_lock_file_name_matches_app():
    # Приложение (MeetingFolder.lockName) держит flock на том же файле.
    assert mf.MANIFEST_LOCK_FILE == ".manifest.lock"
    swift = (Path(__file__).resolve().parents[2] / "Sources" / "MostikCore" / "MeetingFolder.swift").read_text("utf-8")
    assert 'lockName = ".manifest.lock"' in swift


def test_concurrent_processes_do_not_lose_patches(tmp_path):
    folder = tmp_path / FOLDER_NAME
    folder.mkdir()
    ctx = multiprocessing.get_context("spawn")
    procs = [ctx.Process(target=_writer, args=(str(folder), f"p{n}-", 25)) for n in range(4)]
    for proc in procs:
        proc.start()
    for proc in procs:
        proc.join(60)
        assert proc.exitcode == 0
    data = json.loads((folder / mf.MANIFEST).read_text("utf-8"))
    assert len(data["marks_test"]) == 100, "каждый патч каждого процесса дошёл до манифеста"
    assert (folder / mf.MANIFEST_LOCK_FILE).is_file()


def test_concurrent_threads_do_not_lose_patches(tmp_path):
    folder = tmp_path / FOLDER_NAME
    folder.mkdir()
    threads = [threading.Thread(target=_writer, args=(str(folder), f"t{n}-", 20)) for n in range(4)]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    assert len(mf.read_manifest(folder)["marks_test"]) == 80


def test_update_waits_for_foreign_lock(tmp_path):
    """Пока чужой процесс (здесь — свой дескриптор) держит flock, запись ждёт, потом проходит."""
    folder = tmp_path / FOLDER_NAME
    folder.mkdir()
    fd = os.open(folder / mf.MANIFEST_LOCK_FILE, os.O_RDWR | os.O_CREAT)
    fcntl.flock(fd, fcntl.LOCK_EX)
    released = threading.Event()

    def release():
        time.sleep(0.3)
        fcntl.flock(fd, fcntl.LOCK_UN)
        released.set()

    threading.Thread(target=release).start()
    started = time.monotonic()
    mf.update_manifest(folder, {"title": "после замка"})
    assert released.is_set(), "запись дождалась снятия замка"
    assert time.monotonic() - started >= 0.25
    assert mf.read_manifest(folder)["title"] == "после замка"
    os.close(fd)


def test_busy_lock_falls_back_after_bounded_wait(tmp_path, monkeypatch, caplog):
    folder = tmp_path / FOLDER_NAME
    folder.mkdir()
    monkeypatch.setattr(mf, "MANIFEST_LOCK_WAIT", 0.1)
    fd = os.open(folder / mf.MANIFEST_LOCK_FILE, os.O_RDWR | os.O_CREAT)
    fcntl.flock(fd, fcntl.LOCK_EX)
    try:
        with caplog.at_level("WARNING"):
            started = time.monotonic()
            mf.update_manifest(folder, {"title": "без замка"})
            assert time.monotonic() - started < 2
        assert mf.read_manifest(folder)["title"] == "без замка", "зависший держатель не останавливает запись"
        assert any("manifest lock busy" in record.getMessage() for record in caplog.records)
    finally:
        fcntl.flock(fd, fcntl.LOCK_UN)
        os.close(fd)


def test_lock_file_is_not_a_listed_file(tmp_path):
    folder = tmp_path / FOLDER_NAME
    folder.mkdir()
    manifest = mf.update_manifest(folder, {"title": "x"})
    assert mf.MANIFEST_LOCK_FILE not in manifest["files"].values()
    assert mf.MANIFEST_LOCK_FILE not in manifest["audio"]["files"]
