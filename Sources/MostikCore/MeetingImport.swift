import Foundation
import UniformTypeIdentifiers

/// Импорт готовой записи во «Встречи»: аудио или видео с диска становится встречей с одной
/// дорожкой `system.wav` (все голоса — собеседники, их разделяет модель голосов), дальше —
/// обычная очередь расшифровки. Звук готовится во временной папке `.importing-…` (точка —
/// список встреч её не видит) и переносится на место целиком, когда манифест уже записан:
/// прерванный импорт не оставляет полувстреч.
public enum MeetingImport {
    public static let tempPrefix = ".importing-"
    /// Видео: сохраняется только звуковая дорожка, исходный файл не меняется.
    public static let track = "system.wav"

    /// Подходит ли файл: звук или видео по типу; папки и прочее — нет.
    public static func isCandidate(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else { return false }
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return false }
        return type.conforms(to: .audio) || type.conforms(to: .audiovisualContent)
    }

    /// Название встречи — имя файла без расширения; подчёркивания — пробелами.
    public static func title(for file: URL) -> String {
        let stem = file.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "_", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stem.isEmpty ? file.lastPathComponent : stem
    }

    /// Когда записано: раннее из даты создания и изменения (копия файла получает новую дату создания,
    /// а изменение остаётся от записи). Нет ни одной — сейчас.
    public static func recordedAt(created: Date?, modified: Date?, now: Date = Date()) -> Date {
        [created, modified].compactMap { $0 }.min() ?? now
    }

    /// Имя папки встречи по времени записи; занято — с суффиксом `-2`, `-3`… (так понимает `MeetingFolder.folderDate`).
    public static func folderName(started: Date, existing: Set<String>) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        let stem = f.string(from: started)
        guard existing.contains(stem) else { return stem }
        var n = 2
        while existing.contains("\(stem)-\(n)") { n += 1 }
        return "\(stem)-\(n)"
    }

    /// Ключи манифеста импортированной встречи: одна дорожка, расшифровка ждёт очереди.
    /// Название — `default`: тема из сводки, если она будет, заменит имя файла; имя остаётся в `source.file`.
    public static func manifestPatch(title: String, file: String, started: Date, duration: Double) -> [String: Any] {
        [
            "title": title,
            "title_source": "default",
            "started": MeetingFolder.iso(started),
            "ended": MeetingFolder.iso(started.addingTimeInterval(duration)),
            "duration_seconds": (duration * 10).rounded() / 10,
            "source": ["kind": "import", "file": file],
            "recording": ["status": "complete", "restarts": 0,
                          "segments": [["track": "system", "file": track, "offset_seconds": 0]]],
            "transcript": ["status": "pending", "attempts": 0, "error": NSNull()],
        ]
    }

    /// Понятная причина отказа по ошибке AVFoundation.
    public enum Failure: Error, Equatable, Sendable {
        case noAudio
        case unsupported(ext: String)
        case unreadable
        case tooShort
        case notWritten

        public var text: String {
            switch self {
            case .noAudio: return UIText.pick("В файле нет звука", "The file has no audio")
            case let .unsupported(ext):
                let name = ext.isEmpty ? UIText.pick("этот формат", "this format") : ".\(ext)"
                return UIText.pick("macOS не открывает \(name) — сохраните запись в M4A, MP3 или WAV",
                                   "macOS can’t open \(name) — save the recording as M4A, MP3 or WAV")
            case .unreadable: return UIText.pick("Файл не читается", "The file can’t be read")
            case .tooShort: return UIText.pick("Запись короче секунды", "The recording is under a second long")
            case .notWritten:
                return UIText.pick("Не удалось записать звук на диск — проверьте свободное место",
                                   "Couldn’t write the audio to disk — check free space")
            }
        }
    }
}
