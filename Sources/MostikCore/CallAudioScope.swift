import Foundation

/// Чей звук пишет системная дорожка встречи (REC-5).
///
/// Глобальный tap пишет весь звук Мака: уведомления, музыку, ролик в соседней вкладке, второй звонок —
/// отсюда лишние «Собеседники» в диаризации и чужой звук в архиве. Когда приложение звонка известно,
/// tap ставится только на его процессы (`CATapDescription(stereoMixdownOfProcesses:)`), у браузера —
/// на сам браузер и все его вспомогательные процессы (звук страницы играет `…helper`).
///
/// Запасной путь всегда глобальный tap, и переход на него автоматический:
/// - процессы звонка не нашлись или tap на них не собрался — сразу глобальный;
/// - tap на процессы молчит, пока идёт звонок, — `SystemCaptureFallback` переключает на глобальный.
public enum CallAudioScope {
    /// Процесс Core Audio: объект, pid и bundle id (может быть пустым у системных служб).
    public struct Process: Equatable, Sendable {
        public var object: UInt32
        public var pid: Int32
        public var bundleID: String
        public init(object: UInt32, pid: Int32, bundleID: String) {
            self.object = object; self.pid = pid; self.bundleID = bundleID
        }
    }

    /// Режим системной дорожки — в манифест (`recording.system_capture.mode`).
    public enum Mode: String, Equatable, Sendable {
        case process, global
    }

    /// Почему дорожка пишется глобально — в манифест (`recording.system_capture.reason`).
    public enum GlobalReason: String, Equatable, Sendable {
        /// Звонок неизвестен: запись начали без приложения звонка.
        case noCallApp = "no_call_app"
        /// Приложение известно, но его процессов среди звуковых нет.
        case noProcesses = "no_processes"
        /// Core Audio не собрал tap на процессы.
        case tapFailed = "tap_failed"
        /// Tap на процессы молчал, пока шёл звонок.
        case processSilent = "process_silent"
        /// Посреди записи звонок перешёл в другое приложение, а tap стоит на прежнее.
        case callChanged = "call_changed"
        /// Звонков больше одного (при старте или посреди записи): чей звук писать — не угадываем.
        case multipleCalls = "multiple_calls"
    }

    /// «Семья» процессов приложения звонка: самый длинный известный префикс bundle id, под который
    /// подходит процесс с микрофоном (`com.google.Chrome` для `com.google.Chrome.helper`, `us.zoom.`
    /// для `us.zoom.xos` и `us.zoom.CptHost`). Префикса нет — сам bundle id без хвоста `.helper…`.
    public static func family(of bundleID: String, knownPrefixes: [String]) -> String? {
        let bundle = bundleID.trimmingCharacters(in: .whitespaces)
        guard !bundle.isEmpty else { return nil }
        if let prefix = knownPrefixes.filter({ bundle.hasPrefix($0) }).max(by: { $0.count < $1.count }) {
            return prefix
        }
        if let range = bundle.range(of: ".helper", options: [.caseInsensitive]) {
            return String(bundle[..<range.lowerBound])
        }
        return bundle
    }

    /// Процессы, чей звук пишем: вся семья, кроме своего процесса. Пусто — запасной глобальный tap.
    public static func select(_ processes: [Process], family: String?, ownPID: Int32) -> [Process] {
        guard let family, !family.isEmpty else { return [] }
        return processes.filter { $0.pid != ownPID && !$0.bundleID.isEmpty && $0.bundleID.hasPrefix(family) }
    }

    /// Режим системной дорожки при старте записи: звонков больше одного — глобальный (`multiple_calls`),
    /// приложение звонка неизвестно — глобальный (`no_call_app`), его процессов нет — глобальный
    /// (`no_processes`), иначе tap на процессы звонка.
    public static func startCapture(family: String?, processesFound: Bool, concurrentCalls: Int) -> SystemCaptureFallback {
        if concurrentCalls > 1 { return SystemCaptureFallback(mode: .global, reason: .multipleCalls) }
        guard family != nil else { return SystemCaptureFallback(mode: .global, reason: .noCallApp) }
        guard processesFound else { return SystemCaptureFallback(mode: .global, reason: .noProcesses) }
        return SystemCaptureFallback(mode: .process)
    }

    /// Значение `recording.system_capture` манифеста.
    public static func manifestValue(mode: Mode, reason: GlobalReason?, family: String?, processes: [String],
                                     switchedAt: Double? = nil) -> [String: Any] {
        var value: [String: Any] = ["mode": mode.rawValue]
        if let reason { value["reason"] = reason.rawValue }
        if let family { value["app"] = family }
        // Пишем всегда, и пустым тоже: манифест сливается глубоко, и без ключа остался бы прежний список
        // процессов рядом с `mode: global`.
        value["processes"] = Array(Set(processes)).sorted()
        if let switchedAt { value["switched_at_seconds"] = (switchedAt * 10).rounded() / 10 }
        return value
    }
}

/// Когда tap на процессы звонка сдаётся и дорожка переходит на глобальный (REC-5). Чистая логика.
///
/// - Ни разу не было слышно за `firstSoundWithin` секунд записи, пока идёт звонок, — скорее всего,
///   звук играет не тот процесс (Телемост на Qt, новый хелпер браузера). 10 с — раньше, чем
///   `MeetingWatchdog.systemSilentWarnAfter` (15 с): иначе человек увидел бы «нет разрешения»,
///   хотя дело в выборе процесса. Ложное срабатывание стоит дёшево: глобальный tap — то, что было до REC-5.
/// - Было слышно, а потом `silentAfter` секунд тишина при идущем звонке — клиент мог перезапустить
///   звуковой процесс (Zoom `CptHost`), и tap держит мёртвый объект. 60 с: меньше, чем
///   `MeetingLevelWatch.systemLostAfter`, чтобы сначала переключиться, а не пугать человека.
/// Переключение одно и навсегда: назад на процессы не возвращаемся, чтобы не дёргать дорожку.
public struct SystemCaptureFallback: Equatable, Sendable {
    public static let firstSoundWithin: Double = 10
    public static let silentAfter: Double = 60

    public private(set) var mode: CallAudioScope.Mode
    public private(set) var reason: CallAudioScope.GlobalReason?
    /// Секунды записи, когда перешли на глобальный tap посреди встречи.
    public private(set) var switchedAt: Double?

    public init(mode: CallAudioScope.Mode, reason: CallAudioScope.GlobalReason? = nil) {
        self.mode = mode
        self.reason = mode == .global ? (reason ?? .noCallApp) : nil
    }

    /// Раз в тик. `elapsed` — секунды записи с начала tap на процессы (без пауз), `heard` — системную
    /// дорожку было слышно с этого начала, `quietFor` — секунды без звука подряд. true — переключить сейчас.
    public mutating func shouldSwitch(elapsed: Double, heard: Bool, quietFor: Double, callActive: Bool) -> Bool {
        guard mode == .process, callActive else { return false }
        let neverHeard = !heard && elapsed >= Self.firstSoundWithin
        let wentSilent = heard && quietFor >= Self.silentAfter
        guard neverHeard || wentSilent else { return false }
        mode = .global
        reason = .processSilent
        switchedAt = elapsed
        return true
    }

    /// Tap на процессы не собрался (при старте или пересборке) — дальше глобальный.
    /// `elapsed` — секунды записи tap на процессы к этому моменту (как у `shouldSwitch`).
    public mutating func tapFailed(at elapsed: Double? = nil) {
        fallBack(.tapFailed, at: elapsed)
    }

    /// Пересборка tap (сторож, смена устройства вывода) не нашла процессов звонка: клиент закрылся или
    /// перезапустил звуковой процесс. Глобальный tap собирается сам — здесь только честная запись в манифест.
    public mutating func processesGone(at elapsed: Double?) {
        fallBack(.noProcesses, at: elapsed)
    }

    /// Звонок посреди записи перешёл в другое приложение (из Meet в Zoom; детектор теперь видит другой
    /// клиент): tap на прежние процессы слышит не тот звонок, а звук прежнего приложения не даёт
    /// сработать запасному пути по тишине. `current` — семья процессов звонка сейчас, `captured` — та,
    /// на которую стоит tap. Звонок пропал (nil) — не повод: между опросами детектор может мигнуть.
    public mutating func shouldSwitch(current: String?, captured: String?, elapsed: Double) -> Bool {
        guard mode == .process, let current, let captured, current != captured else { return false }
        fallBack(.callChanged, at: elapsed)
        return true
    }

    /// Посреди записи появился второй звонок (`CallConcurrency.Watch`): tap на процессы одного из них
    /// потерял бы звук другого — дальше глобальный. true — переключить сейчас.
    public mutating func multipleCalls(at elapsed: Double) -> Bool {
        guard mode == .process else { return false }
        fallBack(.multipleCalls, at: elapsed)
        return true
    }

    private mutating func fallBack(_ why: CallAudioScope.GlobalReason, at elapsed: Double?) {
        guard mode == .process else { return }
        mode = .global
        reason = why
        switchedAt = elapsed
    }
}
