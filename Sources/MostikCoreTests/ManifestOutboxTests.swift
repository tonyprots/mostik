import Foundation
@_spi(Testing) import MostikCore

/// ARCH-2 (решение 2026-12-21): приложение не пишет `manifest.json`, только журнал `.manifest-outbox.jsonl`;
/// пишет движок. Решение 6: статус `cancelled`, «Вернуть прежнюю расшифровку». Синтетические папки во
/// временном каталоге; движок — настоящий `meeting_folder.py`, запускаемый отдельным процессом Python.
func runManifestOutboxTests() {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("mostik-outbox-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    func folder(_ name: String) -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: приложение пишет только журнал
    do {
        let f = folder("2026-12-21-100000")
        var sent: [String] = []
        let lock = NSLock()
        ManifestOutbox.sender = { _, entry in lock.lock(); sent.append(entry.id); lock.unlock() }
        MeetingFolder.update(f, ["title": "Первое", "recording": ["status": "recording"]])
        MeetingFolder.update(f, ["title": "Второе", "recording": ["restarts": 1]])
        ManifestOutbox.sender = nil
        check(!fm.fileExists(atPath: MeetingFolder.manifestURL(f).path), "manifest.json приложение не пишет")
        let entries = ManifestOutbox.entries(f)
        equal(entries.map(\.id), sent, "каждая строка журнала ушла движку, по порядку")
        equal(entries.count, 2, "две строки")
        let view = MeetingFolder.readManifest(f) ?? [:]
        equal(view["title"] as? String, "Второе", "чтение видит ждущие патчи по порядку")
        equal((view["recording"] as? [String: Any])?["status"] as? String, "recording", "слияние по ключам")
        equal(MeetingFolder.summary(f)?.transcript, "pending", "манифеста нет — расшифровка ждёт")
        check(EngineManifest.flush(f), "движок разобрал журнал")
        let disk = MeetingFolder.readManifestFile(f) ?? [:]
        equal(disk["title"] as? String, "Второе", "движок применил по порядку")
        equal(disk["schema"] as? String, "mostik.meeting", "базовые поля ставит движок")
        check(!fm.fileExists(atPath: ManifestOutbox.url(f).path), "журнал вычеркнут")
        equal((disk[ManifestOutbox.appliedKey] as? [String])?.suffix(2).map { $0 }, sent, "id применённых — в манифесте")
    }

    // MARK: оборванная строка, повтор id, replace
    do {
        let f = folder("2026-12-21-110000")
        MeetingFolder.update(f, ["call_canary": ["clients": ["meet": ["bundle_id": "old"]]]])
        // Приложение упало посреди дописывания строки.
        if let handle = try? FileHandle(forWritingTo: ManifestOutbox.url(f)) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(#"{"id":"torn","patch":{"title":"Обры"#.utf8))
            try? handle.close()
        }
        MeetingFolder.update(f, ["call_canary": ["clients": ["zoom": ["bundle_id": "us.zoom.xos"]]]], replacing: ["call_canary"])
        equal(ManifestOutbox.entries(f).count, 2, "обрывок пропущен, новая строка не склеилась с ним")
        let canary = MeetingFolder.readManifest(f)?["call_canary"] as? [String: Any]
        equal((canary?["clients"] as? [String: Any]).map { Array($0.keys) }, ["zoom"], "replace заменяет ключ целиком и в виде")
        check(EngineManifest.flush(f), "движок разобрал")
        let disk = MeetingFolder.readManifestFile(f)?["call_canary"] as? [String: Any]
        equal((disk?["clients"] as? [String: Any]).map { Array($0.keys) }, ["zoom"], "и на диске")
        // Падение движка между записью манифеста и вычёркиванием: строка с применённым id в журнале.
        let applied = (MeetingFolder.readManifestFile(f)?[ManifestOutbox.appliedKey] as? [String])?.last ?? ""
        let stale = try? JSONSerialization.data(withJSONObject: ["id": applied, "patch": ["call_canary": ["x": 1]], "replace": [String]()])
        try? ((stale ?? Data()) + Data("\n".utf8)).write(to: ManifestOutbox.url(f))
        check((MeetingFolder.readManifest(f)?["call_canary"] as? [String: Any])?["x"] == nil, "применённый id второй раз не накладывается")
    }

    // MARK: одновременные патчи из потоков
    do {
        let f = folder("2026-12-21-120000")
        DispatchQueue.concurrentPerform(iterations: 40) { index in
            MeetingFolder.update(f, ["lock_test": ["k\(index)": index]])
        }
        equal(ManifestOutbox.entries(f).count, 40, "40 строк, ни одна не склеилась")
        equal((MeetingFolder.readManifest(f)?["lock_test"] as? [String: Any])?.count, 40, "все 40 видны до движка")
        check(EngineManifest.flush(f), "движок разобрал")
        equal((MeetingFolder.readManifestFile(f)?["lock_test"] as? [String: Any])?.count, 40, "все 40 на диске")
    }

    // MARK: движок не работал: строки разбирает meetings_migrate при старте
    do {
        let meetings = root.appendingPathComponent("meetings")
        let f = meetings.appendingPathComponent("2026-12-21-130000")
        try? fm.createDirectory(at: f, withIntermediateDirectories: true)
        try? Data(count: 100).write(to: f.appendingPathComponent("mic.wav"))
        MeetingFolder.update(f, ["title": "Записана без движка", "recording": ["status": "complete"]])
        check(EngineManifest.migrate(meetings), "старт движка")
        equal(MeetingFolder.readManifestFile(f)?["title"] as? String, "Записана без движка", "патч дошёл")
        check(!fm.fileExists(atPath: ManifestOutbox.url(f).path), "журнал пуст")
        // Нет папки — журнал не пишется, вызов не падает.
        check(MeetingFolder.update(root.appendingPathComponent("нет-такой"), ["title": "x"]).isEmpty, "без папки — пусто")
    }

    // MARK: решение 6 — статус cancelled
    do {
        // Старый манифест: failed + code cancelled читается как cancelled.
        let old = MeetingFolder.Summary(manifest: ["transcript": ["status": "failed", "code": "cancelled"]])
        equal(old.transcript, "cancelled", "миграция при чтении")
        check(old.cancelled && old.transcriptCode == nil, "код снят")
        equal(MeetingRecovery.decide(summary: old, hasAudio: true, hasTranscript: false, isRecordingNow: false), .none,
              "отменённую сами не повторяем")
        var crashed = old
        crashed.recording = "recording"
        equal(MeetingRecovery.decide(summary: crashed, hasAudio: true, hasTranscript: false, isRecordingNow: false),
              .transcribe(markIncomplete: true), "но запись, упавшая посреди, — как раньше")

        // Отмена повтора: прежняя расшифровка и снимок на месте — её можно вернуть.
        let f = folder("2026-12-21-140000")
        try? Data(#"{"turns": []}"#.utf8).write(to: f.appendingPathComponent("transcript.json"))
        try? Data("старое".utf8).write(to: f.appendingPathComponent("transcript.md"))
        MeetingFolder.update(f, ["transcript": ["status": "cancelled", "attempts": 2,
                                                "previous": ["status": "done", "attempts": 1, "speaker_count": 3]]])
        let summary = MeetingFolder.summary(f)
        check(summary?.cancelled == true && summary?.hasPreviousTranscript == true, "отменена, прежняя есть")
        let scanned = MeetingLibraryScan.scan(root: root, wavDuration: { _ in nil }).first { $0.id == f.lastPathComponent }
        check(scanned?.done == false, "отменённый повтор — не «готово», хотя transcript.md лежит")
        check(scanned?.cancelled == true && scanned?.hasPreviousTranscript == true, "в списке — отменена, можно вернуть")
        check(MeetingLibraryScan.previousTranscriptAvailable(f), "то же для строки в сессии")
        check(MeetingCancel.restorePrevious(f, now: Date()), "вернули")
        let back = MeetingFolder.summary(f)
        equal(back?.transcript, "done", "статус done")
        equal(back?.speakerCount, 3, "поля прежней расшифровки")
        check(back?.hasPreviousTranscript == false, "снимок ушёл вместе с заменой блока")
        check(!MeetingCancel.restorePrevious(f, now: Date()), "второй раз нечего возвращать")
        check(EngineManifest.flush(f), "движок применил возврат")
        let disk = MeetingFolder.readManifestFile(f)?["transcript"] as? [String: Any]
        equal(disk?["status"] as? String, "done", "и на диске")
        check(disk?["previous"] == nil && disk?["code"] == nil, "блок заменён целиком, а не слит")

        // Первая расшифровка отменена — вернуть нечего, только «Расшифровать снова».
        let first = folder("2026-12-21-150000")
        MeetingFolder.update(first, MeetingCancel.manifestPatch(now: Date()))
        check(MeetingFolder.summary(first)?.cancelled == true, "статус cancelled патчем приложения")
        check(!MeetingLibraryScan.previousTranscriptAvailable(first), "прежней нет")
        check(MeetingCancel.restorePatch(manifest: MeetingFolder.readManifest(first), transcriptExists: false, now: Date()) == nil,
              "без transcript.json возврата нет")
        // Снимок есть, а transcript.json удалили — возврата нет.
        check(MeetingCancel.restorePatch(manifest: ["transcript": ["status": "cancelled", "previous": ["status": "done"]]],
                                         transcriptExists: false, now: Date()) == nil, "без файла — нет")
    }
}

/// Правки по ревью волны 5: отмена из очереди и после «Продолжить запись» не теряет прежнюю расшифровку,
/// миграция не прячет видимую расшифровку, чтение без замка не пропускает разобранный патч, старый движок.
func runManifestOutboxReviewTests() {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("mostik-outbox-review-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    func doneMeeting(_ name: String) -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        try? Data(#"{"turns": [{"speaker": "Анна", "text": "а"}, {"speaker": "Борис", "text": "б"}]}"#.utf8)
            .write(to: url.appendingPathComponent("transcript.json"))
        try? Data("готово".utf8).write(to: url.appendingPathComponent("transcript.md"))
        MeetingFolder.update(url, ["transcript": ["status": "done", "attempts": 1, "speaker_count": 2]])
        _ = EngineManifest.flush(url)
        return url
    }

    // Повтор готовой встречи сняли из очереди, движок о нём не знал: патч отмены приложения поверх done.
    do {
        let f = doneMeeting("2026-12-21-160000")
        MeetingFolder.update(f, MeetingCancel.manifestPatch(now: Date()))
        check(MeetingLibraryScan.previousTranscriptAvailable(f), "до разбора движком — «Вернуть» уже есть")
        let row = MeetingLibraryScan.scan(root: root, wavDuration: { _ in nil }).first { $0.id == f.lastPathComponent }
        check(row?.cancelled == true && row?.hasPreviousTranscript == true, "в списке — отменена, можно вернуть")
        check(EngineManifest.flush(f), "движок разобрал")
        let previous = (MeetingFolder.readManifestFile(f)?["transcript"] as? [String: Any])?["previous"] as? [String: Any]
        equal(previous?["status"] as? String, "done", "движок сделал снимок при отмене")
        check(MeetingCancel.restorePrevious(f, now: Date()), "вернули")
        equal(MeetingFolder.summary(f)?.transcript, "done", "встреча снова готова")
    }

    // «Продолжить запись» (pending) → отмена без снимка: блок собирается из transcript.json.
    do {
        let f = doneMeeting("2026-12-21-161000")
        MeetingFolder.update(f, ["transcript": ["status": "pending", "speaker_count": NSNull()]])
        let view = MeetingFolder.readManifest(f)
        var cancelled = view ?? [:]
        cancelled["transcript"] = ["status": "cancelled", "attempts": 2]
        let patch = MeetingCancel.restorePatch(manifest: cancelled, transcriptExists: true, speakers: 2, now: Date())
        let block = patch?["transcript"] as? [String: Any]
        equal(block?["status"] as? String, "done", "собрано без снимка")
        equal(block?["speaker_count"] as? Int, 2, "голоса — из transcript.json")
        check(block?["error"] is NSNull && block?["code"] is NSNull, "без ошибки и кода")
    }

    // Миграция версии 1: отменённый повтор с лежащей расшифровкой остаётся готовым.
    do {
        let kept = MeetingFolder.Summary(manifest: ["transcript": ["status": "failed", "code": "cancelled"],
                                                     "files": ["transcript_json": "transcript.json"]])
        equal(kept.transcript, "done", "расшифровка была видна — видна и после обновления")
        check(!kept.cancelled && kept.transcriptCode == nil, "не отменена, код снят")
        let none = MeetingFolder.Summary(manifest: ["transcript": ["status": "failed", "code": "cancelled"]])
        check(none.cancelled, "без расшифровки — отменена")
    }

    // Чтение без замка: движок разобрал журнал между чтением журнала и файла — патч всё равно виден.
    do {
        let f = root.appendingPathComponent("2026-12-21-162000", isDirectory: true)
        try? fm.createDirectory(at: f, withIntermediateDirectories: true)
        MeetingFolder.update(f, ["sensitive": false])
        _ = EngineManifest.flush(f)
        MeetingFolder.update(f, ["sensitive": true])
        var flushed = false
        MeetingFolder.readHookAfterJournal = { folder in
            guard !flushed else { return }
            flushed = true
            _ = EngineManifest.flush(folder)
        }
        check(MeetingFolder.isSensitive(f), "«Только на этом Mac» не пропала посреди разбора")
        MeetingFolder.readHookAfterJournal = nil
        check(flushed && !fm.fileExists(atPath: ManifestOutbox.url(f).path), "разбор действительно вклинился")
    }

    // Старый движок (протокол 1): `manifest_patch` неизвестна — приложение переносит строки само.
    do {
        check(ManifestOutbox.isUnknownCommand(code: "internal", message: "неизвестная команда 'manifest_patch'"), "узнаём отказ")
        check(!ManifestOutbox.isUnknownCommand(code: "bad_request", message: "папки встречи нет"), "другие ошибки — нет")
        let f = root.appendingPathComponent("2026-12-21-163000", isDirectory: true)
        try? fm.createDirectory(at: f, withIntermediateDirectories: true)
        check(!ManifestOutbox.legacyFlush(f), "манифеста нет — строки ждут нового движка")
        try? Data(#"{"schema": "mostik.meeting", "version": 1, "title": "Старый", "sensitive": false}"#.utf8)
            .write(to: MeetingFolder.manifestURL(f))
        MeetingFolder.update(f, ["sensitive": true])
        MeetingFolder.update(f, ["title": "Новое"])
        check(ManifestOutbox.legacyFlush(f), "перенесли")
        let disk = MeetingFolder.readManifestFile(f)
        check(disk?["sensitive"] as? Bool == true, "пометка в самом manifest.json — старый движок её видит")
        equal(disk?["title"] as? String, "Новое", "по порядку")
        check(!fm.fileExists(atPath: ManifestOutbox.url(f).path), "журнал вычеркнут")
        equal((disk?[ManifestOutbox.appliedKey] as? [String])?.count, 2, "id применённых записаны")
        check(EngineManifest.flush(f), "новый движок потом ничего не применяет второй раз")
        equal(MeetingFolder.readManifestFile(f)?["title"] as? String, "Новое")
    }
}

/// Настоящий движок в тестах: `meeting_folder.py` отдельным процессом, как в приложении.
enum EngineManifest {
    static let engineDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("engine")

    static var python: String? {
        let venv = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".venvs/transcriber-v4/bin/python").path
        for path in [venv, "/usr/bin/python3"] where FileManager.default.isExecutableFile(atPath: path) { return path }
        return nil
    }

    static func flush(_ folder: URL) -> Bool { run("meeting_folder.flush_outbox(Path(sys.argv[1]))", folder) }
    static func migrate(_ root: URL) -> Bool { run("meeting_folder.migrate_all(Path(sys.argv[1]))", root) }

    private static func run(_ call: String, _ path: URL) -> Bool {
        guard let python else { print("SKIP: нет Python для проверки движком"); return true }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: python)
        process.arguments = ["-I", "-c", "import sys; sys.path.insert(0, \(quoted(engineDir.path))); from pathlib import Path; "
                             + "from mostik_engine import meeting_folder; \(call)", path.path]
        process.environment = ["PATH": "/usr/bin:/bin", "HOME": FileManager.default.temporaryDirectory.path]
        process.standardOutput = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    private static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") + "'"
    }
}
