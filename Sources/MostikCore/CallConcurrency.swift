import Foundation

/// Два звонка сразу (волна 2, остаток REC-5): например, голосовой канал Discord и Meet во вкладке
/// Chrome. `CallPrecedence` выбирает один процесс, и tap системной дорожки вставал на него — звук
/// второго звонка терялся. Угадывать, какой из двух «настоящий», не беремся: если звонков больше
/// одного — при старте или посреди записи, — системная дорожка пишет глобальным tap (весь звук Мака,
/// как до REC-5), причина `multiple_calls`.
public enum CallConcurrency {
    /// Сколько разных звонков держат микрофон. `known` и `browsers` — названия приложений ВКС и
    /// браузеров, чьи процессы держат вход (хелперы одного приложения дают одно название: Zoom и его
    /// `CptHost`, FaceTime и `avconferenced`, Safari и WebKit). `generic` — похожие на звонок приложения
    /// не из списка (`ProbableCall`): они считаются, только когда больше никого нет, — утилита со
    /// входом и выходом (Loopback, Audio Hijack, OBS с мониторингом) иначе держала бы глобальный tap
    /// на каждой встрече.
    public static func count(known: [String], browsers: [String], generic: [String]) -> Int {
        let named = Set(known + browsers)
        if !named.isEmpty { return named.count }
        return generic.isEmpty ? 0 : 1
    }

    /// Второй звонок посреди записи: считаем его настоящим, только если он держится `settle` секунд
    /// подряд. Детектор опрашивает раз в 2 с; вкладка, на секунду открывшая микрофон (проверка
    /// устройства, голосовой ввод в поиске), не должна переключать дорожку навсегда.
    public struct Watch: Equatable, Sendable {
        public static let settle: Double = 6

        private var since: Double?

        public init() {}

        /// Раз в тик: `count` — звонков сейчас. true — пора переходить на глобальный tap.
        public mutating func feed(count: Int, at t: Double) -> Bool {
            guard count > 1 else { since = nil; return false }
            let start = since ?? t
            since = start
            return t - start >= Self.settle
        }
    }
}

/// Событие календаря, найденное после начала записи (VKS-2). При старте записи код звонка и заголовок
/// окна бывают ещё не видны: Meet показывает код в заголовке только после входа из лобби, Телемост
/// пишет `meetingId` в журнал через несколько секунд. Поэтому первые пять минут сопоставление
/// повторяется раз в 15 с; событие в манифесте меняется, если способ стал надёжнее
/// (время → название → код звонка), и повторы прекращаются, как только найдено по коду.
/// Сопоставление может и исправить себя: событие, выбранное по времени или названию, снимается, когда
/// появившийся код звонка ему противоречит (`CalendarMatch.conflicts`) — заменяется тем, что выбор даёт
/// теперь, или встреча остаётся без события. Название при этом сбрасывается, только если оно было из
/// календаря; введённое человеком и взятое из сводки не трогаем.
public enum CalendarRematch {
    public static let window: Double = 5 * 60
    public static let every: Double = 15

    /// Надёжность способа: нет события — 0, время — 1, название — 2, код звонка — 3.
    public static func rank(_ method: CalendarMatch.Method?) -> Int {
        switch method {
        case nil: return 0
        case .time?: return 1
        case .title?: return 2
        case .callID?: return 3
        case .manual?: return 4
        }
    }

    /// Пора ли снова посмотреть на звонок. `elapsed` — секунды записи, `lastProbe` — когда смотрели.
    public static func due(elapsed: Double, lastProbe: Double?, current: CalendarMatch.Method?) -> Bool {
        guard elapsed <= window, current != .callID, current != .manual else { return false }
        guard let lastProbe else { return true }
        return elapsed - lastProbe >= every
    }

    /// Заменить ли нынешнее сопоставление найденным заново: только если способ надёжнее.
    public static func improves(current: CalendarMatch.Method?, candidate: CalendarMatch.Method) -> Bool {
        rank(candidate) > rank(current)
    }

    /// `calendar` манифеста по событию. `replacing` — событие заменяет прежнее (VKS-2): манифест
    /// сливается по ключам вглубь, поэтому пустая ссылка пишется явным `null`, иначе в `calendar.link`
    /// осталась бы ссылка на звонок прежнего события.
    public static func calendarValue(_ event: CalendarEvent, match: CalendarMatch.Method?,
                                     replacing: Bool = false) -> [String: Any] {
        var calendar: [String: Any] = ["event_id": event.id, "title": event.title,
                                       "start": MeetingFolder.iso(event.start), "end": MeetingFolder.iso(event.end)]
        if let link = event.link { calendar["link"] = link } else if replacing { calendar["link"] = NSNull() }
        if let match { calendar["match"] = match.rawValue }
        if match == .time, event.rivals > 0 {
            calendar["rivals"] = event.rivals
        } else if replacing {
            calendar["rivals"] = NSNull()
        }
        return calendar
    }

    /// Патч манифеста после повторного сопоставления. `sameEvent` — нашлось то же событие, меняется
    /// только способ. Другое событие заменяет всё, что пришло от прежнего: календарь (со ссылкой),
    /// участников и повестку; название — только поверх умолчания или прежнего события (`titleSource`),
    /// не поверх введённого человеком или взятого из сводки.
    public static func patch(found: CalendarEvent, method: CalendarMatch.Method, sameEvent: Bool,
                             titleSource: String?) -> [String: Any] {
        guard !sameEvent else { return ["calendar": ["match": method.rawValue]] }
        var patch: [String: Any] = [
            "calendar": calendarValue(found, match: method, replacing: true),
            "attendees": found.others.map { ["name": $0, "self": false] },
            "agenda": UpcomingMeeting(event: found).agenda,
        ]
        if MeetingTitleSource.calendarMayWrite(titleSource), !found.title.isEmpty {
            patch["title"] = found.title
            patch["title_source"] = "calendar"
        }
        // Событие снова есть: снимаем пометку «отвязано» и висящий вопрос «Это …?».
        patch["calendar_detached"] = false
        patch["calendar_suggestion"] = NSNull()
        return patch
    }

    // MARK: исправление, а не только улучшение

    /// Что сейчас у записи: событие (и способ), вопрос «Это …?» или ничего.
    public enum State: Equatable, Sendable {
        case none
        case attached(CalendarEvent, CalendarMatch.Method)
        case suggested(CalendarEvent)

        public var event: CalendarEvent? {
            switch self {
            case .none: return nil
            case let .attached(event, _), let .suggested(event): return event
            }
        }
        public var method: CalendarMatch.Method? {
            if case let .attached(_, method) = self { return method }
            return nil
        }
    }

    /// Куда перейти после нового взгляда на звонок. `desired` — что выбор (`CalendarRepeat.decide`) даёт
    /// сейчас. Событие, найденное по времени или названию, которому противоречит код звонка, снимается
    /// (заменяется `desired`, в том числе «ничего»); иначе событие меняется только на более надёжный способ.
    /// Вопрос «Это …?» и пустое состояние просто принимают новый выбор.
    public static func next(current: State, desired: State, callIDs: Set<CalendarMatch.CallID>) -> State {
        switch current {
        case let .attached(event, method):
            if method == .manual || method == .callID { return current }
            if CalendarMatch.conflicts(event, callIDs: callIDs) {
                return desired.event?.id == event.id ? .none : desired
            }
            if case let .attached(found, foundMethod) = desired, improves(current: method, candidate: foundMethod) {
                return .attached(found, foundMethod)
            }
            return current
        case .suggested, .none:
            return desired
        }
    }

    /// Патч манифеста для перехода `from` → `to`; nil — менять нечего. `titleSource` — нынешний
    /// `title_source` манифеста: название сбрасывается или меняется, только если оно было из календаря
    /// или по умолчанию.
    public static func patch(from: State, to: State, titleSource: String?) -> [String: Any]? {
        switch (from, to) {
        case (.none, .none):
            return nil
        case let (.attached(old, oldMethod), .attached(new, method)):
            if old.id == new.id { return oldMethod == method ? nil : ["calendar": ["match": method.rawValue]] }
            return patch(found: new, method: method, sameEvent: false, titleSource: titleSource)
        case let (_, .attached(new, method)):
            return patch(found: new, method: method, sameEvent: false, titleSource: titleSource)
        case (.attached, .none):
            return detachPatch(titleSource: titleSource)
        case let (.attached, .suggested(event)):
            return detachPatch(titleSource: titleSource).merging(["calendar_suggestion": suggestionValue(event)]) { $1 }
        case let (.suggested(old), .suggested(new)):
            return old.id == new.id ? nil : ["calendar_suggestion": suggestionValue(new)]
        case let (.none, .suggested(event)):
            return ["calendar_suggestion": suggestionValue(event)]
        case (.suggested, .none):
            return ["calendar_suggestion": NSNull()]
        }
    }

    /// Снять событие: календарь, участники и повестка от него уходят; название — к умолчанию, только если
    /// оно было из календаря. `calendar_detached` говорит движку не брать название и участников события
    /// из команды расшифровки (они могли уйти в очередь до правки).
    public static func detachPatch(titleSource: String?) -> [String: Any] {
        var patch: [String: Any] = ["calendar": NSNull(), "attendees": [Any](), "agenda": [Any](),
                                    "calendar_detached": true, "calendar_suggestion": NSNull()]
        if (titleSource ?? "default") == "calendar" {
            patch["title"] = NSNull()
            patch["title_source"] = "default"
        }
        return patch
    }

    /// Вопрос «Это …?» в манифесте: событие целиком, чтобы «Да» сработало и после перезапуска.
    public static func suggestionValue(_ event: CalendarEvent) -> [String: Any] {
        var value = calendarValue(event, match: nil)
        value["attendees"] = event.others
        value["agenda"] = UpcomingMeeting(event: event).agenda
        return value
    }

    /// Событие из `calendar_suggestion` манифеста (обратное `suggestionValue`).
    public static func suggestedEvent(_ manifest: [String: Any]?) -> CalendarEvent? {
        guard let value = manifest?["calendar_suggestion"] as? [String: Any],
              let id = value["event_id"] as? String,
              let start = (value["start"] as? String).flatMap(CalendarRepeat.parseISO),
              let end = (value["end"] as? String).flatMap(CalendarRepeat.parseISO) else { return nil }
        return CalendarEvent(id: id, title: value["title"] as? String ?? "", start: start, end: end,
                             attendees: value["attendees"] as? [String] ?? [], link: value["link"] as? String)
    }

    /// «Да» на вопрос «Это …?»: событие из вопроса ставится как выбранное человеком (`match: manual`).
    public static func acceptPatch(_ manifest: [String: Any]?) -> [String: Any]? {
        guard let value = manifest?["calendar_suggestion"] as? [String: Any],
              let event = suggestedEvent(manifest) else { return nil }
        var patch = patch(found: event, method: .manual, sameEvent: false,
                          titleSource: manifest?["title_source"] as? String)
        patch["agenda"] = value["agenda"] as? [String] ?? []
        return patch
    }

    /// Событие, выбранное человеком из списка дня («Выбрать событие…»).
    public static func choosePatch(_ event: CalendarEvent, titleSource: String?) -> [String: Any] {
        patch(found: event, method: .manual, sameEvent: false, titleSource: titleSource)
    }
}

/// Откуда название встречи (`title_source`) и кто может его менять.
public enum MeetingTitleSource {
    /// Введено человеком в окне встречи. `user` — прежнее имя того же значения в документации.
    public static let manual = "manual"

    public static func isManual(_ source: String?) -> Bool { source == manual || source == "user" }

    /// Событие календаря может поставить своё название: только поверх умолчания или прежнего события.
    public static func calendarMayWrite(_ source: String?) -> Bool {
        ["default", "calendar"].contains(source ?? "default")
    }

    /// Патч переименования человеком: дальше название не меняют ни календарь, ни сводка.
    public static func renamePatch(_ title: String) -> [String: Any]? {
        let clean = title.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        return ["title": String(clean.prefix(200)), "title_source": manual]
    }
}

/// Защита от повторного события (уже записанная встреча). Если событие найдено только по времени, а в
/// архиве уже есть законченная запись того же события, новый звонок скорее другой: название, участники
/// и повестка не ставятся сами, а предлагаются вопросом «Это …?». Тот же звонок (совпал код с прежней
/// записью) — как раньше. Продолжение упавшей записи (REC-6) сюда не попадает: оно не сопоставляется заново.
public enum CalendarRepeat {
    /// Что нужно знать о прежней записи.
    public struct Prior: Equatable, Sendable {
        public var id: String
        public var eventID: String
        public var eventStart: Date?
        public var started: Date?
        public var stopped: Bool
        public var callIDs: Set<String>
        public init(id: String, eventID: String, eventStart: Date? = nil, started: Date? = nil, stopped: Bool,
                    callIDs: Set<String> = []) {
            self.id = id; self.eventID = eventID; self.eventStart = eventStart; self.started = started
            self.stopped = stopped; self.callIDs = callIDs
        }

        /// Из манифеста; nil — у записи нет события календаря.
        public init?(id: String, manifest: [String: Any]) {
            guard let calendar = manifest["calendar"] as? [String: Any],
                  let eventID = calendar["event_id"] as? String else { return nil }
            let status = (manifest["recording"] as? [String: Any])?["status"] as? String
            self.init(id: id, eventID: eventID, eventStart: (calendar["start"] as? String).flatMap(CalendarRepeat.parseISO),
                      started: (manifest["started"] as? String).flatMap(CalendarRepeat.parseISO)
                        ?? MeetingFolder.folderDate(id),
                      stopped: status != "recording", callIDs: Set(manifest["call_ids"] as? [String] ?? []))
        }
    }

    /// Строка идентификатора звонка для манифеста (`call_ids`): «telemost:12345678901».
    public static func key(_ id: CalendarMatch.CallID) -> String { id.service.rawValue + ":" + id.value }

    public static func keys(_ ids: Set<CalendarMatch.CallID>) -> [String] { ids.map(key).sorted() }

    /// Прежние записи того же события: та же встреча календаря (id и начало), раньше этой и уже остановлены.
    public static func earlier(_ priors: [Prior], event: CalendarEvent, currentID: String, started: Date) -> [Prior] {
        priors.filter { prior in
            prior.id != currentID && prior.stopped && prior.eventID == event.id
                && (prior.eventStart.map { abs($0.timeIntervalSince(event.start)) < 60 } ?? true)
                && (prior.started.map { $0 < started } ?? (prior.id < currentID))
        }
    }

    /// Что делать с найденным событием: поставить или спросить.
    public static func decide(_ found: (event: CalendarEvent, method: CalendarMatch.Method)?, callIDs: Set<String>,
                              priors: [Prior], currentID: String, started: Date) -> CalendarRematch.State {
        guard let found else { return .none }
        guard found.method == .time else { return .attached(found.event, found.method) }
        let same = earlier(priors, event: found.event, currentID: currentID, started: started)
        if same.isEmpty { return .attached(found.event, found.method) }
        // Тот же звонок: код уже виден и совпал с кодом прежней записи.
        if !callIDs.isEmpty, same.contains(where: { !$0.callIDs.isDisjoint(with: callIDs) }) {
            return .attached(found.event, found.method)
        }
        return .suggested(found.event)
    }

    /// Выбор события для записи: `CalendarMatch.report` (с кодами, увиденными раньше, — `known`) и `decide`.
    /// Если по времени выиграло уже записанное событие, берётся следующее по времени, ещё не записанное
    /// (встреча подряд без кода звонка получает своё событие); вопрос «Это …?» — только когда таких нет.
    public static func select(_ events: [CalendarEvent], at now: Date, call: CalendarMatch.Call,
                              known: Set<CalendarMatch.CallID> = [], priors: [Prior], currentID: String,
                              started: Date) -> (state: CalendarRematch.State, report: CalendarMatch.Report) {
        let ids = Set(keys(CalendarMatch.callIDs(call).union(known)))
        let report = CalendarMatch.report(events, at: now, call: call, known: known)
        let first = decide(report.found, callIDs: ids, priors: priors, currentID: currentID, started: started)
        guard case let .suggested(recorded) = first else { return (first, report) }
        var rest = events.filter { $0.id != recorded.id }
        while let next = CalendarMatch.report(rest, at: now, call: call, known: known).found, next.method == .time {
            if earlier(priors, event: next.event, currentID: currentID, started: started).isEmpty {
                return (.attached(next.event, .time), report)
            }
            rest.removeAll { $0.id == next.event.id }
        }
        return (first, report)
    }

    /// Продолжение записи (REC-6, «Продолжить»): событие уже решено в манифесте (стоит, снято или висит
    /// вопрос «Это …?») — при остановке заново по времени не подбирается; название и участников движок
    /// берёт из манифеста (`calendar_overrides`). Без решения — как раньше, событие по времени при остановке.
    public static func continuationSettled(_ manifest: [String: Any]?) -> Bool {
        guard let manifest else { return false }
        return manifest["calendar"] is [String: Any] || manifest["calendar_suggestion"] is [String: Any]
            || (manifest["calendar_detached"] as? Bool ?? false)
    }

    /// Имена папок, которые стоит прочитать: начатые за `lookback` до `started` (по имени папки),
    /// без текущей. Дёшево: манифесты читаются только у этих нескольких папок.
    public static func candidateFolders(_ names: [String], currentID: String, started: Date,
                                        lookback: TimeInterval = 12 * 3600) -> [String] {
        names.filter { name in
            guard name != currentID, let date = MeetingFolder.folderDate(name) else { return false }
            return date <= started && date >= started.addingTimeInterval(-lookback)
        }
    }

    /// Прежние записи с событием календаря из архива: читаются манифесты только папок за последние часы.
    public static func priors(root: URL, currentID: String, started: Date) -> [Prior] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return candidateFolders(names, currentID: currentID, started: started).compactMap { name in
            MeetingFolder.readManifest(root.appendingPathComponent(name, isDirectory: true))
                .flatMap { Prior(id: name, manifest: $0) }
        }
    }

    static func parseISO(_ value: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        if let date = f.date(from: value) { return date }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: value)
    }
}
