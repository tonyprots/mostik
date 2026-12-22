import Foundation
import MostikCore

/// Папка встречи (M10): миграция старых встреч и перегенерация `meeting.md` — `docs/meeting-folder.md`.
extension EngineClient {
    /// Старым папкам — `manifest.json` и `meeting.md`; файлы не переписываются. Ответ: scanned, migrated, errors.
    @discardableResult
    public func meetingsMigrate(root: URL? = nil) async throws -> [String: JSONValue] {
        var fields: [String: JSONValue] = [:]
        if let root { fields["root"] = .string(root.path) }
        return try await request("meetings_migrate", fields: fields, timeout: 120)
    }

    /// ARCH-4: отменить расшифровку встречи по папке — идущую или ждущую в очереди движка.
    /// Ответ — `running`, `queued` или `none` (движок о ней не знает). Сама встреча завершится
    /// событием `error` с кодом `cancelled` и id своей команды `meeting`.
    public func meetingCancel(outDir: URL) async throws -> String? {
        let reply = try await request("meeting_cancel", fields: ["out_dir": .string(outDir.path)], timeout: 10, hold: false)
        return reply["cancelled"]?.stringValue
    }
}
