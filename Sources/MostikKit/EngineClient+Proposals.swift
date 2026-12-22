import Foundation
import MostikCore

/// Лента предложений (G3+): команда движка `proposals`. Решение принимает только приложение.
extension EngineClient {
    /// Ждущие предложения (или все: `status: "all"`).
    public func proposals(status: String = "pending", meeting: String? = nil) async throws -> [AgentProposal] {
        var fields: [String: JSONValue] = ["op": .string("list"), "status": .string(status)]
        if let meeting { fields["meeting"] = .string(meeting) }
        let reply = try await request("proposals", fields: fields, timeout: 30)
        return AgentProposal.list(reply["items"])
    }

    /// «Принять», шаг первый: движок под замком проверяет срок и помечает запись `accepting`.
    /// Устаревшее или уже решённое — ошибка движка (`conflict`), выполнять действие нельзя.
    public func claimProposal(_ id: String) async throws {
        _ = try await request("proposals", fields: ["op": .string("claim"), "proposal": .string(id)], timeout: 30)
    }

    /// Принятое не выполнилось — запись снова ждёт в ленте, причина в `detail`.
    public func releaseProposal(_ id: String, detail: String? = nil) async throws {
        var fields: [String: JSONValue] = ["op": .string("release"), "proposal": .string(id)]
        if let detail { fields["detail"] = .string(detail) }
        _ = try await request("proposals", fields: fields, timeout: 30)
    }

    /// Решение человека: `accepted` (после `claimProposal` и выполнения), `rejected` или `failed`.
    public func decideProposal(_ id: String, decision: String, detail: String? = nil) async throws {
        var fields: [String: JSONValue] = ["op": .string("decide"), "proposal": .string(id),
                                           "decision": .string(decision)]
        if let detail { fields["detail"] = .string(detail) }
        _ = try await request("proposals", fields: fields, timeout: 30)
    }

    /// Свои предложения Мостика по готовой встрече: задачи, термины, имена.
    public func scanProposals(meeting: String) async throws {
        _ = try await request("proposals", fields: ["op": .string("scan"), "meeting": .string(meeting)], timeout: 60)
    }

    /// Бриф перед событием календаря — в ленту; `true` — добавлен впервые.
    public func briefProposal(event: CalendarEvent, russian: Bool) async throws -> Bool {
        let iso = ISO8601DateFormatter()
        let reply = try await request("proposals", fields: [
            "op": .string("brief"),
            "language": .string(russian ? "ru" : "en"),
            "event": .object([
                "id": .string(event.id),
                "title": .string(event.title),
                "start": .string(iso.string(from: event.start)),
                "end": .string(iso.string(from: event.end)),
                "attendees": .array(event.attendees.map { .string($0) }),
            ]),
        ], timeout: 60)
        return reply["added"]?.boolValue ?? false
    }
}
