import Foundation

/// Реестр селекторов окон ВКС (VKS-3): подписи контейнеров субтитров, маркеры плиток Zoom, DOM-классы
/// Meet, Teams и Slack — данные, а не код. Клиенты меняют интерфейс с выкладками и по языку
/// интерфейса, поэтому строки лежат в `Resources/call-selectors.json` с номером схемы и версией
/// данных, по клиентам и языкам (`docs/call-selectors.md`). Файл едет в бандле
/// (`Contents/Resources/call-selectors.json`, `scripts/bundle.sh`); его нет или он не прошёл
/// проверку — работает встроенная копия того же файла (`CallSelectors.builtInJSON`), и поведение
/// не меняется.
///
/// Языки не выбираются по интерфейсу клиента — Mostik его не знает: значения всех языков
/// объединяются (английский первым), как раньше в коде. Пустой язык — строки не сняты.
public struct CallSelectors: Equatable, Sendable {
    /// Номер схемы файла, который понимает этот код. Другой номер — файл не принимается.
    public static let schemaVersion = 1
    public static let resourceName = "call-selectors"

    /// Откуда взят реестр: файл бандла, встроенная копия или файл по явному пути (тесты, проверки).
    public enum Origin: String, Sendable {
        case bundle
        case builtIn = "built_in"
        case file
    }

    /// Клиенты, чьи селекторы читает код. Ключи в файле — `rawValue`.
    public enum Client: String, CaseIterable, Sendable {
        case zoom, meet
        case telemostWeb = "telemost-web"
        case teams, slack
    }

    /// Насколько строкам языка можно верить: сняты с живого дерева или чужого проверенного кода,
    /// догадка по переводу, пусто (строки не сняты).
    public enum Status: String, CaseIterable, Sendable {
        case verified, unverified, empty
    }

    /// Поле реестра, которое читает код.
    public struct Key: Hashable, Sendable, CustomStringConvertible {
        public let client: Client
        public let name: String
        /// Сравнивается со строкой в нижнем регистре — и в файле должно быть в нижнем.
        public let lowercase: Bool
        /// Значения — один набор «все сразу» (у узла должны быть все классы), а не список «любой из».
        /// Такое поле живёт только в `selectors`: объединение по языкам дописало бы классы в набор,
        /// и совпадений не стало бы вовсе. Сменился класс — его заменяют, а не дописывают.
        public let allOf: Bool
        public init(_ client: Client, _ name: String, lowercase: Bool = false, allOf: Bool = false) {
            self.client = client; self.name = name; self.lowercase = lowercase; self.allOf = allOf
        }
        public var description: String { "\(client.rawValue).\(name)" }
    }

    public struct Locale: Equatable, Sendable {
        public var status: Status
        public var source: String?
        public var note: String?
        public var fields: [String: [String]]
    }

    public struct Entry: Equatable, Sendable {
        public var note: String?
        /// Не зависящие от языка значения: DOM-классы и префиксы.
        public var selectors: [String: [String]]
        public var locales: [String: Locale]
    }

    public var version: String
    public var origin: Origin
    public var clients: [Client: Entry]

    /// Значения поля: сначала независимые от языка, затем английские, затем остальные языки по алфавиту.
    /// Повторы убраны, порядок сохранён.
    public func values(_ key: Key) -> [String] {
        guard let entry = clients[key.client] else { return [] }
        var result: [String] = []
        var seen = Set<String>()
        let languages = entry.locales.keys.sorted { lhs, rhs in
            lhs == "en" ? rhs != "en" : (rhs == "en" ? false : lhs < rhs)
        }
        for value in (entry.selectors[key.name] ?? []) + languages.flatMap({ entry.locales[$0]?.fields[key.name] ?? [] })
        where seen.insert(value).inserted {
            result.append(value)
        }
        return result
    }

    /// Какие языки дали значения клиенту — для канарейки в манифесте.
    public func locales(_ client: Client) -> [String] {
        (clients[client]?.locales ?? [:]).filter { !$0.value.fields.values.allSatisfy(\.isEmpty) }.keys.sorted()
    }

    // MARK: поля, которые читает код

    public static let zoomCaptionsContainer = Key(.zoom, "captions_container")
    public static let zoomMuteMe = Key(.zoom, "mute_me", lowercase: true)
    public static let zoomUnmuteMe = Key(.zoom, "unmute_me", lowercase: true)
    public static let zoomActive = Key(.zoom, "active", lowercase: true)
    public static let zoomAudio = Key(.zoom, "audio", lowercase: true)
    public static let zoomMuted = Key(.zoom, "muted", lowercase: true)
    public static let zoomUnmuted = Key(.zoom, "unmuted", lowercase: true)
    public static let zoomSelf = Key(.zoom, "self", lowercase: true)
    public static let zoomRole = Key(.zoom, "role", lowercase: true)
    public static let meetTile = Key(.meet, "tile_class")
    public static let meetNameSlot = Key(.meet, "name_slot_classes", allOf: true)
    public static let meetSignal = Key(.meet, "signal_classes")
    public static let meetSpeaking = Key(.meet, "speaking_classes")
    public static let meetSelf = Key(.meet, "self", lowercase: true)
    public static let meetPeopleList = Key(.meet, "people_list", lowercase: true)
    public static let meetCaptionsContainer = Key(.meet, "captions_container")
    public static let telemostSpeakingPrefix = Key(.telemostWeb, "speaking_class_prefix")
    public static let teamsCaptions = Key(.teams, "captions_class")
    public static let teamsTile = Key(.teams, "tile_class")
    public static let teamsNameSlot = Key(.teams, "name_slot_class")
    public static let teamsSpeaking = Key(.teams, "speaking_class")
    public static let teamsSelf = Key(.teams, "self_class")
    public static let teamsGuest = Key(.teams, "guest", lowercase: true)
    public static let slackCaptions = Key(.slack, "captions_class")

    /// Все поля, которые читает код: у каждого должно быть хотя бы одно значение.
    public static let keys: [Key] = [
        zoomCaptionsContainer, zoomMuteMe, zoomUnmuteMe, zoomActive, zoomAudio, zoomMuted, zoomUnmuted,
        zoomSelf, zoomRole, meetTile, meetNameSlot, meetSignal, meetSpeaking, meetSelf, meetPeopleList,
        meetCaptionsContainer, telemostSpeakingPrefix, teamsCaptions, teamsTile, teamsNameSlot,
        teamsSpeaking, teamsSelf, teamsGuest, slackCaptions,
    ]

    // MARK: загрузка

    /// Реестр этого запуска: файл бандла, а если его нет или он не прошёл проверку — встроенная копия.
    /// Читается один раз: селекторы нужны в горячем цикле наблюдателя.
    public static var current: CallSelectors { loaded.registry }

    /// Почему файл бандла не взят (пусто — взят или его нет). Для журнала и «Проверки».
    public static var bundleProblems: [String] { loaded.problems }

    private static let loaded = loadCurrent()

    static func loadCurrent(bundle: Bundle = .main) -> (registry: CallSelectors, problems: [String]) {
        guard let url = bundle.url(forResource: resourceName, withExtension: "json") else { return (builtIn, []) }
        switch load(url, origin: .bundle) {
        case .success(let registry): return (registry, [])
        case .failure(let problems):
            NSLog("Mostik: call-selectors.json rejected, using built-in copy: %@", problems.messages.joined(separator: "; "))
            return (builtIn, problems.messages)
        }
    }

    /// Встроенная копия: тот же файл, что в `Resources/call-selectors.json` (тест сверяет).
    public static let builtIn: CallSelectors = {
        switch decode(Data(builtInJSON.utf8), origin: .builtIn) {
        case .success(let registry): return registry
        case .failure(let problems): preconditionFailure("built-in call selectors invalid: \(problems.messages)")
        }
    }()

    public struct Problems: Error, Equatable {
        public var messages: [String]
        public init(messages: [String]) { self.messages = messages }
    }

    public static func load(_ url: URL, origin: Origin = .file) -> Result<CallSelectors, Problems> {
        guard let data = try? Data(contentsOf: url) else { return .failure(Problems(messages: ["unreadable: \(url.lastPathComponent)"])) }
        return decode(data, origin: origin)
    }

    /// Разбор и проверка. Строго: неизвестное поле у известного клиента — ошибка (опечатка в файле
    /// иначе молча выключила бы селектор). Неизвестный клиент пропускается: новые данные для
    /// клиента, которого этот код ещё не читает, старой версии не мешают.
    public static func decode(_ data: Data, origin: Origin) -> Result<CallSelectors, Problems> {
        var problems: [String] = []
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .failure(Problems(messages: ["not a JSON object"]))
        }
        guard let number = root["schema_version"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let schema = root["schema_version"] as? Int else {
            return .failure(Problems(messages: ["schema_version missing"]))
        }
        guard schema == schemaVersion else {
            return .failure(Problems(messages: ["schema_version \(schema) unsupported (expected \(schemaVersion))"]))
        }
        guard let version = root["version"] as? String, !version.trimmingCharacters(in: .whitespaces).isEmpty else {
            return .failure(Problems(messages: ["version missing"]))
        }
        guard let rawClients = root["clients"] as? [String: Any] else {
            return .failure(Problems(messages: ["clients missing"]))
        }
        let known = Dictionary(grouping: keys, by: \.client).mapValues { Dictionary(uniqueKeysWithValues: $0.map { ($0.name, $0) }) }
        var clients: [Client: Entry] = [:]
        for (name, raw) in rawClients {
            guard let client = Client(rawValue: name) else { continue }
            guard let object = raw as? [String: Any] else { problems.append("\(name): not an object"); continue }
            let fieldsOf = known[client] ?? [:]
            func strings(_ value: Any?, _ path: String, locale: Bool = false) -> [String: [String]] {
                guard let value else { return [:] }
                guard let dict = value as? [String: Any] else { problems.append("\(path): not an object"); return [:] }
                var out: [String: [String]] = [:]
                for (field, list) in dict {
                    guard let key = fieldsOf[field] else { problems.append("\(path).\(field): unknown field"); continue }
                    if key.allOf, locale { problems.append("\(path).\(field): all-of field, allowed only in selectors"); continue }
                    guard let items = list as? [Any], items.allSatisfy({ $0 is String }) else {
                        problems.append("\(path).\(field): not a list of strings"); continue
                    }
                    let texts = items.compactMap { $0 as? String }
                    for text in texts {
                        if text.trimmingCharacters(in: .whitespacesAndNewlines) != text || text.isEmpty {
                            problems.append("\(path).\(field): empty or padded value \"\(text)\"")
                        }
                        if key.lowercase, text != text.lowercased() {
                            problems.append("\(path).\(field): must be lowercase \"\(text)\"")
                        }
                    }
                    out[field] = texts
                }
                return out
            }
            let selectors = strings(object["selectors"], "\(name).selectors")
            var locales: [String: Locale] = [:]
            if let rawLocales = object["locales"] {
                guard let dict = rawLocales as? [String: Any] else { problems.append("\(name).locales: not an object"); continue }
                for (language, rawLocale) in dict {
                    let path = "\(name).locales.\(language)"
                    guard language.count >= 2, language.allSatisfy({ $0.isASCII && ($0.isLowercase || $0 == "-") }) else {
                        problems.append("\(path): bad language code"); continue
                    }
                    guard let locale = rawLocale as? [String: Any] else { problems.append("\(path): not an object"); continue }
                    guard let statusText = locale["status"] as? String, let status = Status(rawValue: statusText) else {
                        problems.append("\(path).status: expected one of \(Status.allCases.map(\.rawValue))"); continue
                    }
                    let fields = strings(locale["fields"], "\(path).fields", locale: true)
                    let filled = fields.values.contains { !$0.isEmpty }
                    if status == .empty, filled { problems.append("\(path): status empty, but fields have values") }
                    if status != .empty, !filled { problems.append("\(path): no values, status must be empty") }
                    locales[language] = Locale(status: status, source: locale["source"] as? String,
                                               note: locale["note"] as? String, fields: fields)
                }
            }
            clients[client] = Entry(note: object["note"] as? String, selectors: selectors, locales: locales)
        }
        let registry = CallSelectors(version: version, origin: origin, clients: clients)
        for key in keys where registry.values(key).isEmpty {
            problems.append("\(key): no values")
        }
        guard problems.isEmpty else { return .failure(Problems(messages: problems.sorted())) }
        return .success(registry)
    }

    /// Ссылка на набор селекторов для манифеста: версия данных, схема, откуда взят.
    public var manifestValue: [String: Any] {
        ["version": version, "schema_version": Self.schemaVersion, "origin": origin.rawValue]
    }
}
