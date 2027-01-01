import Foundation

public struct HistoryEntry: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var createdAt: Date
    public var text: String
    public var insertedText: String
    public var doubts: [Doubt]
    public var corrections: [Correction]
    public var language: String
    public var audioSeconds: Double
    public var latencyMs: Double
    public var appName: String
    public var agent: Bool
    public var audioPath: String?
    /// "inserted" | "clipboard" | "failed" | "secure_input" | "cancelled" (Esc, H2) | "undone" (откат, R4)
    /// | "command" (голосовая команда D6: текст стал черновиком события или письма, в поле не вставлялся)
    /// | "restored" (отменённую вернули в историю, решение 6)
    public var outcome: String
    public var verifier: String
    /// Отметка «агент понял не так» из старых версий: в интерфейсе её не ставят и не показывают,
    /// поле держит чтение прежних `history.jsonl`.
    public var agentMisread: Bool
    /// Как сказано: текст основной модели до словаря и сомнений (D2). Старые записи — nil.
    public var rawText: String? = nil
    /// Проверка вставки (R2): "confirmed" | "not_inserted" | "unknown"; nil — не проверялась.
    public var pasteCheck: String? = nil
    /// Когда запись стала «отменена» (решение 6). Ставит `HistoryStore.append`. Срок отменённых
    /// (`cancelledDictationDays`) считается от него; у записей «отменено» из версий до решения 6 поля нет,
    /// и они живут обычный срок истории — обновление не удаляет их задним числом.
    public var cancelledAt: Date? = nil

    public init(id: String, createdAt: Date = Date(), text: String, insertedText: String = "", doubts: [Doubt] = [],
                corrections: [Correction] = [], language: String = "ru", audioSeconds: Double = 0,
                latencyMs: Double = 0, appName: String = "", agent: Bool = false, audioPath: String? = nil,
                outcome: String = "inserted", verifier: String = "done", agentMisread: Bool = false,
                rawText: String? = nil) {
        self.id = id; self.createdAt = createdAt; self.text = text; self.insertedText = insertedText
        self.doubts = doubts; self.corrections = corrections; self.language = language
        self.audioSeconds = audioSeconds; self.latencyMs = latencyMs; self.appName = appName
        self.agent = agent; self.audioPath = audioPath; self.outcome = outcome
        self.verifier = verifier; self.agentMisread = agentMisread; self.rawText = rawText
    }
}

extension HistoryEntry {
    /// Отменённая диктовка (Esc, «Отмена»): текст хранится ограниченно (`MostikSettings.cancelledDictationDays`).
    public static let cancelledOutcome = "cancelled"
    /// Отменённую вернули в историю: дальше живёт как обычная запись.
    public static let restoredOutcome = "restored"

    public var isCancelled: Bool { outcome == Self.cancelledOutcome }

    /// Текст не дошёл до поля: проверка вставки его там не нашла или диктовка сорвалась. Он есть только в истории.
    public var notDelivered: Bool {
        !isCancelled && (pasteCheck == PasteCheck.notInserted.rawValue || outcome == "failed")
    }

    /// Отменённая под правилом решения 6: срок ограничен и считается от `cancelledAt`.
    public func cancelledExpired(after retention: TimeInterval, now: Date) -> Bool {
        guard isCancelled, let cancelledAt else { return false }
        return now.timeIntervalSince(cancelledAt) > retention
    }

    /// Текст для «Вставить» и «Скопировать»: что ушло бы в поле — без пробела на стыке с прежним местом
    /// и без блока слов под вопросом у старых записей агентам (C4).
    public var deliverableText: String {
        let sent = insertedText.isEmpty ? text : insertedText
        return (agent ? DoubtResolution.legacyBody(sent) : sent).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// «Восстановить в историю»: запись больше не «отменена» и не уходит раньше срока истории.
    public func restoredFromCancel() -> HistoryEntry {
        var copy = self
        if copy.isCancelled { copy.outcome = Self.restoredOutcome; copy.cancelledAt = nil }
        return copy
    }
}

/// История диктовок: один JSON на строку, новые в конце. Хранение
/// ограничено сроком; аудио удаляется вместе с записью.
public final class HistoryStore: @unchecked Sendable {
    public let fileURL: URL
    /// Папка звука диктовок: `prune` удаляет только внутри неё (П10, инфо). По умолчанию — папка истории.
    public let audioRoot: URL
    /// Папку звука передали явно (`recordings/` приложения): только тогда `prune` ищет в ней осиротевшие WAV.
    private let ownsAudioRoot: Bool
    private let lock = NSLock()
    private let fileManager: FileManager

    public init(fileURL: URL, audioRoot: URL? = nil, fileManager: FileManager = .default) {
        self.fileURL = fileURL
        self.audioRoot = audioRoot ?? fileURL.deletingLastPathComponent()
        self.ownsAudioRoot = audioRoot != nil
        self.fileManager = fileManager
    }

    private func removeOrphanAudio(referenced: [String], olderThan age: TimeInterval, now: Date) {
        let known = Set(referenced.map { URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath().path })
        for name in (try? fileManager.contentsOfDirectory(atPath: audioRoot.path)) ?? []
        where name.lowercased().hasSuffix(".wav") {
            let url = audioRoot.appendingPathComponent(name)
            // attributesOfItem не идёт по ссылкам: симлинк из папки звука наружу не удаляем и не читаем.
            guard let attrs = try? fileManager.attributesOfItem(atPath: url.path),
                  attrs[.type] as? FileAttributeType == .typeRegular,
                  let modified = attrs[.modificationDate] as? Date, now.timeIntervalSince(modified) > age,
                  !known.contains(url.standardizedFileURL.resolvingSymlinksInPath().path) else { continue }
            removeAudio(url.path)
        }
    }

    /// Удалить звук записи, если путь внутри `audioRoot`: путь из подложенной истории файлов вне папки не тронет.
    private func removeAudio(_ path: String) {
        let root = audioRoot.standardizedFileURL.resolvingSymlinksInPath().path
        let file = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
        guard file.hasPrefix(root.hasSuffix("/") ? root : root + "/") else { return }
        try? fileManager.removeItem(atPath: file)
    }

    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }

    private static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    /// Все записи, новые первыми. Повреждённые строки пропускаются.
    public func load() -> [HistoryEntry] {
        lock.lock(); defer { lock.unlock() }
        return (try? readUnlocked().entries.reversed()) ?? []
    }

    private func readUnlocked() throws -> (entries: [HistoryEntry], needsCompaction: Bool) {
        let data: Data
        do { data = try Data(contentsOf: fileURL) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return ([], false) }
        let decoder = Self.decoder()
        var byID: [String: Int] = [:]
        var entries: [HistoryEntry] = []
        var needsCompaction = false
        for line in data.split(separator: UInt8(ascii: "\n")) where !line.isEmpty {
            guard let entry = try? decoder.decode(HistoryEntry.self, from: Data(line)) else {
                needsCompaction = true
                continue
            }
            if let index = byID[entry.id] {
                entries[index] = entry
                needsCompaction = true
            } else {
                byID[entry.id] = entries.count
                entries.append(entry)
            }
        }
        return (entries, needsCompaction)
    }

    public func append(_ entry: HistoryEntry) throws {
        lock.lock(); defer { lock.unlock() }
        // П10 р4 Р4-4л: отклонённая вставка в поле пароля — без текста и звука (`SecureDictation`).
        let original = entry
        var entry = SecureDictation.forHistory(entry)
        // Решение 6: отметка времени отмены — у новых записей «отменена» (и у старых, когда их снова отменили).
        if entry.isCancelled, entry.cancelledAt == nil { entry.cancelledAt = Date() }
        if !entry.isCancelled { entry.cancelledAt = nil }
        if entry.audioPath == nil, let path = original.audioPath, original.outcome == SecureDictation.outcome {
            removeAudio(path)
        }
        try fileManager.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var line = try Self.encoder().encode(entry)
        line.append(UInt8(ascii: "\n"))
        if fileManager.fileExists(atPath: fileURL.path) {
            let handle = try FileHandle(forWritingTo: fileURL)
            defer { try? handle.close() }
            let end = try handle.seekToEnd()
            // Прошлый процесс упал посреди записи — файл кончается без перевода строки. Новую запись
            // с новой строки: иначе она склеится с обрывком и пропадёт при ближайшей уборке.
            if end > 0, let reader = try? FileHandle(forReadingFrom: fileURL) {
                defer { try? reader.close() }
                try? reader.seek(toOffset: end - 1)
                if let last = try? reader.read(upToCount: 1), last != Data([UInt8(ascii: "\n")]) {
                    line.insert(UInt8(ascii: "\n"), at: 0)
                }
            }
            try handle.write(contentsOf: line)
        } else {
            try line.write(to: fileURL, options: .withoutOverwriting)
        }
    }

    /// Дописать запись и вернуть то, что легло в файл (П10 р5 Р5-1л): это и кладут в память приложения.
    /// Запись `secure_input` и в файле, и в памяти — без текста, сомнений и звука; ошибка записи — молча, как раньше.
    @discardableResult
    public func record(_ entry: HistoryEntry) -> HistoryEntry {
        var entry = entry
        if entry.isCancelled, entry.cancelledAt == nil { entry.cancelledAt = Date() }
        try? append(entry)
        return SecureDictation.forHistory(entry)
    }

    /// Обновление записи — дописываем новую версию; при чтении побеждает последняя.
    public func update(_ entry: HistoryEntry) throws { try append(entry) }

    /// Удаляет одну запись (все её версии) и её звук; переписывает файл компактно. false — такой нет.
    @discardableResult
    public func remove(id: String) throws -> Bool {
        lock.lock(); defer { lock.unlock() }
        let entries = try readUnlocked().entries
        guard let gone = entries.first(where: { $0.id == id }) else { return false }
        let encoder = Self.encoder()
        var data = Data()
        for entry in entries where entry.id != id {
            data.append(try encoder.encode(entry))
            data.append(UInt8(ascii: "\n"))
        }
        try data.write(to: fileURL, options: .atomic)
        if let path = gone.audioPath, !entries.contains(where: { $0.id != id && $0.audioPath == path }) {
            removeAudio(path)
        }
        return true
    }

    /// Убирает записи старше `retention` секунд и их аудио; переписывает файл компактно.
    /// `audioRetention`: у записей старше этого срока удаляется звук, текст остаётся (П10: 1 день).
    @discardableResult
    public func prune(retention: TimeInterval, audioRetention: TimeInterval? = nil,
                      cancelledRetention: TimeInterval? = nil, now: Date = Date()) throws -> Int {
        try pruneAndLoad(retention: retention, audioRetention: audioRetention, cancelledRetention: cancelledRetention,
                         now: now).removed
    }

    /// `cancelledRetention`: отменённые записи старше этого срока (от `cancelledAt`) удаляются целиком (решение 6).
    /// Записи «отменено» без `cancelledAt` (до решения 6) живут обычный срок `retention`.
    public func pruneAndLoad(retention: TimeInterval, audioRetention: TimeInterval? = nil,
                             cancelledRetention: TimeInterval? = nil,
                             now: Date = Date()) throws -> (removed: Int, entries: [HistoryEntry]) {
        lock.lock(); defer { lock.unlock() }
        let (entries, needsCompaction) = try readUnlocked()
        let expired = { (entry: HistoryEntry) -> Bool in
            let age = now.timeIntervalSince(entry.createdAt)
            return age > retention || cancelledRetention.map { entry.cancelledExpired(after: $0, now: now) } == true
        }
        var keep = entries.filter { !expired($0) }
        let dropped = entries.filter(expired)
        var changed = needsCompaction || !dropped.isEmpty
        var expiredAudio = Set(dropped.compactMap(\.audioPath))
        if let audioRetention {
            for index in keep.indices where now.timeIntervalSince(keep[index].createdAt) > audioRetention {
                guard let path = keep[index].audioPath else { continue }
                expiredAudio.insert(path)
                keep[index].audioPath = nil
                changed = true
            }
        }
        if changed {
            let encoder = Self.encoder()
            var data = Data()
            for entry in keep {
                data.append(try encoder.encode(entry))
                data.append(UInt8(ascii: "\n"))
            }
            try data.write(to: fileURL, options: .atomic)
        }
        // Сначала фиксируем изменения JSONL: при отказе диска прежней истории по-прежнему доступен её звук.
        let referenced = keep.compactMap(\.audioPath)
        for path in expiredAudio.subtracting(referenced) { removeAudio(path) }
        if ownsAudioRoot, let audioRetention {
            removeOrphanAudio(referenced: referenced, olderThan: audioRetention, now: now)
        }
        return (dropped.count, keep.reversed())
    }
}
