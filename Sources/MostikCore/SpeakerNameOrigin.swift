import Foundation

/// Откуда у говорящего имя (VKS-4): разбор `transcript.json → speaker_name_sources[метка]`.
///
/// Строку пишет движок (`meeting.py`, `speaker_timeline.py`, `speaker_captions.py`,
/// `meeting_speakers.py`):
/// - `manual` — назвал человек в окне встречи (и «Это он» у голосовой памяти);
/// - `calendar` — единственный собеседник по календарю;
/// - `zoom`, `meet`, `telemost`, `telemost-desktop` (через запятую) — плитки и пометка «говорит» в окне звонка;
/// - `timeline` — лента окна звонка без названия клиента;
/// - `captions` / `captions:teams,zoom` — субтитры клиента;
/// - `<клиенты>:roster` — в окне за всю встречу один собеседник;
/// - `<клиенты>:count+calendar`, `<клиенты>:count+title` — счётчик участников и календарь или название встречи;
/// - `context` — модель по обращениям в разговоре, `context:address` — правила по обращениям, без модели; `voice` — голосовая память.
/// Догадки — то же правило, что у агента (`meeting_store._GUESS_MARKERS`): календарь, счётчик,
/// состав, название, разговор, голос и неизвестный источник.
public struct SpeakerNameOrigin: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case manual
        case calendar
        /// Плитки и пометка «говорит» в окне звонка.
        case callWindow
        case captions
        /// В окне звонка всю встречу был один собеседник.
        case roster
        case countAndCalendar
        case countAndTitle
        case context
        case voiceMemory
        /// Имя есть, источник не записан (расшифровка старше `speaker_name_sources`).
        case unknown
    }

    public var kind: Kind
    /// Клиенты звонка в порядке записи: `zoom`, `telemost-desktop`, `teams`…
    public var apps: [String]
    /// Исходная строка движка — для подсказки и отладки.
    public var raw: String

    public init(kind: Kind, apps: [String] = [], raw: String = "") {
        self.kind = kind; self.apps = apps; self.raw = raw
    }

    /// Маркеры догадки — как `_GUESS_MARKERS` в `meeting_store.py`.
    static let guessMarkers = ["calendar", "count", "roster", "title", "context", "voice", "overlap"]

    /// Разбор строки движка. Пусто — nil (имени нет или источник не нужен).
    public static func parse(_ raw: String?) -> SpeakerNameOrigin? {
        let text = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()
        func apps(_ part: Substring) -> [String] {
            part.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        switch lower {
        case "manual": return .init(kind: .manual, raw: text)
        case "calendar": return .init(kind: .calendar, raw: text)
        case "context": return .init(kind: .context, raw: text)
        case "voice", "voices", "voice_memory": return .init(kind: .voiceMemory, raw: text)
        case "unknown": return .init(kind: .unknown, raw: text)
        case "timeline": return .init(kind: .callWindow, raw: text)
        case "captions": return .init(kind: .captions, raw: text)
        default: break
        }
        if lower.hasPrefix("context:") { return .init(kind: .context, raw: text) }
        if lower.hasPrefix("captions:") {
            return .init(kind: .captions, apps: apps(lower.dropFirst("captions:".count)), raw: text)
        }
        // `<клиенты>:<способ>` или голый способ (`count+calendar`, `roster`) без клиента.
        let parts = lower.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        let method = parts.count == 2 ? String(parts[1]) : String(parts[0])
        let clients = parts.count == 2 ? apps(parts[0]) : []
        switch method {
        case "roster": return .init(kind: .roster, apps: clients, raw: text)
        case "count+calendar": return .init(kind: .countAndCalendar, apps: clients, raw: text)
        case "count+title": return .init(kind: .countAndTitle, apps: clients, raw: text)
        default: break
        }
        if parts.count == 1, !guessMarkers.contains(where: lower.contains) {
            // Название клиента (или несколько через запятую): лента окна звонка.
            return .init(kind: .callWindow, apps: apps(parts[0]), raw: text)
        }
        // Незнакомая строка: по маркерам догадки — догадка, иначе честно «неизвестно».
        return .init(kind: .unknown, apps: clients, raw: text)
    }

    /// Имя угадано, а не увидено или названо человеком: в окне встречи — отдельная пометка.
    public var isGuess: Bool {
        switch kind {
        case .manual, .callWindow, .captions: return false
        case .calendar, .roster, .countAndCalendar, .countAndTitle, .context, .voiceMemory, .unknown: return true
        }
    }

    /// Человек сам назвал: альтернатив не предлагаем — решение принято.
    public var isManual: Bool { kind == .manual }

    /// Видимое название клиента звонка.
    public static func appName(_ app: String) -> String {
        switch app.lowercased() {
        case "zoom": return "Zoom"
        case "meet": return "Google Meet"
        case "telemost", "telemost-desktop", "telemost-web": return UIText.pick("Телемост", "Telemost")
        case "teams": return "Teams"
        case "slack": return "Slack"
        default: return app
        }
    }

    /// Клиенты одной строкой без повторов («Телемост» из веба и десктопа — один раз).
    var appsText: String? {
        var seen: [String] = []
        for name in apps.map(Self.appName) where !seen.contains(name) { seen.append(name) }
        return seen.isEmpty ? nil : seen.joined(separator: ", ")
    }

    /// Короткая подпись у имени: «из субтитров Teams», «по календарю».
    public var label: String {
        func t(_ ru: String, _ en: String) -> String { UIText.pick(ru, en) }
        switch kind {
        case .manual: return t("вы назвали", "named by you")
        case .calendar: return t("по календарю", "from the calendar")
        case .callWindow:
            if let apps = appsText {
                // Телемост: плитки и список участников; Zoom, Meet — окно звонка.
                return apps == Self.appName("telemost") ? t("плитки Телемоста", "Telemost tiles")
                                                        : t("окно \(apps)", "\(apps) window")
            }
            return t("окно звонка", "call window")
        case .captions:
            return appsText.map { t("субтитры \($0)", "\($0) captions") } ?? t("субтитры звонка", "call captions")
        case .roster: return t("один в окне звонка", "alone in the call window")
        case .countAndCalendar: return t("счётчик и календарь", "count and calendar")
        case .countAndTitle: return t("счётчик и название встречи", "count and meeting title")
        case .context: return t("по разговору", "from the conversation")
        case .voiceMemory: return t("голосовая память", "voice memory")
        case .unknown: return t("источник неизвестен", "source unknown")
        }
    }

    /// Пояснение во всплывающей подсказке: почему так и насколько верить.
    public var help: String {
        func t(_ ru: String, _ en: String) -> String { UIText.pick(ru, en) }
        let guess = t(" Это догадка: проверьте имя или выберите другое.", " This is a guess: check the name or pick another.")
        switch kind {
        case .manual: return t("Имя задали вы в окне встречи.", "You set this name in the meeting window.")
        case .calendar:
            return t("Собеседник один, и в календаре один приглашённый кроме вас.", "One other speaker and one other invitee in the calendar.") + guess
        case .callWindow:
            return t("Имя увидено в окне звонка: плитка участника и пометка «говорит» совпали с голосом.",
                     "Seen in the call window: the participant tile and the speaking marker matched this voice.")
        case .captions:
            return t("Имя из субтитров клиента: подпись говорящего совпала с голосом.", "From the client’s captions: the speaker label matched this voice.")
        case .roster:
            return t("Всю встречу в окне звонка был один собеседник кроме вас.", "The call window showed one other person for the whole meeting.") + guess
        case .countAndCalendar:
            return t("Счётчик звонка показывал двоих, а в календаре один приглашённый кроме вас.",
                     "The call showed two people, and the calendar has one other invitee.") + guess
        case .countAndTitle:
            return t("Счётчик звонка показывал двоих, имя взято из названия встречи.",
                     "The call showed two people; the name comes from the meeting title.") + guess
        case .context:
            return t("Имя прозвучало в разговоре: к человеку так обратились или он представился.",
                     "The name came up in the conversation: someone addressed this person by it, or they introduced themselves.") + guess
        case .voiceMemory:
            return t("Голос похож на человека из голосовой памяти.", "The voice resembles someone in voice memory.") + guess
        case .unknown:
            return t("Откуда имя, не записано: расшифровка старая или источник незнаком.",
                     "Where the name came from isn’t recorded: an older transcript or an unfamiliar source.") + guess
        }
    }
}
