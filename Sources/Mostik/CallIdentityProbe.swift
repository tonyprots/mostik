import AppKit
import ApplicationServices
import MostikCore

/// Что видно о звонке в момент начала записи — для выбора события календаря (VKS-2, `CalendarMatch`).
/// Только чтение: журнал десктопного Телемоста (`meetingId` — ссылка на встречу, название) и заголовки
/// окон приложения звонка. У браузера берём только окна, похожие на звонок (`CallServiceName`):
/// заголовок вкладки с почтой или документом не должен совпасть с чужим событием по названию.
enum CallIdentityProbe {
    static func current(bundle: String?) -> CalendarMatch.Call {
        guard let bundle else { return .init() }
        var call = CalendarMatch.Call()
        if bundle.hasPrefix(TelemostDesktop.bundleID) {
            // Только встреча, к которой клиент подключён сейчас: номер прошлой встречи журнал хранит и после выхода.
            if let meeting = TelemostLog.currentMeeting(CallSpeakerObserver.readTelemostLog(from: nil).events) {
                call.urls.append(meeting.id)
                if let name = meeting.name { call.titles.append(name) }
            }
        }
        guard AXIsProcessTrusted() else { return call }
        let browser = CallSpeakerObserver.chromiumBrowsers.contains(where: bundle.hasPrefix)
            || ["com.apple.Safari", "org.mozilla.firefox"].contains(where: bundle.hasPrefix)
        // Окно — у основного процесса: микрофон часто держит хелпер. Самый длинный совпадающий bundle id.
        let owner = NSWorkspace.shared.runningApplications
            .filter { app in app.bundleIdentifier.map { bundle.hasPrefix($0) } ?? false }
            .max { ($0.bundleIdentifier?.count ?? 0) < ($1.bundleIdentifier?.count ?? 0) }
        guard let owner else { return call }
        let app = AXUIElementCreateApplication(owner.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.2)
        let titles = AX.windows(app).prefix(20).compactMap { AX.string($0, kAXTitleAttribute) }.filter { !$0.isEmpty }
        call.titles += browser ? titles.filter { CallServiceName.name(windowTitles: [$0]) != nil } : titles
        return call
    }
}
