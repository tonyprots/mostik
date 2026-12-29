import Foundation

/// Протокол движка (ARCH-3, ARCH-8): номер версии и снимок настроек для `hello`.
/// Описание — `docs/engine-protocol.md`; та же версия в движке — `engine_protocol.PROTOCOL_VERSION`.
public enum EngineProtocol {
    /// Растёт, когда меняется смысл существующей команды или события. Новые необязательные поля
    /// и новые команды версию не меняют.
    public static let version = 2

    /// Поля `hello`. `settingsOnly` — первая строка после запуска процесса: движок применяет снимок
    /// и отвечает сразу, без опроса бэкендов причёсывания.
    public static func helloFields(polishCLI: String?, settings: EngineSettingsSnapshot?,
                                   settingsOnly: Bool = false) -> [String: JSONValue] {
        var fields: [String: JSONValue] = ["protocol": .number(Double(version))]
        if let polishCLI { fields["polish_cli"] = .string(polishCLI) }
        if let settings { fields["settings"] = .object(settings.fields) }
        if settingsOnly { fields["settings_only"] = .bool(true) }
        return fields
    }

    /// Предупреждение для журнала, если движок говорит на другой версии протокола; иначе nil.
    /// Несовпадение — не авария: обе стороны работают с тем, что понимают.
    public static func mismatchWarning(_ reply: [String: JSONValue]) -> String? {
        guard let value = reply["protocol"] else { return "engine sent no protocol version (older engine)" }
        guard let engine = value.doubleValue, engine == engine.rounded() else {
            return "engine protocol version is not an integer"
        }
        let number = SafeInt.clamp(engine)
        return number == version ? nil : "protocol mismatch: app \(version), engine \(number)"
    }
}

/// Снимок настроек движка (ARCH-3): голосовая память, скрытые термины, питание, CLI причёсывания.
/// Уходит в первом `hello` каждого процесса движка, поэтому встреча из очереди после перезапуска
/// не начинается без них. Живые изменения по-прежнему идут отдельными командами — и обновляют снимок.
public struct EngineSettingsSnapshot: Equatable, Sendable {
    public private(set) var fields: [String: JSONValue]

    public init(fields: [String: JSONValue] = [:]) { self.fields = fields }

    /// Из Настроек: голосовая память только с согласием (как `voices_config`), скрытые термины, CLI.
    public init(settings: MostikSettings) {
        self.init()
        seed(from: settings)
    }

    /// Обновить то, что берётся из Настроек; питание (его шлёт монитор питания) не трогать.
    public mutating func seed(from settings: MostikSettings) {
        fields["voice_memory"] = .bool(settings.voiceMemory && settings.voiceMemoryConsent)
        fields["owner_voice"] = .bool(settings.ownerVoiceprint)
        fields["developer_terms"] = .bool(settings.developerTerms)
        fields["hidden_terms"] = .array(settings.hiddenTerms.map { .string($0) })
        fields["polish_cli"] = .string(settings.polish.cli.rawValue)
    }

    /// Живая команда движку — та же настройка в снимке, чтобы следующий процесс получил её сразу.
    public mutating func record(_ cmd: String, fields command: [String: JSONValue]) {
        switch cmd {
        case "voices_config":
            if let enabled = command["enabled"]?.boolValue { fields["voice_memory"] = .bool(enabled) }
        case "owner_voice_config":
            if let enabled = command["enabled"]?.boolValue { fields["owner_voice"] = .bool(enabled) }
        case "developer_terms_config":
            if let enabled = command["enabled"]?.boolValue { fields["developer_terms"] = .bool(enabled) }
        case "hidden_terms":
            if case .array(let terms)? = command["terms"] { fields["hidden_terms"] = .array(terms) }
        case "power":
            fields["power"] = .object(command)
        case "hello":
            if let cli = command["polish_cli"]?.stringValue { fields["polish_cli"] = .string(cli) }
        default:
            break
        }
    }

    public var hasPower: Bool { fields["power"] != nil }

    public mutating func setPower(_ power: [String: JSONValue]) { fields["power"] = .object(power) }
}
