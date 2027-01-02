import Foundation

/// Какое событие календаря — эта встреча (VKS-2). Раньше выбор шёл только по времени
/// (`CalendarLogic.current`): при пересекающихся слотах собеседнику доставалось имя из чужого события,
/// и проверка «есть среди приглашённых» этого не ловила. Теперь по порядку:
/// 1. идентификатор звонка — код Meet, номер встречи Телемоста или Zoom, ссылка на встречу Teams —
///    совпал с тем, что лежит в ссылке, месте или описании события;
/// 2. похожее название — заголовок окна звонка или название из журнала Телемоста против названия события;
/// 3. время — как раньше.
/// Способ сопоставления пишется в манифест (`calendar.match`).
///
/// Защита от чужого события: если код звонка известен, а в ссылке или описании события лежит код того же
/// сервиса, но другой, — это не эта встреча, и ни название, ни время её не выбирают. Так после одного
/// звонка, пока в календаре ещё идёт прошлое событие, другой звонок не получает его название и участников.
/// Событие без кода или с кодом другого сервиса подходит, как раньше; личная комната на нескольких
/// событиях — тот же код, конфликта нет.
public enum CalendarMatch {
    public enum Method: String, Equatable, Sendable {
        case callID = "call_id"
        case title
        case time
        /// Выбрано человеком в окне встречи («Это …?» — «Да», «Выбрать событие…»). Сопоставление его не трогает.
        case manual
    }

    /// Что известно о звонке: адреса (вкладка браузера, `meetingId` Телемоста) и заголовки
    /// (окно звонка, название встречи из `qt.log`).
    public struct Call: Equatable, Sendable {
        public var urls: [String]
        public var titles: [String]
        public init(urls: [String] = [], titles: [String] = []) { self.urls = urls; self.titles = titles }
        public var isEmpty: Bool { urls.isEmpty && titles.isEmpty }
    }

    /// Идентификатор звонка, сравнимый между ссылкой из события и тем, что видно в клиенте.
    public struct CallID: Hashable, Sendable {
        public enum Service: String, Sendable { case meet, telemost, zoom, teams }
        public var service: Service
        public var value: String
        public init(_ service: Service, _ value: String) { self.service = service; self.value = value }
    }

    /// Окно для совпадения по идентификатору: шире обычного запаса — совпавший код надёжнее времени,
    /// а на звонок заходят и за полчаса, и с опозданием.
    public static let idSlack: TimeInterval = 3600
    /// Похожесть названий (доля общих слов от меньшего набора), с которой название считается тем же.
    public static let titleThreshold = 0.6

    /// Все идентификаторы звонков в тексте: адреса и заголовки вида «Meet – abc-defg-hij».
    /// `strict` — код Meet только из адреса `meet.google.com/…`: так голые слова вида «one-time-fee»
    /// в описании события не выдают себя за чужой звонок (защита от чужого события).
    public static func ids(in text: String, strict: Bool = false) -> Set<CallID> {
        let lower = text.lowercased().removingPercentEncoding ?? text.lowercased()
        var result: Set<CallID> = []
        func each(_ pattern: String, _ body: ([String]) -> Void) {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return }
            for m in re.matches(in: lower, range: NSRange(lower.startIndex..., in: lower)) {
                let groups = (1..<m.numberOfRanges).map { i -> String in
                    Range(m.range(at: i), in: lower).map { String(lower[$0]) } ?? ""
                }
                body(groups)
            }
        }
        // Meet: код из трёх групп букв — в адресе и в заголовке вкладки («Meet - abc-defg-hij»).
        let meet = strict ? #"meet\.google\.com/(?:lookup/)?([a-z]{3}-[a-z]{4}-[a-z]{3})(?![a-z0-9-])"#
                          : #"(?<![a-z0-9-])([a-z]{3}-[a-z]{4}-[a-z]{3})(?![a-z0-9-])"#
        each(meet) { result.insert(CallID(.meet, $0[0])) }
        // Телемост: telemost.yandex.ru/j/<номер>, telemost.360.yandex.ru/j/<номер> и хосты с дефисом
        // (корпоративные установки Телемоста).
        each(#"telemost[a-z0-9.-]*/j/([0-9]{6,})"#) { result.insert(CallID(.telemost, $0[0])) }
        // Zoom: zoom.us/j/<номер>, а в описании — «Meeting ID: 123 4567 8901» / «Идентификатор конференции».
        each(#"zoom\.(?:us|com)/(?:j|wc|w|s)/([0-9]{9,11})"#) { result.insert(CallID(.zoom, $0[0])) }
        each(#"(?:meeting id|идентификатор конференции|идентификатор встречи)[:\s]*([0-9][0-9 ]{8,13}[0-9])"#) {
            result.insert(CallID(.zoom, $0[0].replacingOccurrences(of: " ", with: "")))
        }
        // Teams: в ссылке на встречу — идентификатор треда «19:meeting_…@thread.v2».
        each(#"(19:meeting_[a-z0-9_-]+@thread\.v2)"#) { result.insert(CallID(.teams, $0[0])) }
        return result
    }

    /// Слова названия для сравнения: без регистра, знаков и служебных хвостов календаря.
    static func words(_ title: String) -> Set<String> {
        let lower = title.lowercased()
            .replacingOccurrences(of: "ё", with: "е")
        let parts = lower.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { $0.count >= 2 }
        let noise: Set<String> = ["meet", "zoom", "meeting", "телемост", "telemost", "встреча", "звонок", "call",
                                  "google", "microsoft", "teams", "regular", "и", "x", "х", "с", "the", "and"]
        return Set(parts).subtracting(noise)
    }

    /// Похожесть двух названий 0…1: доля общих слов от меньшего набора. Одно общее слово делим на больший
    /// набор: остаток служебного заголовка («Chat | Microsoft Teams» → «chat») иначе дал бы 1.0 против
    /// любого события с этим словом. «Стендап» против «Стендап» по-прежнему 1.0.
    public static func similarity(_ a: String, _ b: String) -> Double {
        let wa = words(a), wb = words(b)
        guard !wa.isEmpty, !wb.isEmpty else { return 0 }
        let shared = wa.intersection(wb).count
        let denominator = shared == 1 ? max(wa.count, wb.count) : min(wa.count, wb.count)
        return Double(shared) / Double(denominator)
    }

    /// Идентификаторы звонка: из адресов и заголовков.
    public static func callIDs(_ call: Call) -> Set<CallID> {
        (call.urls + call.titles).reduce(into: Set<CallID>()) { $0.formUnion(ids(in: $1)) }
    }

    /// Коды звонков, записанные в самом событии: ссылка, описание, название (строго, см. `ids(in:strict:)`).
    public static func eventIDs(_ event: CalendarEvent) -> Set<CallID> {
        ids(in: [event.link ?? "", event.notes, event.title].joined(separator: "\n"), strict: true)
    }

    /// Событие — точно не этот звонок: в нём есть коды того же сервиса, что у звонка, и ни один не совпал.
    /// Без известных кодов звонка конфликта нет никогда — 95 % встреч идут прежним путём.
    public static func conflicts(_ event: CalendarEvent, callIDs: Set<CallID>) -> Bool {
        guard !callIDs.isEmpty else { return false }
        let services = Set(callIDs.map(\.service))
        let own = eventIDs(event).filter { services.contains($0.service) }
        return !own.isEmpty && own.isDisjoint(with: callIDs)
    }

    /// Итог выбора: событие и способ, плюс события, отброшенные защитой от чужого события (для журнала).
    public struct Report: Equatable, Sendable {
        public var event: CalendarEvent?
        public var method: Method?
        public var excluded: [CalendarEvent]
        public init(event: CalendarEvent? = nil, method: Method? = nil, excluded: [CalendarEvent] = []) {
            self.event = event; self.method = method; self.excluded = excluded
        }
        public var found: (event: CalendarEvent, method: Method)? {
            guard let event, let method else { return nil }
            return (event, method)
        }
        /// Строка журнала (английский, без названий событий): почему событие не выбрано.
        public var logLine: String? {
            guard !excluded.isEmpty else { return nil }
            return "calendar: \(excluded.count) event(s) skipped, their call link differs from this call"
        }
    }

    /// Сколько событий спорят за тот же момент: идут вместе с выбранным или начинаются рядом с ним.
    /// Встречи подряд не спорят: одна заканчивается там, где начинается другая.
    static func rivals(of chosen: CalendarEvent, in events: [CalendarEvent], at now: Date) -> Int {
        events.filter { e in
            e.id != chosen.id && e.start < chosen.end && chosen.start < e.end
                && e.start.addingTimeInterval(-CalendarLogic.handoff) <= now && now <= e.end
        }.count
    }

    /// Событие этой встречи и способ, которым оно найдено; nil — ни одно не подошло.
    public static func choose(_ events: [CalendarEvent], at now: Date, call: Call,
                              slack: TimeInterval = CalendarLogic.currentSlack) -> (event: CalendarEvent, method: Method)? {
        report(events, at: now, call: call, slack: slack).found
    }

    /// То же, что `choose`, с отброшенными защитой событиями. `known` — коды звонка, увиденные раньше
    /// (при старте и прежних повторах сопоставления): вкладка звонка могла уйти из фокуса, а код остаётся
    /// известным, и снятое по нему чужое событие не возвращается по времени.
    public static func report(_ events: [CalendarEvent], at now: Date, call: Call, known: Set<CallID> = [],
                              slack: TimeInterval = CalendarLogic.currentSlack) -> Report {
        func near(_ e: CalendarEvent, _ pad: TimeInterval) -> Bool {
            e.start.addingTimeInterval(-pad) <= now && now <= e.end.addingTimeInterval(pad)
        }
        let callIDs = callIDs(call).union(known)
        if !callIDs.isEmpty {
            let hits = events.filter { e in
                near(e, idSlack) && !ids(in: [e.link ?? "", e.notes, e.title].joined(separator: "\n")).isDisjoint(with: callIDs)
            }
            // Совпавший код далеко от своего времени (личная комната на встречах подряд) уступает идущему
            // событию: берём его, только если рядом по времени ничего нет.
            if let best = CalendarLogic.current(in: hits, at: now, slack: idSlack),
               near(best, slack) || !events.contains(where: { near($0, slack) && !conflicts($0, callIDs: callIDs) }) {
                return Report(event: best, method: .callID)
            }
        }
        let nearby = events.filter { near($0, slack) }
        let excluded = nearby.filter { conflicts($0, callIDs: callIDs) }
        let close = nearby.filter { e in !excluded.contains(where: { $0.id == e.id }) }
        if !call.titles.isEmpty {
            let scored = close.compactMap { e -> (CalendarEvent, Double)? in
                let score = call.titles.map { similarity($0, e.title) }.max() ?? 0
                return score >= titleThreshold ? (e, score) : nil
            }
            if let top = scored.map(\.1).max() {
                let best = scored.filter { $0.1 == top }.map(\.0)
                if let event = CalendarLogic.current(in: best, at: now, slack: slack) {
                    return Report(event: event, method: .title, excluded: excluded)
                }
            }
        }
        var byTime = CalendarLogic.current(in: close, at: now, slack: slack)
        if let chosen = byTime { byTime?.rivals = rivals(of: chosen, in: close, at: now) }
        return Report(event: byTime, method: byTime == nil ? nil : .time, excluded: excluded)
    }
}
