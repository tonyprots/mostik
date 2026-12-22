import Foundation

/// Папка встречи как контракт (M10). Описание формата — `docs/meeting-folder.md`.
///
/// ARCH-2: `manifest.json` пишет только движок. Приложение свои поля кладёт патчем в журнал
/// `.manifest-outbox.jsonl` (`ManifestOutbox`) и шлёт движку `manifest_patch`; правила слияния,
/// базовый манифест и служебные поля (`files`, `audio.files`, `updated_at`) — только в
/// `engine/mostik_engine/meeting_folder.py`. Чтение (`readManifest`) накладывает ждущие патчи журнала,
/// чтобы интерфейс не отставал, пока движок перезапускается.
public enum MeetingFolder {
    public static let manifestName = "manifest.json"
    /// flock на этом файле держат движок (`MANIFEST_LOCK_FILE` в `meeting_folder.py`) на всё
    /// «прочитать — слить — записать» и приложение на дописывание журнала. Файл скрытый и служебный.
    public static let lockName = ".manifest.lock"
    /// Сколько ждать чужой замок, секунды; дольше — пишем без замка и пишем в лог.
    public static var lockWait: TimeInterval = 2
    /// Куда сообщить, что запись пошла без замка (приложение подставляет свой лог). По умолчанию NSLog.
    public static var lockLog: (String) -> Void = { NSLog("%@", $0) }
    public static let meetingName = "meeting.md"
    public static let notesName = "notes.md"
    public static let transcriptName = "transcript.json"

    /// Каждая новая запись получает собственную папку, даже если два старта пришлись на одну секунду.
    public static func reserve(in root: URL, started: Date) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let stem = formatter.string(from: started)
        var index = 1
        while true {
            let name = index == 1 ? stem : "\(stem)-\(index)"
            let folder = root.appendingPathComponent(name, isDirectory: true)
            do {
                try fm.createDirectory(at: folder, withIntermediateDirectories: false)
                return folder
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError {
                index += 1
            }
        }
    }

    public static func manifestURL(_ folder: URL) -> URL { folder.appendingPathComponent(manifestName) }

    /// Только файл `manifest.json`; нет файла или он битый — nil.
    public static func readManifestFile(_ folder: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: manifestURL(folder)),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return value
    }

    /// Манифест для чтения: файл плюс ещё не разобранные движком патчи журнала (ARCH-2). Манифеста нет,
    /// а журнал есть — патчи поверх минимального вида (`ManifestOutbox.missingManifestView`). Битый файл — nil.
    ///
    /// Журнал читается ДО файла (без замка): строку, которую движок разберёт между двумя чтениями, новый файл
    /// уже содержит вместе с её id в `outbox_applied`. В обратном порядке можно получить старый файл и уже
    /// пустой журнал — и не увидеть, например, «Только на этом Mac».
    public static func readManifest(_ folder: URL) -> [String: Any]? {
        let journal = ManifestOutbox.entries(folder)
        readHookAfterJournal?(folder)
        let file = readManifestFile(folder)
        if file == nil, let raw = try? Data(contentsOf: manifestURL(folder)), !raw.isEmpty { return nil }
        let pending = ManifestOutbox.pending(journal, manifest: file)
        guard !pending.isEmpty else { return file }
        return ManifestOutbox.overlay(file ?? ManifestOutbox.missingManifestView, pending)
    }

    /// Только для тестов: вклиниться между чтением журнала и файла в `readManifest`.
    @_spi(Testing) public nonisolated(unsafe) static var readHookAfterJournal: ((URL) -> Void)?

    /// Патч манифеста (ARCH-2): строка в журнал папки и команда `manifest_patch` движку. Сам `manifest.json`
    /// приложение не пишет. NSNull в patch — `null` в JSON. Ключи из `replacing` верхнего уровня движок
    /// заменит целиком, а не сольёт: так значение, которое пишущий каждый раз собирает полностью
    /// (`call_canary`), не смешивается с прежней частью записи. Возвращает манифест, как его увидит
    /// чтение сразу после патча (файл + ждущие патчи); битый манифест — пустой словарь.
    @discardableResult
    public static func update(_ folder: URL, _ patch: [String: Any], replacing: Set<String> = [],
                              now: Date = Date()) -> [String: Any] {
        ManifestOutbox.submit(folder, patch, replacing: replacing, now: now)
        return readManifest(folder) ?? [:]
    }

    /// Межпроцессный замок манифеста (ARCH-2). Внутри процесса — ещё и общий рекурсивный замок: flock в macOS
    /// привязан к открытому файлу, и два потока с разными дескрипторами тоже исключают друг друга,
    /// но так потоки не тратят ожидание. `wait` ограничен; не дождались — `body` всё равно
    /// выполняется, в лог уходит предупреждение. Вариант с `Report` отдаёт в замыкание, взят ли замок.
    public static func withManifestLock<T>(_ folder: URL, wait: TimeInterval? = nil, _ body: () -> T) -> T {
        withManifestLockReport(folder, wait: wait) { _ in body() }
    }

    public static func withManifestLockReport<T>(_ folder: URL, wait: TimeInterval? = nil, _ body: (Bool) -> T) -> T {
        threadLock.lock()
        defer { threadLock.unlock() }
        let path = folder.appendingPathComponent(lockName).path
        let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else {
            lockLog("Mostik: manifest lock unavailable (errno \(errno)); writing without lock")
            return body(false)
        }
        defer { close(fd) }
        let deadline = Date().addingTimeInterval(max(0, wait ?? lockWait))
        var locked = false
        while true {
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { locked = true; break }
            guard errno == EWOULDBLOCK || errno == EINTR else {
                lockLog("Mostik: manifest lock failed (errno \(errno)); writing without lock")
                break
            }
            if Date() >= deadline {
                lockLog("Mostik: manifest lock busy; writing without lock")
                break
            }
            usleep(20_000)
        }
        defer { if locked { flock(fd, LOCK_UN) } }
        return body(locked)
    }

    private static let threadLock = NSRecursiveLock()

    /// `mic.wav`, `system.wav` и сегменты `mic.2.wav`… (M12); после сжатия — `.flac` или `.caf` (REC-8).
    public static func audioFiles(_ folder: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter(isAudioName).sorted()
    }

    public static func isAudioName(_ name: String) -> Bool { MeetingAudioName.isAudio(name) }

    /// Время начала из имени папки `yyyy-MM-dd-HHmmss` (старое — `yyyy-MM-dd-HHmm`, бывает суффикс `-2`).
    public static func folderDate(_ name: String) -> Date? {
        guard let match = name.range(of: #"^\d{4}-\d{2}-\d{2}-(\d{6}|\d{4})"#, options: .regularExpression) else { return nil }
        let stem = String(name[match])
        let rest = name[match.upperBound...]
        guard rest.isEmpty || rest.range(of: #"^-\d+$"#, options: .regularExpression) != nil else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = stem.count == 17 ? "yyyy-MM-dd-HHmmss" : "yyyy-MM-dd-HHmm"
        return f.date(from: stem)
    }

    public static func iso(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = .current
        return f.string(from: date)
    }

    // MARK: чувствительность (W13)

    /// Флаг манифеста ИЛИ `sensitive: true` в шапке `meeting.md` — то же правило, что у движка и MCP.
    public static func isSensitive(_ folder: URL) -> Bool {
        if (readManifest(folder)?["sensitive"] as? Bool) == true { return true }
        guard let text = try? String(contentsOf: folder.appendingPathComponent(meetingName), encoding: .utf8) else {
            return false
        }
        return frontMatterSensitive(text) == true
    }

    /// Значение `sensitive:` в YAML-шапке; нет шапки или ключа — nil.
    public static func frontMatterSensitive(_ text: String) -> Bool? {
        guard let block = frontMatterBlock(text) else { return nil }
        for line in block.split(separator: "\n", omittingEmptySubsequences: false) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("sensitive:") else { continue }
            let value = trimmed.dropFirst("sensitive:".count).trimmingCharacters(in: .whitespaces).lowercased()
            if ["true", "yes", "on"].contains(value) { return true }
            if ["false", "no", "off"].contains(value) { return false }
        }
        return nil
    }

    static func frontMatterBlock(_ text: String) -> Substring? {
        guard text.hasPrefix("---\n") else { return nil }
        let body = text.dropFirst(4)
        guard let end = body.range(of: "\n---") else { return nil }
        return body[..<end.lowerBound]
    }

    /// Поставить флаг: манифест + строка шапки `meeting.md` (движок такую правку человеческой не считает).
    public static func setSensitive(_ folder: URL, _ value: Bool) {
        update(folder, ["sensitive": value])
        let url = folder.appendingPathComponent(meetingName)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let patched = patchFrontMatterSensitive(text, value)
        if patched != text { try? patched.write(to: url, atomically: true, encoding: .utf8) }
    }

    public static func patchFrontMatterSensitive(_ text: String, _ value: Bool) -> String {
        guard let block = frontMatterBlock(text) else { return text }
        var lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if let i = lines.firstIndex(where: { $0.hasPrefix("sensitive:") }) {
            lines[i] = "sensitive: \(value)"
        } else {
            lines.append("sensitive: \(value)")
        }
        let rest = text[block.endIndex...]
        return "---\n" + lines.joined(separator: "\n") + rest
    }

    // MARK: чтение для списка встреч

    /// Что приложению нужно из манифеста для списка и карточки.
    public struct Summary: Equatable, Sendable {
        public var title: String?
        public var sensitive: Bool
        public var recording: String?
        public var transcript: String?
        public var transcriptAttempts: Int
        public var audioKept: Bool
        public var link: String?
        public var app: String?
        /// Код сбоя расшифровки (`transcript.code`): `diarization_memory` — можно повторить без голосов (R3a).
        public var transcriptCode: String? = nil
        public var speakerCount: Int? = nil
        /// Длительность записи из манифеста: звук могли убрать в Корзину после сводки.
        public var durationSeconds: Double? = nil
        /// Отмена повтора (решение 6): есть снимок прежней готовой расшифровки (`transcript.previous`).
        public var hasPreviousTranscript = false
        /// Расшифровку отменил человек (`transcript.status: cancelled`; у манифестов до версии 2 —
        /// `failed` + `code: cancelled`, как и мигрирует движок).
        public var cancelled: Bool { transcript == MeetingCancel.status }
        /// Расшифрована, но без разделения по голосам: нет `fluidaudiocli`, все собеседники — «Собеседник 1».
        public var diarizationUnavailable: Bool {
            transcript == "done" && transcriptCode == EngineErrorText.diarizationUnavailable
        }
        /// Расшифрована, но модель голосов упала на этой записи — тоже одним собеседником.
        public var diarizationFailed: Bool {
            transcript == "done" && transcriptCode == EngineErrorText.diarizationFailed
        }

        public init(title: String? = nil, sensitive: Bool = false, recording: String? = nil, transcript: String? = nil,
                    transcriptAttempts: Int = 0, audioKept: Bool = true, link: String? = nil, app: String? = nil) {
            self.title = title; self.sensitive = sensitive; self.recording = recording; self.transcript = transcript
            self.transcriptAttempts = transcriptAttempts; self.audioKept = audioKept; self.link = link; self.app = app
        }

        public init(manifest: [String: Any], sensitiveOverride: Bool = false) {
            let title = (manifest["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let recording = manifest["recording"] as? [String: Any]
            let transcript = manifest["transcript"] as? [String: Any]
            let audio = manifest["audio"] as? [String: Any]
            let calendar = manifest["calendar"] as? [String: Any]
            self.init(title: title?.isEmpty == false ? title : nil,
                      sensitive: (manifest["sensitive"] as? Bool) == true || sensitiveOverride,
                      recording: recording?["status"] as? String, transcript: transcript?["status"] as? String,
                      transcriptAttempts: transcript?["attempts"] as? Int ?? 0,
                      audioKept: audio?["kept"] as? Bool ?? true,
                      link: calendar?["link"] as? String, app: manifest["app"] as? String)
            transcriptCode = transcript?["code"] as? String
            if self.transcript == "failed", transcriptCode == MeetingCancel.code {
                // Миграция версии 1, как `_cancelled_status` движка: отменённый повтор оставлял расшифровку
                // (`files.transcript_json`), и встреча показывалась готовой — так и остаётся.
                let files = manifest["files"] as? [String: Any]
                self.transcript = files?["transcript_json"] != nil ? "done" : MeetingCancel.status
                transcriptCode = nil
            }
            hasPreviousTranscript = (transcript?["previous"] as? [String: Any])?["status"] as? String == "done"
            speakerCount = transcript?["speaker_count"] as? Int
            durationSeconds = (manifest["duration_seconds"] as? NSNumber)?.doubleValue
        }
    }

    public static func summary(_ folder: URL) -> Summary? {
        guard let manifest = readManifest(folder) else { return nil }
        var result = Summary(manifest: manifest)
        if !result.sensitive { result.sensitive = isSensitive(folder) }
        return result
    }
}
