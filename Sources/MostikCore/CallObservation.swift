import Foundation

/// Чьё окно читает наблюдатель говорящих (`CallSpeakerObserver`). Раньше цель была «процесс, который
/// держит микрофон»: на вебинаре, где человек только слушает, микрофона не держит никто, а если
/// параллельно с Meet во вкладке микрофон держит Telegram, имена искались в Telegram и не находились.
///
/// Теперь кандидаты — приложения ВКС и браузеры, у которых идёт звук: держат микрофон или дольше
/// `listenHold` выводят звук (слушатель вебинара). Порядок:
/// 1. звонок, который выбрал детектор (`CallPrecedence`: известный клиент, браузер, похожее на звонок);
/// 2. остальные по тому же порядку видов — известный клиент, затем браузер; слушатель Teams или Slack
///    (`captionApps`) — после браузера: звук они выводят и без звонка (уведомления, голосовые, видео),
///    а окно, из которого читаются только субтитры, не должно перебивать вебинар Meet во вкладке;
/// 3. при равенстве — тот, кто держит микрофон;
/// 4. дальше — порядок процессов Core Audio.
/// Наблюдатель идёт по списку и берёт первое приложение, окно которого умеет читать: Telegram и
/// FaceTime пропускаются, и цель уходит к Meet во вкладке.
public enum CallObservation {
    /// Столько секунд подряд приложение выводит звук без микрофона — и это слушатель звонка, а не
    /// звук уведомления: иначе короткий звук простаивающего Zoom перетягивал бы цель с Meet.
    public static let listenHold: Double = 8

    /// Приложения, из окна которых читаются только субтитры: новый Teams (WebView2) и Slack (Electron,
    /// созвоны huddle). Признака звонка без микрофона у них нет — слушатель из них идёт после браузера.
    public static let captionApps: [(prefix: String, kind: CallCaptions.Kind)] = [
        ("com.microsoft.teams2", .teams), ("com.tinyspeck.slackmacgap", .slack),
    ]

    /// Почему приложение попало в список: звонок детектора, держит микрофон или только слушает
    /// (выводит звук дольше `listenHold`). Слушатель — самый слабый признак: вкладку с заголовком
    /// звонка и звук браузера из другой вкладки не отличить, поэтому канарейка пишет и это.
    public enum Via: String, Equatable, Sendable {
        case call, microphone, listener
    }

    public struct Pick: Equatable, Sendable {
        public var bundleID: String
        public var via: Via
        public init(bundleID: String, via: Via) { self.bundleID = bundleID; self.via = via }
    }

    /// Звуковой процесс известного приложения ВКС или браузера.
    public struct Candidate: Equatable, Sendable {
        /// Bundle id процесса (бывает хелпер: `com.google.Chrome.helper`).
        public var bundleID: String
        /// Приложение, которому принадлежит процесс (`CallObservation.family`): у клиентов ВКС — префикс
        /// справочника детектора (`us.zoom.`), у браузеров — bundle id запущенного браузера
        /// (`com.google.Chrome`, `com.google.Chrome.beta`). Хелперы одного приложения — один кандидат.
        public var family: String
        public var kind: CallPrecedence.Kind
        public var input: Bool
        public var output: Bool
        public init(bundleID: String, family: String, kind: CallPrecedence.Kind, input: Bool, output: Bool) {
            self.bundleID = bundleID; self.family = family; self.kind = kind; self.input = input; self.output = output
        }
    }

    /// Звонок по тому же правилу, что у детектора (`CallPrecedence`), когда детектор не подсказал:
    /// первый известный клиент с микрофоном, иначе первый браузер с микрофоном.
    public static func detected(_ candidates: [Candidate]) -> String? {
        CallPrecedence.pick(known: candidates.first { $0.kind == .known && $0.input }?.bundleID,
                            browser: candidates.first { $0.kind == .browser && $0.input }?.bundleID,
                            generic: nil)?.bundle
    }

    /// Приложение, которому принадлежит звуковой процесс: у браузера — самый длинный bundle id запущенного
    /// приложения, который является префиксом процесса (`com.google.Chrome.beta.helper` → Chrome Beta,
    /// а не обычный Chrome, хотя префикс справочника `com.google.Chrome` у них общий). У клиентов ВКС —
    /// префикс справочника: хелперы Zoom (`us.zoom.CptHost`) — тот же Zoom.
    public static func family(bundleID: String, prefix: String, kind: CallPrecedence.Kind,
                              runningApps: [String]) -> String {
        guard kind == .browser else { return prefix }
        let owner = runningApps
            .filter { $0.hasPrefix(prefix) && (bundleID == $0 || bundleID.hasPrefix($0 + ".")) }
            .max { $0.count < $1.count }
        return owner ?? prefix
    }

    /// Процесс `bundleID` принадлежит приложению `family`: `com.google.Chrome.helper` — Chrome,
    /// префикс с точкой на конце (`us.zoom.`) — как есть. Подходят и вложенные (`com.google.Chrome` для
    /// Chrome Beta) — из нескольких берётся самое длинное (`rank`).
    public static func belongs(_ bundleID: String, to family: String) -> Bool {
        if family.hasSuffix(".") { return bundleID.hasPrefix(family) }
        guard bundleID.hasPrefix(family) else { return false }
        return bundleID == family || bundleID.hasPrefix(family + ".")
    }

    /// Окно для кадров (`CallFrameSpeakers`): окно выбранной цели, а не приложения с микрофоном.
    /// С заголовком — окно с этим заголовком (вкладка браузера), без — самое большое окно процесса.
    public struct FrameWindow: Equatable, Sendable {
        public var pid: Int32
        public var title: String?
        /// Название встречи, если клиент его сказал: окно с таким заголовком — точно звонок, а не мессенджер рядом.
        public var meeting: String?
        public init(pid: Int32, title: String?, meeting: String? = nil) {
            self.pid = pid; self.title = title; self.meeting = meeting
        }

        public struct Window: Equatable, Sendable {
            public var pid: Int32
            public var title: String?
            public var width: Double
            public var height: Double
            /// false — окно на другом рабочем столе или свёрнуто.
            public var onScreen: Bool
            public init(pid: Int32, title: String?, width: Double, height: Double, onScreen: Bool = true) {
                self.pid = pid; self.title = title; self.width = width; self.height = height; self.onScreen = onScreen
            }
        }

        /// Номер подходящего окна в списке; окна других процессов не берутся никогда.
        /// `named` — окно, на котором уже находили плашки с именами: пока оно есть, звонок в нём.
        public func pick(_ windows: [Window], named: Int? = nil) -> Int? {
            let own = windows.indices.filter { windows[$0].pid == pid }
            func largest(_ pool: [Int]) -> Int? {
                pool.max { windows[$0].width * windows[$0].height < windows[$1].width * windows[$1].height }
            }
            if let title {
                let same = own.filter { windows[$0].title == title }
                return same.first { windows[$0].onScreen } ?? same.first
            }
            if let meeting, let named = largest(own.filter { windows[$0].title == meeting }) { return named }
            if let named, own.contains(named) { return named }
            // Главное окно Zoom — переписка и календарь, не звонок.
            let calls = own.filter { CallWindow.isCall(windows[$0].title ?? "", kind: .meeting) }
            // Невидимое окно без заголовка — служебное.
            return largest(calls.filter { windows[$0].onScreen })
                ?? largest(calls.filter { windows[$0].title?.isEmpty == false })
        }
    }

    /// Порядок с памятью: сколько приложение уже выводит звук без микрофона.
    public struct Order: Equatable, Sendable {
        private var outputSince: [String: Double] = [:]

        public init() {}

        /// Кандидаты по порядку выбора; на приложение — один bundle id (процесс с микрофоном, если есть).
        /// `detected` — bundle id звонка от детектора; nil — выбрать по тому же правилу из кандидатов.
        public mutating func rank(_ candidates: [Candidate], detected: String?, at t: Double) -> [String] {
            ranked(candidates, detected: detected, at: t).map(\.bundleID)
        }

        /// То же, что `rank`, с причиной выбора каждого приложения.
        public mutating func ranked(_ candidates: [Candidate], detected: String?, at t: Double) -> [Pick] {
            struct App { var bundleID: String; var family: String; var kind: CallPrecedence.Kind
                         var input: Bool; var output: Bool; var index: Int }
            var apps: [App] = []
            for (index, item) in candidates.enumerated() where item.input || item.output {
                if let at = apps.firstIndex(where: { $0.family == item.family }) {
                    if item.input, !apps[at].input { apps[at].bundleID = item.bundleID }
                    apps[at].input = apps[at].input || item.input
                    apps[at].output = apps[at].output || item.output
                } else {
                    apps.append(App(bundleID: item.bundleID, family: item.family, kind: item.kind,
                                    input: item.input, output: item.output, index: index))
                }
            }
            var since: [String: Double] = [:]
            for app in apps where app.output && !app.input { since[app.family] = outputSince[app.family] ?? t }
            outputSince = since
            let call = detected ?? CallObservation.detected(candidates)
            let eligible = apps.filter { app in
                app.input || (since[app.family].map { t - $0 >= CallObservation.listenHold } ?? false)
            }
            func kindRank(_ app: App, isCall: Bool) -> Int {
                switch app.kind {
                case .known:
                    let captionsOnly = CallObservation.captionApps.contains { app.bundleID.hasPrefix($0.prefix) }
                    return captionsOnly && !isCall && !app.input ? 2 : 0
                case .browser: return 1
                case .generic: return 3
                }
            }
            // Приложение звонка — то, чьё семейство точнее всех покрывает bundle id звонка: Chrome Beta,
            // а не обычный Chrome, хотя `com.google.Chrome` — тоже префикс.
            let callFamily = call.flatMap { call in
                apps.filter { $0.bundleID == call || CallObservation.belongs(call, to: $0.family) }
                    .max { $0.family.count < $1.family.count }?.family
            }
            func key(_ app: App) -> (Int, Int, Int, Int) {
                let isCall = callFamily == app.family
                return (isCall ? 0 : 1, kindRank(app, isCall: isCall), app.input ? 0 : 1, app.index)
            }
            return eligible.sorted { key($0) < key($1) }.map { app in
                Pick(bundleID: app.bundleID, via: callFamily == app.family ? .call : (app.input ? .microphone : .listener))
            }
        }
    }
}

/// «Канарейка» селекторов (VKS-3) в манифесте встречи, ключ `call_canary`: какой клиент и какой его
/// версии читал наблюдатель, по какому набору селекторов и сколько нашёл. Ноль плиток при сотнях
/// снимков — признак того, что клиент обновился и селекторы молча перестали совпадать.
public struct CallCanary: Equatable, Sendable {
    public struct Client: Equatable, Sendable {
        public var bundleID: String?
        public var version: String?
        /// Почему наблюдатель взял это окно (`CallObservation.Via`): `listener` — звонка детектора и
        /// микрофона нет, только звук. Ноль плиток у слушателя — скорее не звонок, а не сломанные селекторы.
        public var via: String?
        /// Клиент реестра `CallSelectors`; nil — читатель не берёт строк из реестра (десктопный Телемост).
        public var selectorSet: String?
        /// Языки реестра, давшие значения этому клиенту.
        public var locales: [String] = []
        /// Сколько раз прочитано окно.
        public var snapshots = 0
        /// Больше всего плиток (подписей участников) в одном снимке.
        public var tilesMax = 0
        public var snapshotsWithTiles = 0
        /// Снимков с пометкой «говорит» у кого-то.
        public var snapshotsWithActive = 0
        /// Снимков, где плитки нашлись только на кадре окна (`NamePlates`), а не по селекторам реестра.
        public var snapshotsWithFrameTiles = 0
        /// Снимков, где «говорит» видно только по рамке на кадре.
        public var snapshotsWithFrameActive = 0
        /// Снимков, где нашёлся контейнер субтитров.
        public var snapshotsWithCaptions = 0
        /// Реплик субтитров, дописанных в `speaker-captions.jsonl`.
        public var captionEvents = 0
        public var firstAt: Double?
        public var lastAt: Double?
    }

    public var selectors: CallSelectors
    public private(set) var clients: [String: Client] = [:]

    public init(selectors: CallSelectors = .current) { self.selectors = selectors }

    /// Набор селекторов реестра по источнику наблюдателя (`speaker-timeline.jsonl → source`).
    public static func selectorSet(source: String) -> CallSelectors.Client? {
        switch source {
        case "zoom": return .zoom
        case "meet": return .meet
        case "telemost": return .telemostWeb
        case "teams": return .teams
        case "slack": return .slack
        default: return nil
        }
    }

    /// Наблюдатель взялся за клиент: версия приложения и набор селекторов.
    public mutating func attach(source: String, bundleID: String?, version: String?, via: CallObservation.Via? = nil) {
        var client = clients[source] ?? Client()
        client.bundleID = bundleID ?? client.bundleID
        client.version = version ?? client.version
        client.via = via?.rawValue ?? client.via
        let set = Self.selectorSet(source: source)
        client.selectorSet = set?.rawValue
        client.locales = set.map(selectors.locales) ?? []
        clients[source] = client
    }

    /// Снимок окна: плиток и есть ли говорящий — по дереву Accessibility, то есть по селекторам реестра,
    /// до слияния с кадром; `frameTiles` и `frameActive` — что добавил кадр окна поверх (`NamePlates.merge`).
    /// Кадр считается отдельно: иначе при сломанных селекторах плитки с кадра скрыли бы поломку.
    public mutating func snapshot(source: String, tiles: Int, active: Bool, frameTiles: Int = 0, frameActive: Bool = false,
                                  captions: Bool, at: Double) {
        var client = clients[source] ?? Client()
        if client.selectorSet == nil, client.snapshots == 0 { client.selectorSet = Self.selectorSet(source: source)?.rawValue }
        client.snapshots += 1
        client.tilesMax = max(client.tilesMax, tiles)
        if tiles > 0 { client.snapshotsWithTiles += 1 }
        if active { client.snapshotsWithActive += 1 }
        if frameTiles > 0 { client.snapshotsWithFrameTiles += 1 }
        if frameActive { client.snapshotsWithFrameActive += 1 }
        if captions { client.snapshotsWithCaptions += 1 }
        client.firstAt = client.firstAt ?? at
        client.lastAt = at
        clients[source] = client
    }

    public mutating func captionEvents(source: String, count: Int) {
        guard count > 0 else { return }
        clients[source, default: Client()].captionEvents += count
    }

    /// Значение `call_canary` для манифеста.
    public var manifestValue: [String: Any] {
        var out: [String: Any] = [:]
        for (source, client) in clients {
            var value: [String: Any] = [
                "selector_set": client.selectorSet ?? NSNull(),
                "locales": client.locales,
                "snapshots": client.snapshots,
                "tiles_max": client.tilesMax,
                "snapshots_with_tiles": client.snapshotsWithTiles,
                "snapshots_with_active": client.snapshotsWithActive,
                "snapshots_with_frame_tiles": client.snapshotsWithFrameTiles,
                "snapshots_with_frame_active": client.snapshotsWithFrameActive,
                "snapshots_with_captions": client.snapshotsWithCaptions,
                "caption_events": client.captionEvents,
            ]
            if let bundle = client.bundleID { value["bundle_id"] = bundle }
            if let version = client.version { value["version"] = version }
            if let via = client.via { value["via"] = via }
            if let first = client.firstAt { value["first_at_seconds"] = (first * 100).rounded() / 100 }
            if let last = client.lastAt { value["last_at_seconds"] = (last * 100).rounded() / 100 }
            out[source] = value
        }
        return ["selectors": selectors.manifestValue, "clients": out]
    }

    public static let manifestKey = "call_canary"

    /// Записать в манифест, заменив прежнее значение целиком: у продолженной встречи (REC-6) новый
    /// наблюдатель начинает счёт с нуля, и слияние по ключам смешало бы части.
    public func write(to folder: URL) {
        MeetingFolder.update(folder, [Self.manifestKey: manifestValue], replacing: [Self.manifestKey])
    }
}
