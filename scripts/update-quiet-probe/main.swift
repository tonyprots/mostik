// Проба тихого обновления для scripts/update-quiet-e2e.sh: приложение-пустышка с настоящими Sparkle,
// SparkleUpdater и SparkleUpdateGuard обновляет само себя. Чем управлять — файлы в папке `ProbeDir` из Info.plist:
//   busy — идёт «запись»; quiet — никто не работает; away — экран заблокирован; click — нажать «Обновить»; hold — отменить выход; quit — выйти.
// Каждый шаг — строка в log.
import AppKit

/// Вместо журнала Mostik: SparkleUpdater пишет сюда же.
final class AppLog: @unchecked Sendable {
    static let shared = AppLog()
    func event(_ area: String, _ text: String) { Probe.log("\(area): \(text)") }
}

enum Probe {
    static let info = Bundle.main.infoDictionary ?? [:]
    static let dir = URL(fileURLWithPath: info["ProbeDir"] as? String ?? "/tmp")
    static func has(_ name: String) -> Bool { FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path) }
    static func take(_ name: String) -> Bool {
        guard has(name) else { return false }
        try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        return true
    }
    static func log(_ line: String) {
        let url = dir.appendingPathComponent("log")
        if !has("log") { FileManager.default.createFile(atPath: url.path, contents: nil) }
        guard let file = try? FileHandle(forWritingTo: url) else { return }
        defer { try? file.close() }
        _ = try? file.seekToEnd()
        try? file.write(contentsOf: Data((line + "\n").utf8))
    }
}

@MainActor
final class ProbeApp: NSObject, NSApplicationDelegate {
    private var updater: SparkleUpdater?
    private var timer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Probe.log("start \(Probe.info["CFBundleShortVersionString"] as? String ?? "?")")
        updater = SparkleUpdater(isBusy: { Probe.has("busy") }, obstacle: { requested in
            QuietInstall.obstacle(requested: requested, busy: Probe.has("busy"), windowOpen: false, onCall: false,
                                 away: Probe.has("away"), idle: Probe.has("quiet") ? QuietInstall.idleSeconds : 0)
        }, onNotice: { Probe.log("notice \($0) windows=\(NSApp.windows.filter(\.isVisible).count)") })
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                if Probe.take("click") { self?.updater?.update() }
                if Probe.take("quit") { NSApp.terminate(nil) }
            }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard Probe.take("hold"), let updater, updater.isInstalling else { return .terminateNow }
        Probe.log("quit held")
        updater.installPostponed()
        return .terminateCancel
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = MainActor.assumeIsolated { ProbeApp() }
app.delegate = delegate
app.run()
