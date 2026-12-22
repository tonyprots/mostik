import Foundation

/// Звонок в приложении, которого нет в списке ВКС (VKS-8). `MeetingDetector` знает клиентов по bundle id,
/// а отечественных (Контур.Толк, SaluteJazz, МТС Линк, DION, TrueConf…) и новых в этом списке нет.
/// Общий признак: процесс держит микрофон и одновременно выводит звук дольше `holdSeconds` — так ведёт
/// себя приложение звонка, а не диктовка (только вход) и не плеер (только вывод).
///
/// Решение только «похоже на звонок»: дальше та же политика, что у известных клиентов, — через
/// `CallSuggestion.delay` предложение записать, без автостарта.
public struct ProbableCall: Equatable, Sendable {
    /// 15 с: короче — голосовое сообщение в мессенджере с проигрыванием похоже на звонок; длиннее —
    /// вместе с `CallSuggestion.delay` предложение придёт через полминуты, когда разговор уже идёт.
    public static let holdSeconds: Double = 15

    /// Процесс Core Audio на этом опросе.
    public struct Seen: Equatable, Sendable {
        public var bundleID: String
        public var input: Bool
        public var output: Bool
        public init(bundleID: String, input: Bool, output: Bool) {
            self.bundleID = bundleID; self.input = input; self.output = output
        }
    }

    /// Не звонки, хотя держат микрофон и бывают со звуком: сам Mostik (его процесс исключён по pid, но
    /// его хелперы — нет), диктовки, которые Mostik знает по импорту словаря (Handy, Wispr Flow), и
    /// похожие (Superwhisper, MacWhisper), системные распознавание речи и Siri, диктофон.
    /// Сверяем подстрокой в bundle id без регистра: точные id у диктовок меняются от версии к версии.
    public static let excludedFragments = [
        "mostik", "handy", "wispr", "superwhisper", "macwhisper", "whisper",
        "speechrecognition", "corespeech", "dictation", "siri", "assistant", "voicememos",
    ]

    public static func isExcluded(_ bundleID: String) -> Bool {
        let lower = bundleID.lowercased()
        return lower.isEmpty || excludedFragments.contains { lower.contains($0) }
    }

    /// С какого момента процесс держит вход и выход одновременно, по bundle id.
    public private(set) var since: [String: Double] = [:]

    public init() {}

    /// Опрос детектора. `known` — bundle id, которые детектор узнал сам (известные ВКС и браузеры):
    /// их здесь не считаем. Возвращает bundle id похожего на звонок процесса (дольше всех) или nil.
    public mutating func feed(_ seen: [Seen], at t: Double, known: (String) -> Bool) -> String? {
        var next: [String: Double] = [:]
        for item in seen where item.input && item.output && !known(item.bundleID) && !Self.isExcluded(item.bundleID) {
            next[item.bundleID] = since[item.bundleID] ?? t
        }
        since = next
        return next.filter { t - $0.value >= Self.holdSeconds }
            .min { $0.value < $1.value || ($0.value == $1.value && $0.key < $1.key) }?.key
    }
}

/// Кто звонок, когда микрофон держат сразу несколько (VKS-8, REC-5). Порядок: известный клиент ВКС,
/// затем браузер с микрофоном, и только потом приложение не из списка. Звонок в браузере не должен
/// уступать утилите, которая просто держит вход и выход (Audio Hijack, Loopback, OBS с мониторингом,
/// DAW): иначе tap системной дорожки встал бы на её процессы, а собеседники из вкладки не записались бы.
public enum CallPrecedence {
    public enum Kind: Equatable, Sendable { case known, browser, generic }

    /// Bundle id звонка и его вид; nil — звонка нет.
    public static func pick(known: String?, browser: String?, generic: String?) -> (bundle: String, kind: Kind)? {
        if let known { return (known, .known) }
        if let browser { return (browser, .browser) }
        if let generic { return (generic, .generic) }
        return nil
    }
}

/// Имя сервиса звонка во вкладке браузера (VKS-8): детектор видит только «Google Chrome», а в манифест,
/// предложение записать и календарь лучше идёт «Google Meet» или «Контур.Толк». Источник — заголовки
/// окон браузера (заголовок окна — заголовок активной вкладки) и адреса, где их уже читает AX-код.
public enum CallServiceName {
    /// Хост → сервис. Порядок важен: более узкие хосты выше.
    static let hosts: [(String, String, String)] = [
        ("meet.google.com", "Google Meet", "Google Meet"),
        ("telemost", "Телемост", "Telemost"),
        ("zoom.us", "Zoom", "Zoom"), ("zoom.com", "Zoom", "Zoom"),
        ("teams.microsoft.com", "Microsoft Teams", "Microsoft Teams"), ("teams.live.com", "Microsoft Teams", "Microsoft Teams"),
        ("salutejazz", "SaluteJazz", "SaluteJazz"), ("jazz.sber", "SaluteJazz", "SaluteJazz"),
        ("ktalk", "Контур.Толк", "Kontur.Talk"),
        ("mts-link", "МТС Линк", "MTS Link"),
        ("dion.vc", "DION", "DION"),
        ("vk.com/call", "VK Звонки", "VK Calls"), ("calls.vk.com", "VK Звонки", "VK Calls"),
        ("trueconf", "TrueConf", "TrueConf"),
        ("webex.com", "Webex", "Webex"),
        ("whereby.com", "Whereby", "Whereby"),
        ("meet.jit.si", "Jitsi Meet", "Jitsi Meet"),
    ]

    /// Слова в заголовке вкладки → сервис (заголовок без адреса: «Meet – abc-defg-hij», «Телемост»).
    static let titles: [(String, String, String)] = [
        ("meet -", "Google Meet", "Google Meet"), ("meet –", "Google Meet", "Google Meet"),
        ("google meet", "Google Meet", "Google Meet"),
        ("телемост", "Телемост", "Telemost"), ("telemost", "Телемост", "Telemost"),
        ("контур.толк", "Контур.Толк", "Kontur.Talk"), ("kontur.talk", "Контур.Толк", "Kontur.Talk"),
        ("salutejazz", "SaluteJazz", "SaluteJazz"), ("sber jazz", "SaluteJazz", "SaluteJazz"),
        ("мтс линк", "МТС Линк", "MTS Link"), ("mts link", "МТС Линк", "MTS Link"),
        ("vk звонки", "VK Звонки", "VK Calls"), ("vk calls", "VK Звонки", "VK Calls"),
        ("microsoft teams", "Microsoft Teams", "Microsoft Teams"),
        ("zoom meeting", "Zoom", "Zoom"),
        ("webex", "Webex", "Webex"),
        ("trueconf", "TrueConf", "TrueConf"),
    ]

    /// Сервис по адресу страницы или заголовку окна. Адреса проверяются раньше заголовков: заголовок
    /// задаёт сама страница, адрес — нет.
    public static func name(urls: [String] = [], windowTitles: [String] = [], russian: Bool = UIText.isRussian) -> String? {
        for url in urls {
            let lower = url.lowercased()
            if let hit = hosts.first(where: { lower.contains($0.0) }) { return russian ? hit.1 : hit.2 }
        }
        for title in windowTitles {
            let lower = title.lowercased()
            if let hit = hosts.first(where: { lower.contains($0.0) }) { return russian ? hit.1 : hit.2 }
            // «Meet – …» — только в начале: слово «meet» бывает в любом заголовке.
            if let hit = titles.first(where: { $0.0.hasPrefix("meet ") ? lower.hasPrefix($0.0) : lower.contains($0.0) }) {
                return russian ? hit.1 : hit.2
            }
        }
        return nil
    }
}
