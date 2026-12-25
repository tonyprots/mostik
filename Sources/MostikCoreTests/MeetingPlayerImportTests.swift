import Foundation
import MostikCore

/// Из разбора GZ Whisper (2026-11-03): проигрыватель встречи, импорт записей, вопрос при выходе,
/// отмена правок говорящих.
func runMeetingPlayerImportTests() {
    // MARK: QuitGuard
    equal(QuitGuard.decide(recording: false, transcribing: 0, importing: 0, systemQuit: false), .quit)
    equal(QuitGuard.decide(recording: true, transcribing: 0, importing: 0, systemQuit: false), .ask(.recording))
    equal(QuitGuard.decide(recording: true, transcribing: 2, importing: 1, systemQuit: false), .ask(.recording),
          "запись важнее очереди")
    equal(QuitGuard.decide(recording: false, transcribing: 1, importing: 0, systemQuit: false),
          .ask(.busy(transcribing: 1, importing: 0)))
    equal(QuitGuard.decide(recording: false, transcribing: 0, importing: 3, systemQuit: false),
          .ask(.busy(transcribing: 0, importing: 3)))
    equal(QuitGuard.decide(recording: true, transcribing: 0, importing: 0, systemQuit: true), .stopAndQuit,
          "выключение Mac: не спрашиваем, сохраняем запись")
    equal(QuitGuard.decide(recording: false, transcribing: 4, importing: 1, systemQuit: true), .quit)
    do {
        let busy = QuitGuard.copy(.busy(transcribing: 2, importing: 5))
        check(busy.title.contains("2") && busy.title.contains("5"), "в заголовке оба счётчика: \(busy.title)")
        let importOnly = QuitGuard.copy(.busy(transcribing: 0, importing: 1))
        check(!importOnly.message.isEmpty && !importOnly.message.hasPrefix(" "), "только импорт: \(importOnly.message)")
        equal(QuitGuard.copy(.busy(transcribing: 0, importing: 1)).message == QuitGuard.copy(.busy(transcribing: 1, importing: 1)).message,
              false, "без расшифровки не обещаем её продолжить")
        check(!QuitGuard.copy(.recording).quit.isEmpty && !QuitGuard.copy(.recording).stay.isEmpty, "кнопки подписаны")
        check(!QuitGuard.copy(.busy(transcribing: 1, importing: 0)).message.contains("5"), "импорта нет — о нём ни слова")
    }

    // MARK: MeetingImport
    do {
        var c = DateComponents()
        c.year = 2026; c.month = 11; c.day = 3; c.hour = 9; c.minute = 5; c.second = 7
        let date = Calendar.current.date(from: c)!
        equal(MeetingImport.folderName(started: date, existing: []), "2026-11-03-090507")
        equal(MeetingImport.folderName(started: date, existing: ["2026-11-03-090507"]), "2026-11-03-090507-2")
        equal(MeetingImport.folderName(started: date, existing: ["2026-11-03-090507", "2026-11-03-090507-2"]),
              "2026-11-03-090507-3")
        check(MeetingFolder.folderDate("2026-11-03-090507-2") != nil, "суффикс понимает MeetingFolder.folderDate")

        let early = date.addingTimeInterval(-3600)
        equal(MeetingImport.recordedAt(created: date, modified: early), early, "копия: берём дату изменения")
        equal(MeetingImport.recordedAt(created: early, modified: date), early)
        equal(MeetingImport.recordedAt(created: nil, modified: nil, now: date), date)

        equal(MeetingImport.title(for: URL(fileURLWithPath: "/tmp/Созвон_с_Борисом.m4a")), "Созвон с Борисом")
        equal(MeetingImport.title(for: URL(fileURLWithPath: "/tmp/запись.mp4")), "запись")

        let patch = MeetingImport.manifestPatch(title: "Созвон", file: "Созвон.m4a", started: date, duration: 61.26)
        equal(patch["title_source"] as? String, "default")
        equal(patch["duration_seconds"] as? Double, 61.3)
        equal((patch["source"] as? [String: String])?["kind"], "import")
        equal((patch["source"] as? [String: String])?["file"], "Созвон.m4a")
        equal((patch["transcript"] as? [String: Any])?["status"] as? String, "pending",
              "pending — после перезапуска встречу дорасшифрует M12")
        let segments = MeetingSegment.fromManifest(["recording": patch["recording"]!])
        equal(segments.map(\.file), ["system.wav"])
        equal(segments.first?.track, .system, "все голоса — собеседники, их делит модель голосов")

        // Кандидаты: звук и видео — да, текст и папки — нет.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mostik-import-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for name in ["a.m4a", "b.MP3", "c.mov", "d.txt", "e.wav"] {
            FileManager.default.createFile(atPath: dir.appendingPathComponent(name).path, contents: Data([0]))
        }
        let sub = dir.appendingPathComponent("folder.m4a", isDirectory: true)
        try? FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        equal(["a.m4a", "b.MP3", "c.mov", "d.txt", "e.wav", "folder.m4a", "missing.m4a"]
                .map { MeetingImport.isCandidate(dir.appendingPathComponent($0)) },
              [true, true, true, false, true, false, false])
        check(MeetingImport.Failure.unsupported(ext: "ogg").text.contains(".ogg"), "в причине назван формат")
    }

    // MARK: импорт и список встреч: журнал временной папки, длительность по системной дорожке
    do {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mostik-import-scan-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let temp = root.appendingPathComponent(MeetingImport.tempPrefix + "x", isDirectory: true)
        let final = root.appendingPathComponent("2026-11-03-090507", isDirectory: true)
        try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let patch = MeetingImport.manifestPatch(title: "Созвон", file: "Созвон.m4a", started: Date(), duration: 61)
        check(ManifestOutbox.stage(temp, patch), "патч лёг в журнал временной папки")
        check(MeetingLibraryScan.scan(root: root) { _ in nil }.isEmpty, "незаконченный импорт в списке не виден")
        try? FileManager.default.moveItem(at: temp, to: final)
        let entry = MeetingLibraryScan.scan(root: root) { $0.lastPathComponent == MeetingImport.track ? 61 : nil }.first
        equal(entry?.manifestTitle, "Созвон", "журнал переехал вместе с папкой")
        equal(entry?.duration, 61, "микрофона нет — длительность по системной дорожке")
    }

    // MARK: MeetingPlayback
    do {
        typealias P = MeetingPlayback.Piece
        let pieces = [P(file: "mic.wav", offset: 0, length: 60), P(file: "mic-2.wav", offset: 90, length: 30)]
        equal(MeetingPlayback.duration(pieces), 120)
        equal(MeetingPlayback.duration([]), 0)
        equal(MeetingPlayback.cues(pieces, from: 0),
              [.init(file: "mic.wav", startInFile: 0, delay: 0), .init(file: "mic-2.wav", startInFile: 0, delay: 90)])
        equal(MeetingPlayback.cues(pieces, from: 70), [.init(file: "mic-2.wav", startInFile: 0, delay: 20)],
              "пауза между сегментами: первый уже отыграл")
        equal(MeetingPlayback.cues(pieces, from: 100), [.init(file: "mic-2.wav", startInFile: 10, delay: 0)])
        equal(MeetingPlayback.cues(pieces, from: 120), [])
        equal(MeetingPlayback.cues([P(file: "x", offset: 0, length: 0)], from: 0), [], "пустой сегмент пропущен")

        equal(MeetingPlayback.clamp(-3, duration: 50), 0)
        equal(MeetingPlayback.clamp(70, duration: 50), 50)
        equal(MeetingPlayback.clamp(20, duration: 50), 20)

        let starts: [(id: Int, start: Double?)] = [(0, 0), (1, nil), (2, 12), (3, 30)]
        equal(MeetingPlayback.line(at: 5, starts: starts), 0)
        equal(MeetingPlayback.line(at: 11.97, starts: starts), 2, "допуск 0,05 с: «Слушать с» подсвечивает свою реплику")
        equal(MeetingPlayback.line(at: 29, starts: starts), 2, "пометка не подсвечивается")
        equal(MeetingPlayback.line(at: 300, starts: starts), 3)
        equal(MeetingPlayback.line(at: 5, starts: [(0, 10)]), nil, "до первой реплики — ничего")

        equal(MeetingPlayback.rateLabel(1, russian: true), "1×")
        equal(MeetingPlayback.rateLabel(1.25, russian: true), "1,25×")
        equal(MeetingPlayback.rateLabel(1.5, russian: false), "1.5×")
        equal(MeetingPlayback.rates.first, 1)
    }

    // MARK: SpeakerUndo
    do {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mostik-undo-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        equal(SpeakerUndo.depth(folder: dir), 0, "нет папки history — нечего отменять")
        let history = dir.appendingPathComponent("history")
        try? FileManager.default.createDirectory(at: history, withIntermediateDirectories: true)
        for name in ["speakers-1.json", "speakers-2.json", "speakers-3.tmp", "summary-1.json"] {
            FileManager.default.createFile(atPath: history.appendingPathComponent(name).path, contents: Data("{}".utf8))
        }
        equal(SpeakerUndo.depth(folder: dir), 2, "считаются только снимки говорящих")
    }
}
