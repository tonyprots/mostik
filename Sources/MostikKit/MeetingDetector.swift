import AppKit
import ApplicationServices
import CoreAudio
import Foundation
import MostikCore

/// Определяет начало и конец созвона по тому, кто пишет с микрофона (§12.8).
///
/// Раз в 2 секунды берёт `kAudioHardwarePropertyProcessObjectList` и у каждого
/// процесса смотрит `kAudioProcessPropertyIsRunningInput`. Свой PID
/// исключается — тёплый микрофон Mostik детектор не обманывает. Если вход
/// держит известное приложение ВКС или браузер, `onChange` получает его
/// название; когда микрофон отпущен — `nil`. Колбэк вызывается только на
/// переходах и всегда на главной очереди. Разрешений не требует.
///
/// VKS-8: приложение не из списка, которое держит микрофон и выводит звук дольше
/// `ProbableCall.holdSeconds`, тоже считается звонком (диктовки исключены). У браузера
/// название — сервис из заголовка окна («Google Meet», «Контур.Толк»), если Accessibility выдан.
public final class MeetingDetector: @unchecked Sendable {
    private let onChange: (String?) -> Void
    private let queue = DispatchQueue(label: "mostik.meeting.detector", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var current: String?
    private let ownPID = getpid()
    /// Только на `queue`.
    private var probable = ProbableCall()
    private var browserService: (bundle: String, name: String)?
    private let state = NSLock()
    private var currentBundle: String?
    private var callCount = 0

    public init(onChange: @escaping (String?) -> Void) {
        self.onChange = onChange
    }

    deinit { timer?.cancel() }

    public func start() {
        queue.async { [self] in
            guard timer == nil else { return }
            let source = DispatchSource.makeTimerSource(queue: queue)
            source.schedule(deadline: .now(), repeating: .seconds(2), leeway: .milliseconds(500))
            source.setEventHandler { [weak self] in self?.poll() }
            timer = source
            source.resume()
        }
    }

    public func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
            current = nil
            probable = ProbableCall()
            browserService = nil
        }
    }

    /// Название приложения, которое сейчас держит микрофон, или nil.
    public func currentMeetingApp() -> String? {
        let apps = Self.inputProcesses(excluding: ownPID).compactMap { Self.displayName(forBundleID: $0.bundleID) }
        return Self.pick(apps)
    }

    /// Bundle id звонка с последнего опроса, включая приложения не из списка (VKS-8); nil — звонка нет.
    /// По нему рекордер ставит tap на процессы звонка (REC-5).
    public var currentCallBundleID: String? { state.withLock { currentBundle } }

    /// Сколько разных звонков держат микрофон с последнего опроса (`CallConcurrency.count`): больше
    /// одного — системная дорожка встречи пишет глобальным tap.
    public var currentCallCount: Int { state.withLock { callCount } }

    /// Опрос: известное приложение ВКС, затем браузер с микрофоном, затем похожее на звонок неизвестное
    /// (`CallPrecedence`): утилита со входом и выходом не перебивает звонок во вкладке.
    private func detect() -> (name: String, bundle: String)? {
        let processes = Self.audioProcessStates(excluding: ownPID)
        let inputs = processes.filter(\.input)
        // Счёт звонков — по известным клиентам и браузерам; неизвестные звонок второй не делают (`CallConcurrency`).
        let named = inputs.compactMap { process -> (browser: Bool, name: String)? in
            Self.displayName(forBundleID: process.bundleID).map { (Self.isBrowser(process.bundleID), $0) }
        }
        let count = CallConcurrency.count(known: named.filter { !$0.browser }.map(\.name),
                                          browsers: named.filter(\.browser).map(\.name), generic: [])
        state.withLock { callCount = count }
        let knownNative = inputs.first { Self.displayName(forBundleID: $0.bundleID) != nil && !Self.isBrowser($0.bundleID) }
        // Кормим на каждом опросе, даже когда звонок уже найден: счёт «держит дольше 15 с» не должен сбиваться.
        let generic = probable.feed(processes.map { ProbableCall.Seen(bundleID: $0.bundleID, input: $0.input, output: $0.output) },
                                    at: ProcessInfo.processInfo.systemUptime,
                                    known: { Self.displayName(forBundleID: $0) != nil })
        let browser = inputs.first { Self.isBrowser($0.bundleID) && Self.displayName(forBundleID: $0.bundleID) != nil }
        guard let pick = CallPrecedence.pick(known: knownNative?.bundleID, browser: browser?.bundleID, generic: generic) else {
            browserService = nil
            return nil
        }
        switch pick.kind {
        case .known:
            return Self.displayName(forBundleID: pick.bundle).map { ($0, pick.bundle) }
        case .generic:
            browserService = nil
            let pid = processes.first { $0.bundleID == pick.bundle }?.pid ?? 0
            return (Self.appName(pid: pid, bundleID: pick.bundle), pick.bundle)
        case .browser:
            let name = Self.displayName(forBundleID: pick.bundle) ?? pick.bundle
            // Сервис запоминаем на весь звонок: человек переключился на вкладку с документом — заголовок
            // окна сменился, а звонок тот же, и название не должно прыгать (оно сбрасывает предложение записать).
            if browserService?.bundle != pick.bundle { browserService = nil }
            if browserService == nil, let service = Self.browserServiceName(bundleID: pick.bundle) {
                browserService = (pick.bundle, service)
            }
            return (browserService?.name ?? name, pick.bundle)
        }
    }

    static func isBrowser(_ bundleID: String) -> Bool { browsers.contains { bundleID.hasPrefix($0.prefix) } }

    /// Имя приложения не из списка: как его показывает macOS, иначе bundle id.
    static func appName(pid: pid_t, bundleID: String) -> String {
        NSRunningApplication(processIdentifier: pid)?.localizedName
            ?? NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.localizedName
            ?? bundleID
    }

    /// Сервис звонка во вкладке: заголовки окон браузера-владельца (микрофон держит его хелпер).
    /// Без Accessibility заголовков нет — остаётся имя браузера.
    static func browserServiceName(bundleID: String) -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let owner = NSWorkspace.shared.runningApplications
            .filter { app in app.bundleIdentifier.map { bundleID.hasPrefix($0) && isBrowser($0) } ?? false }
            .max { ($0.bundleIdentifier?.count ?? 0) < ($1.bundleIdentifier?.count ?? 0) }
        guard let owner else { return nil }
        let app = AXUIElementCreateApplication(owner.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.2)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else { return nil }
        let titles = windows.prefix(20).compactMap { window -> String? in
            var title: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &title) == .success else { return nil }
            return title as? String
        }
        return CallServiceName.name(windowTitles: titles)
    }

    /// Bundle id приложения звонка, которое сейчас держит микрофон (тот же выбор, что у
    /// `currentMeetingApp`), или nil. По нему наблюдатель говорящих выбирает, чьё окно читать.
    public static func currentMeetingBundleID(excluding pid: pid_t = getpid()) -> String? {
        let bundles = inputProcesses(excluding: pid).map(\.bundleID).filter { displayName(forBundleID: $0) != nil }
        let browserPrefixes = browsers.map(\.prefix)
        return bundles.first { bundle in !browserPrefixes.contains(where: bundle.hasPrefix) } ?? bundles.first
    }

    /// Звуковые процессы известных ВКС и браузеров с флагами входа и выхода — для выбора окна,
    /// которое читает наблюдатель говорящих (`CallObservation.Order`): не только тот, кто держит микрофон.
    /// Браузер-владелец процесса — по запущенным приложениям (`CallObservation.family`): Chrome и Chrome Beta
    /// под одним префиксом справочника остаются разными кандидатами.
    public static func observationCandidates(excluding pid: pid_t = getpid()) -> [CallObservation.Candidate] {
        var running: [String]?
        return audioProcessStates(excluding: pid).compactMap { process in
            guard !process.bundleID.isEmpty,
                  let entry = (meetingApps + browsers).first(where: { process.bundleID.hasPrefix($0.prefix) }) else { return nil }
            let kind: CallPrecedence.Kind = isBrowser(process.bundleID) ? .browser : .known
            if kind == .browser, running == nil {
                running = NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
            }
            let family = CallObservation.family(bundleID: process.bundleID, prefix: entry.prefix, kind: kind,
                                                runningApps: running ?? [])
            return CallObservation.Candidate(bundleID: process.bundleID, family: family, kind: kind,
                                             input: process.input, output: process.output)
        }
    }

    private func poll() {
        let found = detect()
        state.withLock { currentBundle = found?.bundle }
        let app = found?.name
        guard app != current else { return }
        current = app
        let callback = onChange
        DispatchQueue.main.async { callback(app) }
    }

    // MARK: - Процессы Core Audio

    struct InputProcess {
        let pid: pid_t
        let bundleID: String
    }

    struct ProcessState {
        let pid: pid_t
        let bundleID: String
        let input: Bool
        let output: Bool
    }

    /// Все звуковые процессы с флагами «пишет вход» и «выводит звук», кроме своего.
    static func audioProcessStates(excluding ownPID: pid_t) -> [ProcessState] {
        CoreAudioQuery.objectList(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList)
            .compactMap { object in
                let pid = pid(of: object)
                guard pid != ownPID else { return nil }
                return ProcessState(pid: pid, bundleID: CoreAudioQuery.string(object, kAudioProcessPropertyBundleID) ?? "",
                                    input: CoreAudioQuery.uint32(object, kAudioProcessPropertyIsRunningInput) == 1,
                                    output: CoreAudioQuery.uint32(object, kAudioProcessPropertyIsRunningOutput) == 1)
            }
    }

    /// Звуковые процессы для tap на звонок (REC-5): объект Core Audio, pid, bundle id.
    public static func audioProcesses() -> [CallAudioScope.Process] {
        CoreAudioQuery.objectList(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList)
            .map { object in
                CallAudioScope.Process(object: object, pid: pid(of: object),
                                       bundleID: CoreAudioQuery.string(object, kAudioProcessPropertyBundleID) ?? "")
            }
    }

    /// Префиксы известных ВКС и браузеров — по ним `CallAudioScope.family` находит хелперы звонка.
    public static var knownPrefixes: [String] { (meetingApps + browsers).map(\.prefix) }

    static func inputProcesses(excluding ownPID: pid_t) -> [InputProcess] {
        let objects = CoreAudioQuery.objectList(
            AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList
        )
        var result: [InputProcess] = []
        for object in objects {
            guard CoreAudioQuery.uint32(object, kAudioProcessPropertyIsRunningInput) == 1 else { continue }
            let pid = pid(of: object)
            guard pid != ownPID else { continue }
            let bundle = CoreAudioQuery.string(object, kAudioProcessPropertyBundleID) ?? ""
            result.append(InputProcess(pid: pid, bundleID: bundle))
        }
        return result
    }

    private static func pid(of object: AudioObjectID) -> pid_t {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: pid_t = -1
        var size = UInt32(MemoryLayout<pid_t>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : -1
    }

    // MARK: - Справочник приложений

    /// Префикс bundle id → название. Префикс ловит и вспомогательные процессы
    /// (`com.google.Chrome.helper`, `us.zoom.CptHost` у Zoom — отдельно).
    static var meetingApps: [(prefix: String, name: String)] { [
        ("us.zoom.", "Zoom"),
        ("ru.yandex.desktop.telemost", L("Телемост", "Telemost")),
        ("com.microsoft.teams", "Microsoft Teams"),
        ("com.tinyspeck.slackmacgap", "Slack"),
        ("com.apple.FaceTime", "FaceTime"),
        ("com.apple.avconferenced", "FaceTime"),
        ("com.hnc.Discord", "Discord"),
        ("com.skype.", "Skype"),
        ("com.microsoft.SkypeForBusiness", L("Skype для бизнеса", "Skype for Business")),
        ("ru.mail.messenger-biz", "VK Teams"),
        ("com.cisco.webexmeetings", "Webex"),
        ("Cisco-Systems.Spark", "Webex"),
        ("com.tdesktop.Telegram", "Telegram"),
        ("ru.keepcoder.Telegram", "Telegram"),
        ("net.whatsapp.WhatsApp", "WhatsApp"),
    ] }

    /// Браузеры: Meet, Телемост и прочие веб-ВКС видны только как браузер.
    static var browsers: [(prefix: String, name: String)] { [
        ("com.google.Chrome", "Google Chrome"),
        ("ru.yandex.desktop.yandex-browser", L("Яндекс Браузер", "Yandex Browser")),
        ("com.apple.Safari", "Safari"),
        ("com.apple.WebKit", "Safari"),
        ("company.thebrowser.Browser", "Arc"),
        ("org.mozilla.firefox", "Firefox"),
        ("com.microsoft.edgemac", "Microsoft Edge"),
        ("com.brave.Browser", "Brave"),
        ("com.operasoftware.Opera", "Opera"),
        ("com.vivaldi.Vivaldi", "Vivaldi"),
    ] }

    /// Мессенджеры из `meetingApps`: их главное окно — переписка, а не звонок (`CallWindow`).
    static let messengerPrefixes = ["com.tinyspeck.slackmacgap", "com.hnc.Discord", "com.skype.", "ru.mail.messenger-biz",
                                    "com.tdesktop.Telegram", "ru.keepcoder.Telegram", "net.whatsapp.WhatsApp"]

    /// Известные приложения, у которых сейчас идёт звук, — из них `CallWindow.app` выбирает звонок.
    static func callApps(excluding pid: pid_t = getpid()) -> [CallWindow.App] {
        var result: [CallWindow.App] = []
        for process in audioProcessStates(excluding: pid) {
            guard process.input || process.output, let name = displayName(forBundleID: process.bundleID) else { continue }
            // Микрофон и звук одного приложения бывают у разных его процессов.
            if let index = result.firstIndex(where: { $0.name == name }) {
                result[index].input = result[index].input || process.input
                result[index].output = result[index].output || process.output
                continue
            }
            let kind: CallWindow.Kind = isBrowser(process.bundleID) ? .browser
                : messengerPrefixes.contains(where: process.bundleID.hasPrefix) ? .messenger : .meeting
            result.append(CallWindow.App(name: name, kind: kind, input: process.input, output: process.output))
        }
        return result
    }

    static func displayName(forBundleID bundleID: String) -> String? {
        guard !bundleID.isEmpty else { return nil }
        for entry in meetingApps + browsers where bundleID.hasPrefix(entry.prefix) {
            return entry.name
        }
        return nil
    }

    /// Нативное приложение ВКС важнее браузера: открытая вкладка с микрофоном
    /// реже бывает созвоном, чем запущенный Zoom.
    static func pick(_ names: [String]) -> String? {
        let browserNames = Set(browsers.map(\.name))
        return names.first { !browserNames.contains($0) } ?? names.first
    }
}
