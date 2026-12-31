import AppKit
import Foundation
import MostikCore

/// Sparkle 2 без линковки: фреймворк грузится из `Contents/Frameworks` в рантайме.
///
/// Так `swift build`, `swift run` и CI собираются без `vendor/sparkle` (бинарники Sparkle не в git),
/// а продовая сборка из `scripts/bundle.sh` кладёт фреймворк в бандл и получает обновления.
/// Контроллер — `SPUStandardUpdaterController`: стандартные окна Sparkle, проверка EdDSA-подписи.
/// Делегат — `SparkleUpdateGuard`: обновление с другим требованием подписи не ставится молча, перезапуск
/// ждёт конца записи. Проверка обновлений всегда включена (решение автора), выключателя нет.
///
/// Загрузка и установка — тоже сами (`SUAutomaticallyUpdate` в Info.plist): скачанное обновление ставится
/// в тихий момент (`QuietInstall`), при выходе или по кнопке «Обновить». Окно Sparkle само не выскакивает,
/// о новой версии говорит `UpdateNotice`. Снятая человеком галочка Sparkle «Автоматически загружать…» действует.
@MainActor
public final class SparkleUpdater {
    public private(set) var availability: UpdateAvailability
    /// Пункт «Проверить обновления…» есть только с настоящим адресом ленты (`UpdatePolicy.showsCheckForUpdates`).
    public let showsCheckItem: Bool
    private var controller: AnyObject?
    private var guardDelegate: SparkleUpdateGuard?

    public private(set) var notice = UpdateNotice.none {
        didSet { if notice != oldValue { onNotice(notice) } }
    }
    /// Прямо перед перезапуском: запомнить, что вернуть после него.
    public var onWillInstall: () -> Void = {}
    private let onNotice: (UpdateNotice) -> Void
    private let obstacle: (_ requested: Bool) -> QuietInstall.Obstacle?
    /// Чего ждёт скачанное обновление: в журнал — только при смене.
    private var waitingFor: QuietInstall.Obstacle?
    /// Скачанное обновление ждёт: версия и блок Sparkle «поставить и перезапустить».
    private var pending: (version: String, install: () -> Void)?
    private var requested = false
    private var installTimer: Timer?
    private var installStarted: Date?
    private var quietRetryAfter = Date.distantPast
    private var blocked: (title: String, body: String, download: URL?)?
    private static let pollSeconds: TimeInterval = 10
    /// Sparkle просит приложение выйти сразу; дольше — выход отменили или установщик не отозвался.
    private static let installTimeout: TimeInterval = 60

    /// `isBusy` — идёт запись, расшифровка или другая работа: перезапуск ждёт её конца.
    /// `obstacle` — что мешает перезапуститься сейчас (`QuietInstall.obstacle`), `nil` — ничего; `requested` — нажали «Обновить».
    public init(bundle: Bundle = .main, isBusy: @escaping () -> Bool = { false },
                obstacle: @escaping (_ requested: Bool) -> QuietInstall.Obstacle? = { _ in .work },
                onNotice: @escaping (UpdateNotice) -> Void = { _ in }) {
        self.obstacle = obstacle
        self.onNotice = onNotice
        let framework = bundle.privateFrameworksURL?.appendingPathComponent("Sparkle.framework")
        let present = framework.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        let feed = bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String
        showsCheckItem = UpdatePolicy.showsCheckForUpdates(feedURL: feed)
        availability = UpdatePolicy.availability(
            feedURL: feed,
            publicKey: bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
            frameworkPresent: present)
        // С заглушкой вместо ленты Sparkle не запускаем вовсе: ни вопроса про автопроверку, ни запросов в сеть.
        guard case .ready = availability, let framework else { return }
        let delegate = SparkleUpdateGuard(hostBundleURL: bundle.bundleURL, russian: Self.isRussian,
                                          isBusy: isBusy, onEvent: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }, onBlocked: { title, body, download in
            DispatchQueue.main.async { Self.showAlert(title: title, body: body, download: download) }
        })
        guardDelegate = delegate  // Sparkle держит делегата слабой ссылкой
        controller = Self.makeController(framework: framework, delegate: delegate)
        if controller == nil { availability = .frameworkMissing; return }
        // Всегда включена: значение из defaults (`defaults write … SUEnableAutomaticChecks`) не выключает.
        if let updater = controller?.value(forKey: "updater") as? NSObject,
           UpdatePolicy.checksAutomatically(availability) {
            updater.setValue(true, forKey: "automaticallyChecksForUpdates")
            let silent = updater.value(forKey: "automaticallyDownloadsUpdates") as? Bool ?? false
            let last = (updater.value(forKey: "lastUpdateCheckDate") as? Date)?.ISO8601Format() ?? "never"
            AppLog.shared.event("update", "on, download by itself=\(silent), last check \(last)")
        }
    }

    /// Пункт «Проверить обновления…»: окно Sparkle или объяснение, почему проверка недоступна.
    public func checkForUpdates() {
        guard showsCheckItem else { return }
        if let controller {
            _ = controller.perform(NSSelectorFromString("checkForUpdates:"), with: nil)
            return
        }
        guard let message = UpdatePolicy.unavailableMessage(availability, russian: Self.isRussian) else { return }
        Self.showAlert(title: message.title, body: message.body)
    }

    // MARK: установка

    /// Кнопка «Обновить» в меню, в главном окне и в подвале Настроек.
    public func update() {
        switch notice {
        case .ready:
            requested = true
            installIfAllowed()
        case .available:
            checkForUpdates()  // уже найденное обновление Sparkle выводит вперёд
        case .manual:
            if let blocked { Self.showAlert(title: blocked.title, body: blocked.body, download: blocked.download) }
        case .none, .downloading, .afterWork, .installing:
            break
        }
    }

    /// Sparkle уже попросил приложение выйти.
    public var isInstalling: Bool { installStarted != nil }

    /// Выход отменили: работа началась в последний миг. Обновление остаётся скачанным и встанет позже.
    public func installPostponed() {
        guard let pending else { return }
        installStarted = nil
        quietRetryAfter = Date().addingTimeInterval(QuietInstall.retrySeconds)
        notice = requested ? .afterWork(pending.version) : .ready(pending.version)
    }

    private func installIfAllowed() {
        guard let pending else { return }
        if let started = installStarted {
            if Date().timeIntervalSince(started) > Self.installTimeout {
                requested = false
                installPostponed()
            }
            return
        }
        if !requested, Date() < quietRetryAfter { return }
        if let wait = obstacle(requested) {
            if wait != waitingFor { AppLog.shared.event("update", "\(pending.version) waits: \(wait.rawValue)") }
            waitingFor = wait
            if requested { notice = .afterWork(pending.version) }
            return
        }
        waitingFor = nil
        AppLog.shared.event("update", "installing \(pending.version), requested=\(requested)")
        installStarted = Date()
        notice = .installing(pending.version)
        onWillInstall()
        pending.install()
    }

    private func handle(_ event: SparkleUpdateGuard.Event) {
        switch event {
        case let .note(text):
            AppLog.shared.event("update", text)
        case let .downloading(version):
            notice = .downloading(version)
        case let .downloaded(version, install):
            AppLog.shared.event("update", "downloaded \(version)")
            pending = (version, install)
            notice = .ready(version)
            installTimer?.invalidate()
            let timer = Timer(timeInterval: Self.pollSeconds, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.installIfAllowed() }
            }
            timer.tolerance = 2
            RunLoop.main.add(timer, forMode: .common)
            installTimer = timer
        case let .needsAttention(version):
            notice = .available(version)
        case .attentionOver:
            if case .available = notice { notice = .none }
        case let .blocked(version, title, body, download):
            blocked = (title, body, download)
            notice = .manual(version)
        case .finished:
            installTimer?.invalidate()
            installTimer = nil
            pending = nil
            waitingFor = nil
            requested = false
            installStarted = nil
            switch notice {
            case .available, .manual, .none: break  // ждут человека, проверка тут уже закончилась
            case .downloading, .ready, .afterWork, .installing: notice = .none
            }
        }
    }

    /// `download` — адрес новой версии: тогда в окне кнопки «Скачать» (открывает браузер) и «Позже».
    private static func showAlert(title: String, body: String, download: URL? = nil) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = body
        alert.alertStyle = .informational
        if let download {
            let buttons = UpdateRequirement.buttons(russian: isRussian)
            alert.addButton(withTitle: buttons.download)
            alert.addButton(withTitle: buttons.later)
            if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(download) }
            return
        }
        alert.runModal()
    }

    private static var isRussian: Bool {
        Locale.preferredLanguages.first?.lowercased().hasPrefix("ru") ?? true
    }

    /// `[[SPUStandardUpdaterController alloc] initWithStartingUpdater:YES updaterDelegate:delegate userDriverDelegate:delegate]`.
    private static func makeController(framework: URL, delegate: AnyObject) -> AnyObject? {
        guard let bundle = Bundle(url: framework), bundle.load(),
              let cls = NSClassFromString("SPUStandardUpdaterController") else {
            NSLog("Mostik: Sparkle.framework не загрузился: \(framework.path)")
            return nil
        }
        let initSel = NSSelectorFromString("initWithStartingUpdater:updaterDelegate:userDriverDelegate:")
        guard let allocated = (cls as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue(),
              let imp = class_getMethodImplementation(cls, initSel) else { return nil }
        typealias InitFn = @convention(c) (AnyObject, Selector, Bool, AnyObject?, AnyObject?) -> Unmanaged<AnyObject>?
        let initialize = unsafeBitCast(imp, to: InitFn.self)
        // Контроллер живёт всё время работы приложения: лишний retain от alloc не освобождаем.
        return initialize(allocated, initSel, true, delegate, delegate)?.takeUnretainedValue()
    }
}
