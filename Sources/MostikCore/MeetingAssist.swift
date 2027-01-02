import Foundation

// П7: вопросы по ходу встречи (M19), подсказки (M9), кадры окна звонка (W26).
// Решения — здесь, платформа — `MostikKit/MeetingFrameCapture.swift`, связка — `Mostik/MeetingAssistController.swift`.

/// Настройки П7. Согласия на кадры здесь НЕТ: оно даётся на каждую встречу и не запоминается.
public struct MeetingAssistSettings: Codable, Equatable, Sendable {
    /// M19: искать вопросы в живой расшифровке и вести `questions.json`. Локально, модель — только уже загруженная.
    public var questions: Bool = true
    /// M9: карточка-подсказка на вопрос собеседников. Выключено по умолчанию.
    public var hints: Bool = false
    /// W26: раз в сколько секунд смотреть на окно звонка (снимается только при заметной смене кадра).
    public var frameInterval: Int = MeetingAssistSettings.defaultFrameInterval
    /// W26: снимать слайды звонка в каждой встрече. Включено по умолчанию; в самой встрече можно выключить.
    /// Без доступа «Запись экрана» ничего не снимается и macOS не спрашивает.
    public var slides: Bool = true
    /// W26: снимать и окно мессенджера, где видна переписка. Слайды включены по умолчанию, а это — только
    /// когда человек выбрал сам: включил слайды в Настройках или нажал «Снимать и здесь» во время звонка.
    public var messengerWindow: Bool = false

    /// До 0.1.22 было 10 с: короткие слайды проскакивали. Сохранённая десятка — прежнее умолчание,
    /// а не выбор, поэтому её нет в списке и она читается как новое.
    public static let defaultFrameInterval = 3
    public static let frameIntervals = [3, 5, 20, 30]

    public init() {}

    public init(from decoder: Decoder) throws {
        let d = MeetingAssistSettings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        questions = try c.decodeIfPresent(Bool.self, forKey: .questions) ?? d.questions
        hints = try c.decodeIfPresent(Bool.self, forKey: .hints) ?? d.hints
        let savedSlides = try c.decodeIfPresent(Bool.self, forKey: .slides)
        slides = savedSlides ?? d.slides
        // До 0.1.22 слайды были выключены по умолчанию: сохранённое «включено» без этого ключа — выбор человека.
        messengerWindow = try c.decodeIfPresent(Bool.self, forKey: .messengerWindow) ?? (savedSlides == true)
        let interval = try c.decodeIfPresent(Int.self, forKey: .frameInterval) ?? d.frameInterval
        frameInterval = Self.frameIntervals.contains(interval) ? interval : d.frameInterval
    }
}

// MARK: - M19: вопрос из журнала

public struct MeetingQuestion: Equatable, Sendable, Identifiable {
    public enum Status: String, Sendable { case pending, answered, unanswered }

    public var id: String
    public var at: Double
    public var track: String
    public var speaker: String?
    public var text: String
    public var status: Status
    /// `heuristic` или `judge` — какой слой решил, что это вопрос.
    public var layer: String
    public var answer: String?
    public var answeredBy: String?

    public init(id: String, at: Double, track: String, speaker: String? = nil, text: String,
                status: Status = .pending, layer: String = "heuristic", answer: String? = nil, answeredBy: String? = nil) {
        self.id = id; self.at = at; self.track = track; self.speaker = speaker; self.text = text
        self.status = status; self.layer = layer; self.answer = answer; self.answeredBy = answeredBy
    }

    public init?(_ value: JSONValue) {
        guard case .object(let o) = value, let id = o["id"]?.stringValue, let text = o["text"]?.stringValue else { return nil }
        self.init(id: id, at: o["at"]?.doubleValue ?? 0, track: o["track"]?.stringValue ?? "system",
                  speaker: o["speaker"]?.stringValue, text: text,
                  status: Status(rawValue: o["status"]?.stringValue ?? "") ?? .pending,
                  layer: o["layer"]?.stringValue ?? "heuristic", answer: o["answer"]?.stringValue,
                  answeredBy: o["answered_by"]?.stringValue)
    }

    public static func list(_ value: JSONValue?) -> [MeetingQuestion] {
        guard case .array(let items)? = value else { return [] }
        return items.compactMap(MeetingQuestion.init)
    }

    /// Для показа: сначала открытые — без ответа и ещё не разобранные, потом отвеченные;
    /// внутри каждой группы — по времени.
    public static func openFirst(_ items: [MeetingQuestion]) -> [MeetingQuestion] {
        items.filter { $0.status != .answered } + items.filter { $0.status == .answered }
    }

    /// Новые и обновлённые из ответа движка — в список по `id`, порядок по времени.
    public static func merge(_ current: [MeetingQuestion], _ incoming: [MeetingQuestion]) -> [MeetingQuestion] {
        var result = current
        for item in incoming {
            if let index = result.firstIndex(where: { $0.id == item.id }) { result[index] = item } else { result.append(item) }
        }
        return result.sorted { $0.at < $1.at }
    }

    /// Журнал из файла `questions.json` папки встречи.
    public static func load(folder: URL) -> [MeetingQuestion] {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(fileName)),
              let value = try? JSONDecoder().decode(JSONValue.self, from: data),
              case .object(let o) = value else { return [] }
        return list(o["items"])
    }

    public static let fileName = "questions.json"
}

// MARK: - M9: подсказка

public struct MeetingHint: Equatable, Sendable, Identifiable {
    public enum Kind: String, Sendable { case meeting, source, glossary }

    public var id: String
    public var question: String
    /// Ответ словами — только от локальной модели; иначе nil и карточка показывает фрагмент.
    public var answer: String?
    public var snippet: String?
    public var kind: Kind
    public var title: String
    public var path: String?
    public var line: Int?
    public var meeting: String?
    public var at: Double?
    public var turn: Int?
    /// Ещё 0–2 источника и термин словаря — строкой «откуда ещё».
    public var more: [String]

    public init(id: String, question: String, answer: String? = nil, snippet: String? = nil, kind: Kind, title: String,
                path: String? = nil, line: Int? = nil, meeting: String? = nil, at: Double? = nil, turn: Int? = nil,
                more: [String] = []) {
        self.id = id; self.question = question; self.answer = answer; self.snippet = snippet; self.kind = kind
        self.title = title; self.path = path; self.line = line; self.meeting = meeting; self.at = at; self.turn = turn
        self.more = more
    }

    /// Ответ `meeting_hint`; nil — ничего не нашлось.
    public init?(id: String, payload: [String: JSONValue]) {
        guard payload["status"]?.stringValue == "found" else { return nil }
        let question = payload["question"]?.stringValue ?? ""
        var more: [String] = []
        if case .array(let items)? = payload["more"] {
            for case .object(let o) in items { if let title = o["title"]?.stringValue { more.append(title) } }
        }
        var glossary: [[String: JSONValue]] = []
        if case .array(let items)? = payload["glossary"] {
            for case .object(let o) in items { glossary.append(o) }
        }
        if case .object(let source)? = payload["source"] {
            let kind: Kind = source["kind"]?.stringValue == "meeting" ? .meeting : .source
            self.init(id: id, question: question, answer: payload["answer"]?.stringValue,
                      snippet: payload["snippet"]?.stringValue ?? source["snippet"]?.stringValue,
                      kind: kind, title: source["title"]?.stringValue ?? "",
                      path: source["path"]?.stringValue, line: source["line"]?.intValue,
                      meeting: source["meeting"]?.stringValue, at: source["at"]?.doubleValue,
                      turn: source["turn"]?.intValue,
                      more: more + glossary.compactMap { Self.glossaryLabel($0) })
        } else if let first = glossary.first, let term = first["term"]?.stringValue {
            self.init(id: id, question: question, kind: .glossary, title: term, path: first["path"]?.stringValue,
                      line: first["line"]?.intValue,
                      more: glossary.dropFirst().compactMap { Self.glossaryLabel($0) })
        } else {
            return nil
        }
    }

    private static func glossaryLabel(_ o: [String: JSONValue]) -> String? {
        guard let term = o["term"]?.stringValue else { return nil }
        let file = (o["path"]?.stringValue).map { URL(fileURLWithPath: $0).lastPathComponent } ?? ""
        let line = o["line"]?.intValue.map { ":\($0)" } ?? ""
        return file.isEmpty ? term : "\(term) — \(file)\(line)"
    }

    /// Подпись ссылки: «licenses.md:3», «Встреча «Синк» · 12:34», термин — «README.md:3».
    public var sourceLabel: String {
        switch kind {
        case .meeting:
            return at.map { "\(title) · \(LiveTranscript.clock($0))" } ?? title
        case .source, .glossary:
            let file = path.map { URL(fileURLWithPath: $0).lastPathComponent } ?? title
            return line.map { "\(file):\($0)" } ?? file
        }
    }
}

/// Карточки не мешают (M9): не чаще одной за `interval` секунд; закрытая не возвращается.
public struct HintThrottle: Equatable, Sendable {
    public static let interval: Double = 20
    public private(set) var lastShown: Double?
    public init() {}

    public func allows(at now: Double) -> Bool {
        guard let lastShown else { return true }
        return now - lastShown >= Self.interval
    }

    public mutating func shown(at now: Double) { lastShown = now }
}

/// На какие вопросы искать подсказку: только встреча (не диктовка), включено в настройках,
/// вопрос собеседников — свой вопрос подсказка не нужна.
public enum HintPolicy {
    public static func wants(_ question: MeetingQuestion, settings: MeetingAssistSettings, recording: Bool) -> Bool {
        recording && settings.hints && question.track == "system"
    }
}

// MARK: - W26: кадры окна звонка

/// Можно ли снять кадр сейчас. Порядок проверок — от самого строгого запрета.
public enum FrameDecision: Equatable, Sendable {
    case capture
    /// Согласия на эту встречу нет — переключатель выключен (по умолчанию).
    case noConsent
    case textOnly
    /// Нет разрешения «Запись экрана»: запрос — только по кнопке или переключателю пользователя.
    case noPermission

    /// Встреча «только на этом Mac» кадрам не мешает: они, как и расшифровка, остаются здесь.
    public static func decide(consent: Bool, textOnly: Bool, permission: Bool) -> FrameDecision {
        if !consent { return .noConsent }
        if textOnly { return .textOnly }
        if !permission { return .noPermission }
        return .capture
    }
}

/// Какое окно снимать. Чужое окно в слайдах хуже пропущенного слайда: нет уверенности, что в окне
/// звонок, — не снимаем ничего (2027-01-02: пока Телемост был на другом рабочем столе, снимался
/// мессенджер рядом).
public enum CallWindow {
    public enum Kind: Equatable, Sendable {
        /// Приложение для встреч (Zoom, Телемост): его окно и есть звонок.
        case meeting
        /// Мессенджер со звонками. Его окно снимается, только пока звонок слышно именно в нём: отличить
        /// окно звонка от переписки удаётся не всегда, об этом человека предупреждают (`showsChats`).
        case messenger
        /// Браузер: звонок — только окно, где сейчас открыта вкладка звонка.
        case browser
    }

    /// Звуковой процесс известного приложения.
    public struct App: Equatable, Sendable {
        public var name: String
        public var kind: Kind
        public var input: Bool
        public var output: Bool
        public init(name: String, kind: Kind, input: Bool, output: Bool) {
            self.name = name; self.kind = kind; self.input = input; self.output = output
        }
    }

    public struct Window: Equatable, Sendable {
        public var id: UInt32
        public var app: String
        public var title: String
        public var area: Double
        /// false — окно свёрнуто или на другом рабочем столе.
        public var onScreen: Bool
        public init(id: UInt32, app: String, title: String, area: Double, onScreen: Bool) {
            self.id = id; self.app = app; self.title = title; self.area = area; self.onScreen = onScreen
        }
    }

    /// Приложение звонка. `current` — чьё окно уже снимали в этой встрече: пока оно звучит, звонок его,
    /// даже если микрофон взял кто-то ещё (голосовое в мессенджере) или его отпустили кнопкой «без звука».
    public static func app(_ apps: [App], current: String?) -> App? {
        let own = apps.filter { $0.name == current }
        let inputs = apps.filter(\.input)
        return own.first(where: \.input)
            ?? inputs.first { $0.kind == .meeting }
            ?? own.first(where: \.output)
            ?? apps.first { $0.kind == .meeting && $0.output }
            // Рядом микрофон держит браузер: голосовое в мессенджере не должно перебить звонок во вкладке.
            ?? inputs.first { $0.kind == .browser }
            ?? inputs.first
    }

    /// Окно звонка среди окон приложения, в том числе на другом рабочем столе. `remembered` — окно,
    /// которое уже снимали: уйдя на другой стол, звонок оставляет на виду лишь маленькое окошко.
    public static func pick(_ windows: [Window], app: App, remembered: UInt32?) -> Window? {
        if app.kind == .messenger {
            // Голосовое сообщение — только микрофон, звонок — микрофон и звук вместе.
            guard app.input && app.output else { return nil }
            let own = windows.filter { $0.app == app.name }
            let calls = own.filter { isCall($0.title, kind: .messenger) }
            let pool = calls.isEmpty ? own : calls
            // Окно звонка открывается позже главного, а номера окон растут: берём самое новое.
            let visible = pool.filter(\.onScreen).max { $0.id < $1.id }
            // Маленькое окошко вместо ушедшего на другой стол звонка. Только среди окон с заголовком звонка:
            // иначе запомненной могла оказаться переписка.
            if let known = calls.first(where: { $0.id == remembered }), let visible, visible.area < known.area / 2 {
                return known
            }
            return visible
                ?? pool.filter { !$0.title.isEmpty }.max { $0.id < $1.id }
        }
        let own = windows.filter { $0.app == app.name && isCall($0.title, kind: app.kind) }
        let visible = own.filter(\.onScreen).max { $0.area < $1.area }
        if let known = own.first(where: { $0.id == remembered }), visible.map({ $0.area < known.area / 2 }) ?? true {
            return known
        }
        // Невидимое окно без заголовка — служебное, а не звонок.
        return visible ?? own.filter { !$0.title.isEmpty }.max { $0.area < $1.area }
    }

    /// В кадр может попасть переписка: снимается окно мессенджера, про которое неизвестно, что это звонок.
    public static func showsChats(_ window: Window, app: App) -> Bool {
        app.kind == .messenger && !isCall(window.title, kind: .messenger)
    }

    /// Почему снимать нечего: `app` — название приложения звонка.
    public enum Missing: Equatable, Hashable, Sendable {
        /// Звонка в известном приложении не слышно.
        case noCall
        /// В браузере открыта не вкладка звонка — или сервис Mostik не знает.
        case tab(app: String)
        /// Мессенджер: по звуку не понять, что звонок именно в нём.
        case messenger(app: String)
        /// Звонок в мессенджере, но снимать окно с перепиской человек не разрешал.
        case chats(app: String)
        /// Приложение для встреч звучит, а окна нет.
        case window(app: String)
    }

    public static func missing(_ app: App?) -> Missing {
        guard let app else { return .noCall }
        switch app.kind {
        case .browser: return .tab(app: app.name)
        case .messenger: return .messenger(app: app.name)
        case .meeting: return .window(app: app.name)
        }
    }

    /// Может ли в окне с таким заголовком идти звонок.
    public static func isCall(_ title: String, kind: Kind) -> Bool {
        let lower = title.lowercased().trimmingCharacters(in: .whitespaces)
        switch kind {
        case .meeting:
            // Главные окна Zoom и Teams: там переписка и календарь, встреча — в отдельном окне.
            let section = lower.components(separatedBy: " | ").first ?? lower
            if lower.contains("microsoft teams") && teamsSections.contains(section) { return false }
            return lower != "zoom workplace"
        case .messenger:
            return messengerCalls.contains { lower.hasPrefix($0) }
        case .browser:
            return CallServiceName.name(windowTitles: [title]) != nil
        }
    }

    static let teamsSections: Set<String> = ["chat", "чат", "activity", "действия", "calendar", "календарь", "teams",
                                             "команды", "calls", "звонки", "files", "файлы", "microsoft teams"]
    static let messengerCalls = ["huddle", "хадл", "video call", "voice call", "video chat", "voice chat",
                                 "видеозвонок", "аудиозвонок", "видеочат"]
}

/// Заметная смена кадра по уменьшенной копии в оттенках серого (`thumbWidth` × `thumbHeight`).
///
/// Кадр сохраняется, если он (1) заметно отличается от последнего сохранённого и (2) устоялся —
/// почти не изменился с прошлого взгляда. Ячейки, которые меняются раз за разом, — видео лиц:
/// они не мешают кадру устояться и сами сменой слайда не считаются.
///
/// Мелкой смене и смене на кадре с видео одной картинки мало: так выглядит и повернувшееся лицо.
/// Там решает текст: на новом слайде он другой, у лиц — те же имена (`accept`).
public struct FrameDelta: Equatable, Sendable {
    public static let thumbWidth = 96
    public static let thumbHeight = 54
    /// Ячейка «изменилась», если яркость сдвинулась больше чем на столько из 255.
    public static let cellThreshold = 20
    /// Доля изменившихся ячеек, начиная с которой кадр — новый. Слайды на одном шаблоне делят фон,
    /// шапку и поля: меняется только текст.
    public static let changed = 0.04
    /// Доля, начиная с которой смена очевидна и без сверки текста, — если по кадру не гуляет видео.
    public static let obvious = 0.15
    /// Доля, которая сменилась за один взгляд, а потом замерла: так меняется картинка на весь слайд,
    /// даже когда слайды листают быстро. Лица так разом не двигаются.
    public static let jump = 0.30
    /// Доля часто меняющихся ячеек, начиная с которой по кадру гуляет видео.
    public static let busy = 0.15
    /// Доля, до которой кадр считается устоявшимся.
    public static let stable = 0.10
    /// Больше кадров за встречу не снимаем.
    public static let maxFrames = 300

    public enum Verdict: Equatable, Sendable {
        case skip
        /// Смена очевидна.
        case fresh
        /// Похоже на смену: сохранять, только если текст стал другим.
        case checkText
    }

    /// Последний кадр, который сочли сменой: с ним сравнивается следующий.
    public private(set) var base: [UInt8]?
    public private(set) var previous: [UInt8]?
    public private(set) var count = 0
    /// По ячейке: менялась ли она в каждый из последних 16 взглядов, младший бит — последний.
    private var history: [UInt16] = []
    private var text = ""
    /// После последнего кадра был взгляд, за который сменилось не меньше `jump`.
    private var jumped = false

    public init() {}

    /// Доля ячеек, где яркость разошлась сильнее порога. Разные размеры — «всё другое».
    public static func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 1 }
        var changed = 0
        for i in 0..<a.count where differs(a[i], b[i]) { changed += 1 }
        return Double(changed) / Double(a.count)
    }

    private static func differs(_ a: UInt8, _ b: UInt8) -> Bool { abs(Int(a) - Int(b)) > cellThreshold }

    /// Видео меняется взгляд за взглядом; смена слайда — один раз, потом ячейка стоит.
    private static func isVideo(_ history: UInt16) -> Bool {
        (history & (history << 1)).nonzeroBitCount >= 2
    }

    /// Часто меняется, хоть и не подряд: лицо то замрёт, то повернётся — или слайды листают быстро.
    /// Такую ячейку не отбрасываем, но одной картинке тут не верим.
    private static func isLively(_ history: UInt16) -> Bool { history.nonzeroBitCount >= 2 }

    /// Очередной взгляд на окно. Не `skip` — распознать текст кадра и спросить `accept`.
    public mutating func observe(_ thumbnail: [UInt8]) -> Verdict {
        defer { previous = thumbnail }
        guard count < Self.maxFrames, !thumbnail.isEmpty else { return .skip }
        guard let previous, previous.count == thumbnail.count else { history = []; return .skip }
        if history.count != thumbnail.count { history = Array(repeating: 0, count: thumbnail.count) }
        let known = base?.count == thumbnail.count ? base : nil
        var video = 0, lively = 0, moving = 0, fresh = 0
        for i in 0..<thumbnail.count {
            let moved = Self.differs(previous[i], thumbnail[i])
            history[i] = history[i] << 1 | (moved ? 1 : 0)
            if Self.isLively(history[i]) { lively += 1 }
            if Self.isVideo(history[i]) { video += 1 } else if moved { moving += 1 }
            else if known.map({ Self.differs($0[i], thumbnail[i]) }) ?? true { fresh += 1 }
        }
        let total = Double(thumbnail.count), still = total - Double(video)
        if Double(moving) / total >= Self.jump { jumped = true }
        guard still > 0, Double(moving) / still <= Self.stable else { return .skip }
        let share = Double(fresh) / total
        guard share >= Self.changed else { return .skip }
        let first = base == nil
        base = thumbnail
        let calm = Double(lively) / total <= Self.busy || (jumped && Double(moving) / total < 0.01)
        jumped = false
        return first || (share >= Self.obvious && calm) ? .fresh : .checkText
    }

    /// Сохранить ли кадр, когда его текст распознан.
    public mutating func accept(_ verdict: Verdict, text: String) -> Bool {
        guard verdict != .skip, count < Self.maxFrames,
              verdict == .fresh || Self.textChanged(from: self.text, to: text) else { return false }
        self.text = text
        count += 1
        return true
    }

    /// Другой ли это слайд по словам. Часы и таймер звонка не в счёт; пара слов — ошибка распознавания
    /// или имя нового говорящего.
    public static func textChanged(from old: String, to new: String) -> Bool {
        func words(_ text: String) -> Set<String> {
            Set(text.lowercased().split { !($0.isLetter || $0.isNumber || $0 == ":") }.map(String.init)
                .filter { $0.count > 1 && !$0.contains(":") })
        }
        let a = words(old), b = words(new)
        let different = a.symmetricDifference(b).count
        return different >= 5 && Double(different) >= 0.15 * Double(a.union(b).count)
    }

    /// Имя файла кадра — время от начала встречи: `001235.jpg` = 00:12:35.
    public static func fileName(at seconds: Double) -> String {
        let total = max(0, SafeInt.clamp(seconds))
        return String(format: "%02d%02d%02d.jpg", total / 3600, (total % 3600) / 60, total % 60)
    }

    public static let folderName = "frames"
}

/// Запись кадра на диск: картинка и рядом её текст. Пометка «только на этом Mac» кадр не трогает —
/// облаку и агентам его текст не отдаёт движок, по пути в папке встречи (`privacy.drop_sensitive`).
public enum FrameStore {
    /// Текст кадра рядом с ним: `<кадр>.ocr.txt`.
    public static func sidecar(for image: URL) -> URL {
        image.deletingLastPathComponent().appendingPathComponent(image.lastPathComponent + ".ocr.txt")
    }

    /// true — кадр записан (текст рядом — если распознался).
    @discardableResult
    public static func save(to url: URL, write: (URL) -> Bool, ocr: (URL) -> String) -> Bool {
        guard write(url) else { return false }
        try? ocr(url).write(to: sidecar(for: url), atomically: true, encoding: .utf8)
        return true
    }
}

/// Почему у встречи нет слайдов или части слайдов — для строки на её странице. Пишется в манифест в конце записи.
public struct SlidesMissed: Equatable, Sendable {
    public static let manifestKey = "slides_missed"
    /// Мессенджер, чьё окно снималось: в слайдах может быть переписка. Строка в манифесте.
    public static let chatKey = "slides_chat_app"
    /// Короче — не пропажа: окно искали в начале звонка или на миг открыли другую вкладку.
    public static let minimum: Double = 60

    public var reason: CallWindow.Missing
    public var seconds: Double

    public init(reason: CallWindow.Missing, seconds: Double) { self.reason = reason; self.seconds = seconds }

    /// Самая долгая причина, о которой стоит сказать. Звонка не было (офлайн-встреча) — слайдов никто и не ждал.
    public init?(tally: [CallWindow.Missing: Int], interval: Double) {
        let worst = tally.filter { $0.key != .noCall }.max { $0.value < $1.value }
        guard let worst, Double(worst.value) * interval >= Self.minimum else { return nil }
        self.init(reason: worst.key, seconds: Double(worst.value) * interval)
    }

    public var manifestValue: [String: Any] {
        switch reason {
        case .noCall: return ["reason": "no_call", "seconds": seconds]
        case .tab(let app): return ["reason": "tab", "app": app, "seconds": seconds]
        case .messenger(let app): return ["reason": "messenger", "app": app, "seconds": seconds]
        case .chats(let app): return ["reason": "chats", "app": app, "seconds": seconds]
        case .window(let app): return ["reason": "window", "app": app, "seconds": seconds]
        }
    }

    public init?(manifest: [String: Any]?) {
        guard let value = manifest?[Self.manifestKey] as? [String: Any], let app = value["app"] as? String,
              let seconds = (value["seconds"] as? NSNumber)?.doubleValue, seconds.isFinite, seconds > 0 else { return nil }
        switch value["reason"] as? String {
        case "tab": self.init(reason: .tab(app: app), seconds: seconds)
        case "messenger": self.init(reason: .messenger(app: app), seconds: seconds)
        case "chats": self.init(reason: .chats(app: app), seconds: seconds)
        case "window": self.init(reason: .window(app: app), seconds: seconds)
        default: return nil
        }
    }
}

/// Снятый слайд встречи: картинка и секунда записи — те же секунды, что у таймкодов реплик.
public struct MeetingSlide: Equatable, Identifiable, Sendable {
    public let url: URL
    public let at: Double
    public var id: URL { url }
    public init(url: URL, at: Double) { self.url = url; self.at = at }
}

/// Слайды готовой встречи из её папки `frames/` — для ленты на странице встречи.
public enum MeetingSlides {
    /// Секунда записи по имени кадра, обратное к `FrameDelta.fileName`; nil — файл не наш.
    public static func seconds(fileName: String) -> Double? {
        let name = fileName.lowercased()
        guard name.hasSuffix(".jpg") else { return nil }
        let digits = name.dropLast(4)
        guard digits.count >= 6, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
              let value = Int(digits) else { return nil }
        let minutes = value / 100 % 100, seconds = value % 100
        guard minutes < 60, seconds < 60 else { return nil }
        return Double(value / 10_000 * 3600 + minutes * 60 + seconds)
    }

    /// Слайды по времени. Папки нет или в ней нет кадров — пусто.
    public static func load(folder: URL) -> [MeetingSlide] {
        let frames = folder.appendingPathComponent(FrameDelta.folderName, isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: frames.path)) ?? []
        return names.compactMap { name in
            seconds(fileName: name).map { MeetingSlide(url: frames.appendingPathComponent(name), at: $0) }
        }.sorted { ($0.at, $0.url.lastPathComponent) < ($1.at, $1.url.lastPathComponent) }
    }

    /// Файлы слайда: картинка и её распознанный текст. Текст первым: сорвётся удаление — останется
    /// слайд, который можно удалить ещё раз, а не невидимый текст в поиске.
    public static func files(_ slide: MeetingSlide) -> [URL] {
        [FrameStore.sidecar(for: slide.url), slide.url].filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Слайд, который открыть вместо удалённого: следующий, у последнего — предыдущий.
    public static func neighbour(of url: URL, in slides: [MeetingSlide]) -> MeetingSlide? {
        guard let index = slides.firstIndex(where: { $0.url == url }) else { return nil }
        return index + 1 < slides.count ? slides[index + 1] : (index > 0 ? slides[index - 1] : nil)
    }

    /// Слайд, который был на экране в `position`: снятый последним к этой секунде.
    public static func index(at position: Double, in slides: [MeetingSlide]) -> Int? {
        slides.lastIndex { $0.at <= position + 0.05 }
    }
}

/// Папки для индекса подсказок встречи (M9): источники словаря и проект, выбранный вручную. Проект,
/// найденный по активному окну, не берём: он меняется с каждой диктовкой, и индекс перестраивался бы впустую.
public enum HintSources {
    public static func roots(settings: MostikSettings) -> [String] {
        var roots = settings.extraSources
        if let project = settings.codeProjectPath, !project.isEmpty, !roots.contains(project) {
            roots.append(project)
        }
        return roots
    }
}
