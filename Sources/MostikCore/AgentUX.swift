import CryptoKit
import Foundation

// Агент и подсказки для человека без терминала (решения Антона 2026-12-21):
// поле «Спросить», лента предложений после встречи и перед ней, предложения агента по MCP.
// Здесь только правила и разбор ответов движка; окно — MostikUI, проводка — Mostik/ProposalsController.

// MARK: - Вопрос: какая модель отвечает

/// Кто отвечает на вопрос в поле «Спросить».
public enum AskRoute: Equatable, Sendable {
    /// Локальная модель на этом Mac — по умолчанию.
    case local
    /// Облачный ИИ встреч: только если включён «Облачный ИИ для вопросов» и действует облачное согласие встреч.
    case cloud(PolishBackend)
    /// Модели нет: поиск и найденные реплики без ответа модели.
    case searchOnly
}

public enum AskPolicy {
    /// Правило выбора: облако — только по двум отметкам пользователя (`askCloud` и облачное согласие
    /// встреч, данное из-за чужих голосов) и не для встречи «Только на этом Mac»; иначе локальная
    /// модель, если скачана; иначе только поиск. Выключенный переключатель «Заметки и сводка
    /// встреч» локальному ответу не мешает: вопрос задаёт сам человек, и с Mac ничего не уходит.
    public static func route(_ settings: MostikSettings, localModel: Bool, sensitive: Bool = false) -> AskRoute {
        let backend = settings.meetingEffectiveBackend
        if settings.agentContext.askCloud, !sensitive, backend.isCloud, MeetingCloudPolicy.cloudAllowed(settings) {
            return .cloud(backend)
        }
        return localModel ? .local : .searchOnly
    }

    /// Поля команды `meeting_lookup` для этого маршрута. Облачный — с `consent` и `cloud_ask`,
    /// которые движок проверяет второй раз (`ask.archive_backend`, `privacy.refusal`).
    public static func fields(_ route: AskRoute) -> [String: JSONValue] {
        switch route {
        case .local: return ["backend": .string(PolishBackend.mlx.rawValue), "consent": .bool(true)]
        case .cloud(let backend):
            return ["backend": .string(backend.rawValue), "consent": .bool(true), "cloud_ask": .bool(true)]
        case .searchOnly: return ["backend": .string(PolishBackend.off.rawValue)]
        }
    }

    /// Одна строка под полем: кто ответит и что уйдёт.
    public static func caption(_ route: AskRoute, russian: Bool = UIText.isRussian) -> String {
        switch route {
        case .local:
            return russian ? "Отвечает модель на этом Mac. Ответ — со ссылками на реплики."
                           : "The model on this Mac answers, with links to the passages."
        case .cloud:
            return russian ? "Вопрос и найденные реплики получит облачный ИИ встреч; встречи «Только на этом Mac» не уходят."
                           : "Your question and the matching passages go to your cloud meeting AI; this-Mac-only meetings never do."
        case .searchOnly:
            return russian ? "Модели нет — покажу найденные реплики. Локальную модель можно скачать в Настройках."
                           : "No model, so you get matching passages. You can download the local model in Settings."
        }
    }
}

// MARK: - Подсказки: когда можно показывать

public enum QuietHintPolicy {
    /// Плашка о предложении — только при включённых предложениях и в рабочие часы.
    public static func allowed(_ settings: AgentContextSettings, now: Date, calendar: Calendar = .current) -> Bool {
        settings.hints && inHours(settings, now: now, calendar: calendar)
    }

    /// Рабочие часы и выходные — по той же настройке, что у подсказки агенту. Справке перед встречей
    /// (`archive.brief`) нужны только они: у неё свой выключатель.
    public static func inHours(_ settings: AgentContextSettings, now: Date, calendar: Calendar = .current) -> Bool {
        let weekday = calendar.component(.weekday, from: now)
        if (weekday == 1 || weekday == 7), !settings.weekends { return false }
        let start = settings.workStart, end = settings.workEnd
        if start == end { return true }
        let hour = calendar.component(.hour, from: now)
        return start < end ? (hour >= start && hour < end) : (hour >= start || hour < end)
    }
}

// MARK: - Предложения

/// Одна запись ленты предложений (`proposals/queue.json`, движок `proposals.py`).
public struct AgentProposal: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable, CaseIterable {
        case closeAction = "close_action", actionFound = "action_found", glossaryTerm = "glossary_term"
        case speakerName = "speaker_name", recording, brief
    }

    public enum Source: String, Sendable { case agent, mostik }

    public var id: String
    public var kind: Kind
    public var source: Source
    public var status: String
    public var created: Date?
    public var meeting: String?
    /// Текст от агента — данные, только для показа.
    public var reason: String?
    public var author: String?
    public var payload: [String: JSONValue]

    public init(id: String, kind: Kind, source: Source, status: String = "pending", created: Date? = nil,
                meeting: String? = nil, reason: String? = nil, author: String? = nil, payload: [String: JSONValue] = [:]) {
        self.id = id; self.kind = kind; self.source = source; self.status = status; self.created = created
        self.meeting = meeting; self.reason = reason; self.author = author; self.payload = payload
    }

    public init?(json: JSONValue) {
        guard case .object(let row) = json, let id = row["id"]?.stringValue, !id.isEmpty,
              let kind = row["kind"]?.stringValue.flatMap(Kind.init(rawValue:)),
              let source = row["source"]?.stringValue.flatMap(Source.init(rawValue:)) else { return nil }
        var payload: [String: JSONValue] = [:]
        if case .object(let fields)? = row["payload"] { payload = fields }
        self.init(id: id, kind: kind, source: source, status: row["status"]?.stringValue ?? "pending",
                  created: row["created"]?.stringValue.flatMap(AgentProposal.parseDate),
                  meeting: row["meeting"]?.stringValue, reason: row["reason"]?.stringValue,
                  author: row["author"]?.stringValue, payload: payload)
    }

    public static func list(_ value: JSONValue?) -> [AgentProposal] {
        guard case .array(let items)? = value else { return [] }
        return items.compactMap(AgentProposal.init(json:))
    }

    public static func parseDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    public func string(_ key: String) -> String? {
        guard let value = payload[key]?.stringValue, !value.isEmpty else { return nil }
        return value
    }

    /// Решения ещё нет: ждёт (`pending`) или приложение как раз выполняет принятое (`accepting`).
    public var isPending: Bool { status == "pending" || status == "accepting" }

    /// Сколько живёт ждущая запись — те же сроки, что у движка (`proposals.py`): запись — 10 минут,
    /// справка — 3 часа, предложение агента — неделя; свои предложения Мостика не устаревают.
    public var lifetime: TimeInterval? {
        switch kind {
        case .recording: return 10 * 60
        case .brief: return 3 * 3600
        default: return source == .agent ? 7 * 86_400 : nil
        }
    }

    /// Срок вышел, даже если движок ещё не отметил `expired` (файл очереди давно не перечитывался).
    public func isExpired(now: Date) -> Bool {
        guard let lifetime, let created else { return false }
        return now.timeIntervalSince(created) > lifetime
    }

    /// Заголовок строки ленты.
    public func title(russian: Bool = UIText.isRussian) -> String {
        switch kind {
        case .closeAction:
            return russian ? "Закрыть задачу: \(string("task") ?? "")" : "Close task: \(string("task") ?? "")"
        case .actionFound:
            return russian ? "Задача: \(string("task") ?? "")" : "Task: \(string("task") ?? "")"
        case .glossaryTerm:
            let term = string("canonical") ?? ""
            if let heard = string("heard") {
                return russian ? "В словарь: «\(heard)» → \(term)" : "To the glossary: “\(heard)” → \(term)"
            }
            return russian ? "В словарь: \(term)" : "To the glossary: \(term)"
        case .speakerName:
            return russian ? "\(string("label") ?? "") — это \(string("name") ?? "")?"
                           : "Is \(string("label") ?? "") \(string("name") ?? "")?"
        case .recording:
            let start = string("action") == "start"
            return russian ? (start ? "Начать запись встречи" : "Остановить запись встречи")
                           : (start ? "Start recording the meeting" : "Stop recording the meeting")
        case .brief:
            var event: [String: JSONValue] = [:]
            if case .object(let fields)? = payload["event"] { event = fields }
            let title = event["title"]?.stringValue ?? ""
            return russian ? "Скоро встреча: \(title)" : "Coming up: \(title)"
        }
    }

    /// Вторая строка: откуда и о чём.
    public func detail(russian: Bool = UIText.isRussian) -> String {
        var parts: [String] = []
        switch kind {
        case .closeAction, .actionFound:
            if let who = string("assignee") { parts.append(russian ? "Исполнитель: \(who)" : "Owner: \(who)") }
            if let due = string("due") { parts.append(russian ? "срок: \(due)" : "due: \(due)") }
        case .brief:
            parts.append(contentsOf: briefPoints)
        default: break
        }
        if kind != .brief, let title = string("meeting_title") {
            parts.append(russian ? "Встреча «\(title)»" : "Meeting “\(title)”")
        }
        if kind == .speakerName, case .array(let others)? = payload["others"], !others.isEmpty {
            let names = others.compactMap(\.stringValue).joined(separator: ", ")
            parts.append(russian ? "ещё варианты: \(names)" : "also possible: \(names)")
        }
        return parts.joined(separator: kind == .brief ? "\n" : " · ")
    }

    public var briefPoints: [String] {
        guard case .array(let points)? = payload["points"] else { return [] }
        return points.compactMap { point in
            if case .object(let fields) = point { return fields["text"]?.stringValue }
            return nil
        }
    }

    /// Встреча, которую открывает «Открыть»: своя или последняя связанная (бриф).
    public var openMeeting: String? {
        if kind == .brief, case .array(let related)? = payload["related"] { return related.first?.stringValue }
        return meeting ?? string("meeting")
    }

    /// Подписи кнопок: у брифа и найденной задачи свои слова, но смысл тот же — принять или отклонить.
    public func acceptLabel(russian: Bool = UIText.isRussian) -> String {
        switch kind {
        case .brief: return russian ? "Открыть" : "Open"
        case .actionFound: return russian ? "Верно" : "Keep"
        case .recording: return russian ? (string("action") == "start" ? "Начать" : "Остановить")
                                        : (string("action") == "start" ? "Start" : "Stop")
        default: return russian ? "Принять" : "Accept"
        }
    }

    public func rejectLabel(russian: Bool = UIText.isRussian) -> String {
        switch kind {
        case .brief: return russian ? "Скрыть" : "Dismiss"
        case .actionFound: return russian ? "Не задача" : "Not a task"
        default: return russian ? "Отклонить" : "Reject"
        }
    }

    /// Происхождение для подписи: агент называет себя сам — это текст, а не проверенный факт.
    public func origin(russian: Bool = UIText.isRussian) -> String {
        switch source {
        case .mostik: return "Mostik"
        case .agent:
            let name = author.map { " \($0)" } ?? ""
            return russian ? "Агент\(name)" : "Agent\(name)"
        }
    }
}

/// Что показать в ленте: ждущие и не устаревшие, новые первыми; агентские и запись — выше (они устаревают быстрее).
public enum ProposalInbox {
    public static func visible(_ items: [AgentProposal], now: Date = Date()) -> [AgentProposal] {
        items.filter { $0.isPending && !$0.isExpired(now: now) }.sorted { lhs, rhs in
            let l = rank(lhs), r = rank(rhs)
            if l != r { return l < r }
            return (lhs.created ?? .distantPast) > (rhs.created ?? .distantPast)
        }
    }

    static func rank(_ item: AgentProposal) -> Int {
        switch item.kind {
        case .recording: return 0
        case .brief: return 1
        default: return item.source == .agent ? 2 : 3
        }
    }

    public static func forMeeting(_ items: [AgentProposal], _ meeting: String, now: Date = Date()) -> [AgentProposal] {
        visible(items, now: now).filter { $0.meeting == meeting }
    }

    /// Текст счётчика на кнопке ленты.
    public static func badge(_ items: [AgentProposal], now: Date = Date(), russian: Bool = UIText.isRussian) -> String? {
        let count = visible(items, now: now).count
        guard count > 0 else { return nil }
        return russian ? "Предложения: \(count)" : "Suggestions: \(count)"
    }

    /// Новые записи по сравнению с прошлым чтением — для тихого уведомления.
    public static func fresh(_ items: [AgentProposal], known: Set<String>, now: Date = Date()) -> [AgentProposal] {
        visible(items, now: now).filter { !known.contains($0.id) }
    }
}

/// Тихое уведомление о новой записи ленты. Первое чтение очереди после запуска молчит — это не новое;
/// «первое» — именно первое успешное чтение, а не «очередь пуста» (ревью: пустая лента глотала первое).
public struct ProposalNotifier: Sendable {
    public private(set) var known: Set<String> = []
    public private(set) var loaded = false

    public init() {}

    /// Новые записи, о которых стоит сказать: предложение агента или справка перед встречей.
    public mutating func take(_ items: [AgentProposal], now: Date = Date()) -> AgentProposal? {
        let new = ProposalInbox.fresh(items, known: known, now: now)
        known.formUnion(items.map(\.id))
        defer { loaded = true }
        guard loaded else { return nil }
        return new.first { $0.source == .agent || $0.kind == .brief }
    }
}

// MARK: - Задача встречи по ключу


/// Ключ задачи — тот же, что у движка (`task_state.task_key`): sha1 нормализованного текста, 12 знаков.
/// Порядок как у движка: сначала заменить только строчную «ё», потом привести к нижнему регистру —
/// заглавная «Ё» становится «ё» и остаётся (`'Ёлка'` и `'елка'` — разные ключи).
public enum TaskKey {
    public static func key(_ text: String) -> String {
        let normalized = text.replacingOccurrences(of: "ё", with: "е")
            .lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let digest = Insecure.SHA1.hash(data: Data(normalized.utf8))
        return digest.map { String(format: "%02x", $0) }.joined().prefix(12).description
    }

    /// Есть ли в `notes.json` задачи хоть в одном виде сводки — то есть галочки в окне встречи.
    public static func hasTasks(in data: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let modes = root["modes"] as? [String: Any] else { return false }
        return modes.values.contains { mode in
            ((mode as? [String: Any])?["tasks"] as? [[String: Any]]).map { !$0.isEmpty } ?? false
        }
    }

    /// Где в `notes.json` задача с этим ключом: вид сводки и номер среди непустых задач
    /// (так нумерует `MeetingAITaskEdit.applied`). Сначала последний вид, потом остальные.
    public static func locate(in data: Data, key: String) -> (MeetingAIMode, Int)? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let modes = root["modes"] as? [String: Any] else { return nil }
        var order = MeetingAIMode.allCases
        if let last = (root["last_mode"] as? String).flatMap(MeetingAIMode.init(rawValue:)) {
            order.removeAll { $0 == last }
            order.insert(last, at: 0)
        }
        for mode in order {
            guard let result = modes[mode.rawValue] as? [String: Any],
                  let tasks = result["tasks"] as? [[String: Any]] else { continue }
            let texts = tasks.compactMap { task -> String? in
                let text = ((task["text"] as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            }
            if let index = texts.firstIndex(where: { Self.key($0) == key }) { return (mode, index) }
        }
        return nil
    }
}
