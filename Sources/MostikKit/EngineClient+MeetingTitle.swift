import Foundation
import MostikCore

/// Название встречи после правки в окне встречи — `docs/meeting-folder.md`, `title_source`.
extension EngineClient {
    /// Приложение уже записало название или событие в манифест: движок переписывает `meeting.md`
    /// и название в `transcript.json` (по нему поиск и «Спросить» показывают встречу).
    @discardableResult
    public func meetingRetitled(folder: URL) async throws -> [String: JSONValue] {
        try await request("meeting_retitled", fields: ["folder": .string(folder.path)], timeout: 20)
    }
}
