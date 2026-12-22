import Foundation
import MostikCore

/// ARCH-2: движок — единственный писатель `manifest.json`. Патч уже лежит в журнале папки
/// (`ManifestOutbox`); команда `manifest_patch` просит движок разобрать журнал сейчас.
/// Описание — `docs/engine-protocol.md`, «Манифест встречи».
extension EngineClient {
    /// Отдать строку журнала движку. Ответ — манифест после разбора; ошибка не страшна: строка ждёт
    /// на диске и разберётся при следующей команде этой папки или при старте движка (`meetings_migrate`).
    @discardableResult
    public func manifestPatch(folder: URL, entry: ManifestOutbox.Entry) async throws -> [String: JSONValue] {
        try await request("manifest_patch", fields: Self.manifestPatchFields(folder: folder, entry: entry), timeout: 15)
    }

    /// Поля команды из строки журнала: `out_dir`, `patch_id`, `patch`, `replace`.
    public static func manifestPatchFields(folder: URL, entry: ManifestOutbox.Entry) -> [String: JSONValue] {
        var fields: [String: JSONValue] = ["out_dir": .string(folder.path), "patch_id": .string(entry.id)]
        if let line = try? JSONDecoder().decode([String: JSONValue].self, from: entry.line) {
            fields["patch"] = line["patch"] ?? .object([:])
            fields["replace"] = line["replace"] ?? .array([])
        }
        return fields
    }

    /// Причина отложенного патча для app.log: код ошибки движка и признаки, без сырого сообщения.
    public static func manifestPatchLogReason(_ error: Error) -> String {
        if case EngineError.engine(let code, let message) = error {
            return "\(LogLine.clean(code, limit: 40)): \(LogLine.diagnostic(message))"
        }
        if let engine = error as? EngineError {
            switch engine {
            case .notRunning: return "notRunning"
            case .crashed: return "crashed"
            case .timeout: return "timeout"
            case .launch(let why): return "launch: \(LogLine.diagnostic(why))"
            case .engine: break
            }
        }
        return "\(type(of: error)): \(LogLine.diagnostic(error.localizedDescription))"
    }

    /// Подключить журнал манифеста к движку: каждый патч приложения уходит командой `manifest_patch`
    /// текущему клиенту (`current` — его берут в момент отправки: при перезапуске клиент меняется).
    public static func installManifestWriter(current: @escaping @MainActor () -> EngineClient?,
                                             log: @escaping @Sendable (String) -> Void) {
        ManifestOutbox.sender = { folder, entry in
            Task { @MainActor in
                guard let engine = current() else { return }
                do { try await engine.manifestPatch(folder: folder, entry: entry) }
                catch EngineError.engine(let code, let message) where ManifestOutbox.isUnknownCommand(code: code, message: message) {
                    // Движок протокола 1: журнал он не разберёт — приложение переносит строки в манифест само.
                    // Замок манифеста ждётся до двух секунд — не на главном потоке.
                    let done = await Task.detached { ManifestOutbox.legacyFlush(folder) }.value
                    log("manifest_patch unsupported by engine (protocol 1); legacy write \(done ? "done" : "deferred")")
                } catch { log("manifest_patch deferred: \(Self.manifestPatchLogReason(error))") }
            }
        }
    }
}
