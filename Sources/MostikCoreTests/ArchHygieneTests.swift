import Foundation
import MostikCore

/// Трек ARCH (ревью 2026-12-21): замок манифеста, снимок настроек движка, версия протокола,
/// отмена расшифровки встречи. Всё на синтетических папках во временном каталоге.
func runArchHygieneTests() {
    runManifestLockTests()
    runEngineProtocolTests()
    runMeetingCancelTests()
}

/// ARCH-2: flock на `.manifest.lock` вокруг «прочитать — слить — записать».
func runManifestLockTests() {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("mostik-lock-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    let folder = root.appendingPathComponent("2026-12-01-100000")
    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)

    // Имя замка совпадает с движком.
    equal(MeetingFolder.lockName, ".manifest.lock", "имя файла замка как у meeting_folder.py")

    // Запись создаёт файл замка, но он не попадает ни в files, ни в audio.files.
    let first = MeetingFolder.update(folder, ["title": "Синк"])
    check(fm.fileExists(atPath: folder.appendingPathComponent(MeetingFolder.lockName).path), "файл замка создан")
    check(!((first["files"] as? [String: String]) ?? [:]).values.contains(MeetingFolder.lockName), "замок не в files")
    check(!((first["audio"] as? [String: Any])?["files"] as? [String] ?? []).contains(MeetingFolder.lockName), "замок не в audio")

    // Потоки приложения не теряют патчи друг друга.
    DispatchQueue.concurrentPerform(iterations: 40) { index in
        MeetingFolder.update(folder, ["lock_test": ["k\(index)": index]])
    }
    equal((MeetingFolder.readManifest(folder)?["lock_test"] as? [String: Any])?.count, 40, "все 40 патчей на месте")

    // Чужой держатель (отдельный дескриптор — как другой процесс): ограниченное ожидание и запись без замка.
    let fd = open(folder.appendingPathComponent(MeetingFolder.lockName).path, O_RDWR)
    check(fd >= 0 && flock(fd, LOCK_EX) == 0, "держим замок как чужой процесс")
    var logged: [String] = []
    let savedLog = MeetingFolder.lockLog
    MeetingFolder.lockLog = { logged.append($0) }
    let started = Date()
    let busy = MeetingFolder.withManifestLockReport(folder, wait: 0.1) { $0 }
    check(!busy, "замок занят — тело выполняется без него")
    check(Date().timeIntervalSince(started) < 1.5, "ожидание ограничено")
    check(logged.contains { $0.contains("manifest lock busy") }, "в лог ушло предупреждение")

    // Держатель отпускает замок — запись его дожидается.
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { flock(fd, LOCK_UN) }
    let waited = MeetingFolder.withManifestLockReport(folder, wait: 3) { $0 }
    check(waited, "дождались снятия чужого замка")
    close(fd)

    // Нет папки — замок не открыть, но вызов не падает.
    let missing = root.appendingPathComponent("нет-такой")
    let noLock = MeetingFolder.withManifestLockReport(missing, wait: 0) { $0 }
    check(!noLock, "без папки — без замка, без падения")
    check(logged.contains { $0.contains("manifest lock unavailable") }, "и это видно в логе")
    MeetingFolder.lockLog = savedLog
}

/// ARCH-3, ARCH-8: версия протокола и снимок настроек в `hello`.
func runEngineProtocolTests() {
    // Поля hello: версия всегда, снимок и settings_only — только для первой строки процесса.
    let plain = EngineProtocol.helloFields(polishCLI: "codex", settings: nil)
    equal(plain["protocol"], .number(Double(EngineProtocol.version)), "hello несёт версию протокола")
    equal(plain["polish_cli"], .string("codex"), "и выбор CLI")
    check(plain["settings"] == nil && plain["settings_only"] == nil, "обычный hello без снимка")

    var settings = MostikSettings()
    settings.voiceMemory = true
    settings.voiceMemoryConsent = false
    settings.hiddenTerms = ["Kafka"]
    var snapshot = EngineSettingsSnapshot(settings: settings)
    equal(snapshot.fields["voice_memory"], .bool(false), "голосовая память без согласия — выключена, как voices_config")
    equal(snapshot.fields["hidden_terms"], .array([.string("Kafka")]), "скрытые термины")
    equal(snapshot.fields["polish_cli"], .string(settings.polish.cli.rawValue), "CLI причёсывания")
    check(!snapshot.hasPower, "питания в Настройках нет")

    // Живые команды обновляют снимок — следующий процесс получит их первой строкой.
    snapshot.record("power", fields: ["thermal": .string("serious"), "on_battery": .bool(false)])
    snapshot.record("voices_config", fields: ["enabled": .bool(true)])
    snapshot.record("hidden_terms", fields: ["terms": .array([.string("Mostik")])])
    snapshot.record("start", fields: ["session": .string("s")])
    check(snapshot.hasPower, "питание из команды power")
    equal(snapshot.fields["voice_memory"], .bool(true), "voices_config")
    equal(snapshot.fields["hidden_terms"], .array([.string("Mostik")]), "hidden_terms")
    equal(snapshot.fields["owner_voice"], .bool(false), "отпечаток своего голоса выключен по умолчанию (ASR-5)")
    snapshot.record("owner_voice_config", fields: ["enabled": .bool(true)])
    equal(snapshot.fields["owner_voice"], .bool(true), "owner_voice_config")
    equal(snapshot.fields["developer_terms"], .bool(false), "IT-термины выключены по умолчанию")
    snapshot.record("developer_terms_config", fields: ["enabled": .bool(true)])
    equal(snapshot.fields["developer_terms"], .bool(true), "developer_terms_config")
    equal(snapshot.fields.count, 6, "посторонние команды снимок не трогают")

    // Смена Настроек не стирает питание.
    settings.hiddenTerms = []
    snapshot.seed(from: settings)
    check(snapshot.hasPower, "питание пережило seed")
    equal(snapshot.fields["hidden_terms"], .array([]), "термины из новых Настроек")

    let first = EngineProtocol.helloFields(polishCLI: nil, settings: snapshot, settingsOnly: true)
    equal(first["settings_only"], .bool(true), "первая строка — без опроса бэкендов")
    if case .object(let sent)? = first["settings"] { equal(sent, snapshot.fields, "снимок целиком") }
    else { check(false, "в hello нет снимка") }
    let line = EngineCodec.command("hello", id: 1, fields: first)
    check(line.contains("\"settings\"") && line.contains("\"protocol\":\(EngineProtocol.version)"), "строка команды")

    // Версия движка.
    check(EngineProtocol.mismatchWarning(["protocol": .number(Double(EngineProtocol.version))]) == nil, "совпала")
    check(EngineProtocol.mismatchWarning(["protocol": .number(99)])?.contains("mismatch") == true, "другая — предупреждение")
    check(EngineProtocol.mismatchWarning([:])?.contains("older engine") == true, "старый движок без поля")
    check(EngineProtocol.mismatchWarning(["protocol": .string("1")]) != nil, "не число")
}

/// ARCH-4: отмена расшифровки встречи.
func runMeetingCancelTests() {
    equal(MeetingCancel.outcome(reply: "running"), .awaitEngine, "идущую останавливает движок")
    equal(MeetingCancel.outcome(reply: "queued"), .awaitEngine, "ждущую снимает движок")
    equal(MeetingCancel.outcome(reply: "none"), .dropLocally, "движок не знает — снимаем сами")
    equal(MeetingCancel.outcome(reply: nil), .dropLocally, "нет ответа — тоже")
    equal(EngineErrorText.short(code: MeetingCancel.code, message: "расшифровка встречи отменена"), "Расшифровка отменена",
          "короткая фраза вместо сообщения движка")

    // Патч манифеста — свой статус cancelled (решение 6): восстановление брошенных встреч её не возьмёт.
    let fm = FileManager.default
    let folder = fm.temporaryDirectory.appendingPathComponent("mostik-cancel-\(UUID().uuidString)/2026-12-01-110000")
    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: folder.deletingLastPathComponent()) }
    try? Data([0, 1, 2, 3]).write(to: folder.appendingPathComponent("mic.wav"))
    MeetingFolder.update(folder, ["transcript": ["status": "pending", "attempts": 0]])
    MeetingFolder.update(folder, MeetingCancel.manifestPatch(now: Date()))
    let summary = MeetingFolder.summary(folder)
    equal(summary?.transcript, "cancelled", "статус cancelled")
    equal(MeetingRecovery.decide(summary: summary, hasAudio: true, hasTranscript: false, isRecordingNow: false), .none,
          "отменённую не расшифровываем заново сами")

    // meeting_done — по id команды: снятое отменой задание чужой итог не забирает.
    equal(MeetingCancel.jobIndex(commands: [7, 9], eventID: 9), 1, "итог второй встречи — второму заданию")
    equal(MeetingCancel.jobIndex(commands: [9], eventID: 7), nil, "задание 7 снято отменой — итог пропускаем")
    equal(MeetingCancel.jobIndex(commands: [7, 9], eventID: nil), 0, "старый движок без id — первое, как раньше")
    equal(MeetingCancel.jobIndex(commands: [], eventID: nil), nil, "очередь пуста")
    let done = EngineCodec.decode(line: #"{"event":"meeting_done","id":12,"transcript_md":"/t.md","transcript_json":"/t.json","speakers":2,"seconds":1.5}"#)
    if case .meetingDone(let value)? = done { equal(value.id, 12, "id команды разобран") } else { check(false, "meeting_done разобран") }
    let legacy = EngineCodec.decode(line: #"{"event":"meeting_done","transcript_md":"/t.md","transcript_json":"/t.json","speakers":2,"seconds":1.5}"#)
    if case .meetingDone(let value)? = legacy { equal(value.id, nil, "без id — nil") } else { check(false, "старый meeting_done разобран") }

    // Кнопка отмены: только у встреч с заданием в очереди и без идущей отмены.
    equal(MeetingCancel.cancellable(queued: ["a", "b"], cancelling: ["b"]), ["a"], "у отменяемой кнопки нет")
    equal(MeetingCancel.cancellable(queued: [], cancelling: []), [], "«Сохраняю звук» — задания ещё нет, кнопки нет")
}
