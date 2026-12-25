import Foundation

/// Список встреч с диска (ARCH-6): папка = встреча, `transcript.md` = готово. Строку интерфейса
/// (подписи, язык) собирает приложение; здесь — только то, что лежит в папке.
public enum MeetingLibraryScan {
    public struct Entry: Equatable, Sendable {
        public var id: String
        public var folder: URL
        public var startedAt: Date
        public var duration: Double
        /// `transcript.md` лежит, и расшифровку не отменили посреди повтора.
        public var done: Bool
        /// Название из манифеста (M10): событие календаря или правка пользователя.
        public var manifestTitle: String?
        public var speakers: Int
        /// Сбой на модели голосов (R3a) переживает перезапуск: код лежит в манифесте.
        public var memoryFailure: Bool
        public var diarizationUnavailable: Bool
        public var diarizationFailed: Bool
        /// Расшифровку отменили (`transcript.status: cancelled`, решение 6).
        public var cancelled = false
        /// После отмены можно вернуть прежнюю расшифровку: `transcript.json` на месте (снимок `previous` не обязателен).
        public var hasPreviousTranscript = false

        public var transcript: URL { folder.appendingPathComponent("transcript.md") }
    }

    /// Отменённую расшифровку можно вернуть к прежней: статус `cancelled` и `transcript.json` на месте.
    /// Файл — главный признак (как `has_previous_transcript` движка): движок пишет его только в конце удачного
    /// прогона, так что у отменённой встречи он от прошлой готовой расшифровки. Снимка `previous` может не быть
    /// (отмена из очереди или «Продолжить запись» в прошлой сборке) — тогда блок собирает `MeetingCancel.restorePatch`.
    public static func previousTranscriptAvailable(_ folder: URL) -> Bool {
        guard let summary = MeetingFolder.summary(folder), summary.cancelled else { return false }
        return FileManager.default.fileExists(atPath: folder.appendingPathComponent(MeetingFolder.transcriptName).path)
    }

    /// `wavDuration` — длительность дорожки по заголовку WAV (в приложении `WAVInfo.duration`).
    public static func scan(root: URL, wavDuration: (URL) -> Double?) -> [Entry] {
        let fm = FileManager.default
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        guard let folders = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey],
                                                         options: .skipsHiddenFiles) else { return [] }
        var entries: [Entry] = []
        for folder in folders where (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
            let started = formatter.date(from: folder.lastPathComponent) ?? MeetingFolder.folderDate(folder.lastPathComponent)
                ?? (try? folder.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? Date()
            let mic = folder.appendingPathComponent("mic.wav")
            let manifest = MeetingFolder.summary(folder)
            // Отменённый повтор оставляет прежний transcript.md: встреча всё равно «отменена», пока её не вернули.
            let cancelled = manifest?.cancelled == true
            let done = fm.fileExists(atPath: folder.appendingPathComponent("transcript.md").path) && !cancelled
            // Звук мог уйти в Корзину после сводки — тогда длительность из манифеста, а не «1 мин».
            // Импортированная запись — одна системная дорожка (`MeetingImport`).
            let duration = wavDuration(mic) ?? wavDuration(folder.appendingPathComponent(MeetingImport.track))
                ?? manifest?.durationSeconds ?? 0
            let memory = !done && manifest?.transcript == "failed" && manifest?.transcriptCode == EngineErrorText.diarizationMemory
            var entry = Entry(id: folder.lastPathComponent, folder: folder, startedAt: started, duration: duration,
                              done: done, manifestTitle: manifest?.title, speakers: manifest?.speakerCount ?? 0,
                              memoryFailure: memory,
                              diarizationUnavailable: done && manifest?.diarizationUnavailable == true,
                              diarizationFailed: done && manifest?.diarizationFailed == true)
            entry.cancelled = cancelled
            entry.hasPreviousTranscript = cancelled
                && fm.fileExists(atPath: folder.appendingPathComponent(MeetingFolder.transcriptName).path)
            entries.append(entry)
        }
        return entries
    }
}

/// `transcript.json` движка: `{turns: [...]}` (или старые `segments`, `lines`) либо массив; поля speaker/start/text.
public enum MeetingTranscriptFile {
    public struct Line: Equatable, Sendable {
        public var speaker: String
        public var start: Double
        public var text: String
        public init(speaker: String, start: Double, text: String) { self.speaker = speaker; self.start = start; self.text = text }
    }

    /// Говорящий строки-пометки (M1).
    public static let markSpeaker = "📌"

    public static func lines(json url: URL) -> [Line] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return lines(data: data)
    }

    public static func lines(data: Data) -> [Line] {
        guard let value = try? JSONSerialization.jsonObject(with: data) else { return [] }
        let segments: [[String: Any]]
        var rawMarks: [[String: Any]] = []
        if let dict = value as? [String: Any] {
            // Движок пишет реплики в `turns` (meeting.py); `segments`/`lines` — старые варианты.
            segments = (dict["turns"] as? [[String: Any]]) ?? (dict["segments"] as? [[String: Any]])
                ?? (dict["lines"] as? [[String: Any]]) ?? []
            rawMarks = dict["marks"] as? [[String: Any]] ?? []
        } else {
            segments = value as? [[String: Any]] ?? []
        }
        func seconds(_ value: Any?) -> Double { (value as? Double) ?? (value as? NSNumber)?.doubleValue ?? 0 }
        var lines: [Line] = segments.compactMap { seg in
            guard let text = seg["text"] as? String else { return nil }
            return Line(speaker: seg["speaker"] as? String ?? "", start: seconds(seg["start"]), text: text)
        }
        // Пометки (M1) — строкой «📌» перед первой репликой, которая начинается не раньше пометки.
        let marks = rawMarks.compactMap { m -> (Double, String)? in
            guard let text = m["text"] as? String, !text.isEmpty else { return nil }
            return (seconds(m["at"]), text)
        }.sorted { $0.0 < $1.0 }
        for (at, text) in marks {
            let index = lines.firstIndex { $0.speaker != markSpeaker && $0.start >= at } ?? lines.count
            lines.insert(Line(speaker: markSpeaker, start: at, text: text), at: index)
        }
        return lines
    }
}
