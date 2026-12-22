import Foundation

/// «Продолжить запись?» после падения посреди звонка (REC-6). Раньше упавшая запись при следующем
/// запуске сразу уходила в расшифровку как неполная, хотя звонок ещё шёл и продолжить в той же папке
/// можно (W16). Теперь при запуске: если последняя встреча упала посреди записи совсем недавно,
/// а звонок всё ещё держит микрофон, — спросить; «Да» продолжает в той же папке, иначе как раньше.
///
/// Чистое решение: папки, их состояние и время последней записи звука даёт приложение.
public enum MeetingResume {
    /// Сколько после последней записи звука предлагать продолжение: столько же, сколько «Продолжить
    /// запись» у остановленной встречи (W16). Дольше — это уже другой разговор.
    public static let window: TimeInterval = MeetingContinuation.window

    public struct Candidate: Equatable, Sendable {
        public var id: String
        /// Запись упала посреди записи: в манифесте `recording.status == recording`.
        public var crashed: Bool
        public var hasAudio: Bool
        public var audioKept: Bool
        /// Встреча в комнате (без звонка): спрашивать не по чему.
        public var inRoom: Bool
        /// Когда звук писался последний раз (время изменения самого свежего файла дорожки).
        public var lastWrite: Date

        public init(id: String, crashed: Bool, hasAudio: Bool, audioKept: Bool, inRoom: Bool, lastWrite: Date) {
            self.id = id; self.crashed = crashed; self.hasAudio = hasAudio; self.audioKept = audioKept
            self.inRoom = inRoom; self.lastWrite = lastWrite
        }
    }

    /// Какую встречу предложить продолжить; nil — не спрашивать, всё как раньше.
    /// Берётся только самая свежая встреча: если после упавшей записали другую, упавшая — прошлое.
    public static func pick(_ candidates: [Candidate], callActive: Bool, recordingNow: Bool, now: Date) -> String? {
        guard callActive, !recordingNow,
              let latest = candidates.max(by: { $0.lastWrite < $1.lastWrite }) else { return nil }
        guard latest.crashed, latest.hasAudio, latest.audioKept, !latest.inRoom else { return nil }
        let age = now.timeIntervalSince(latest.lastWrite)
        guard age >= 0, age < window else { return nil }
        return latest.id
    }

    /// Сколько ждать начала продолжения после «Продолжить запись»: старт не состоялся (занят звук,
    /// другая запись, ошибка устройства) — упавшая встреча уходит в расшифровку неполной, как при отказе.
    public static let startTimeout: TimeInterval = 30

    /// `recording.status` при остановке. Встреча, продолженная после падения (`recording.resumed_after_crash`
    /// в манифесте), — «incomplete»: звука между падением и продолжением нет, а «recovered» значит
    /// «дорожка вставала и перезапущена», что здесь неправда. Флаг остаётся в манифесте, поэтому и
    /// следующее продолжение (W16) не сделает такую встречу «complete».
    public static func stoppedStatus(watchdog: String?, recording: [String: Any]?) -> String {
        let status = watchdog ?? "complete"
        return recording?["resumed_after_crash"] as? Bool == true ? "incomplete" : status
    }
}

/// Звук дорожек встречи, продолженной в той же папке (REC-3, W16). `recording.quality` пишется при
/// остановке записи, и у продолженной встречи вторая остановка затирала итог первой части: манифест
/// сливается по ключам, а значения внутри `quality.mic` заменяются. Здесь — честное сложение частей.
public enum MeetingQualityHistory {
    /// Итог прежних частей (`previous`, из манифеста) плюс итог этой (`current`,
    /// `MeetingLevelWatch.manifestValue`). Секунды складываются, доли и RMS — взвешенно по секундам,
    /// самые длинные нули и тишина — наибольшие, предупреждения — объединением, окна RMS — минимум
    /// и максимум по частям, медиана — у части с большим числом окон (точную медиану без самих окон
    /// не собрать). `sessions` — сколько частей сложено.
    public static func combine(previous: [String: Any]?, current: [String: Any]) -> [String: Any] {
        guard let previous, !previous.isEmpty else {
            var result = current
            if !current.isEmpty { result["sessions"] = 1 }
            return result
        }
        var result: [String: Any] = [:]
        for track in MeetingWatchdog.Track.allCases.map(\.rawValue) {
            let a = previous[track] as? [String: Any]
            let b = current[track] as? [String: Any]
            switch (a, b) {
            case let (a?, b?): result[track] = combineTrack(a, b)
            case let (a?, nil): result[track] = a
            case let (nil, b?): result[track] = b
            default: break
            }
        }
        let before = (previous["sessions"] as? NSNumber)?.intValue ?? 1
        result["sessions"] = before + (current.isEmpty ? 0 : 1)
        return result
    }

    static func number(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }

    public static func combineTrack(_ a: [String: Any], _ b: [String: Any]) -> [String: Any] {
        func r(_ x: Double, _ scale: Double = 10) -> Double { (x * scale).rounded() / scale }
        let sa = number(a["seconds"]) ?? 0, sb = number(b["seconds"]) ?? 0
        let total = sa + sb
        func weighted(_ key: String) -> Double {
            guard total > 0 else { return 0 }
            return ((number(a[key]) ?? 0) * sa + (number(b[key]) ?? 0) * sb) / total
        }
        var item: [String: Any] = ["seconds": r(total)]
        item["zero_fraction"] = r(weighted("zero_fraction"), 10_000)
        item["clip_fraction"] = r(weighted("clip_fraction"), 10_000)
        // RMS складывается энергией, не децибелами.
        let floor = MeetingLevelWatch.floorDB
        let energy = total > 0
            ? (pow(10, (number(a["rms_dbfs"]) ?? floor) / 10) * sa + pow(10, (number(b["rms_dbfs"]) ?? floor) / 10) * sb) / total
            : 0
        item["rms_dbfs"] = r(max(floor, 10 * log10(max(energy, 1e-30))))
        item["longest_zero_seconds"] = r(max(number(a["longest_zero_seconds"]) ?? 0, number(b["longest_zero_seconds"]) ?? 0))
        item["longest_quiet_seconds"] = r(max(number(a["longest_quiet_seconds"]) ?? 0, number(b["longest_quiet_seconds"]) ?? 0))
        let alerts = Set((a["alerts"] as? [String] ?? []) + (b["alerts"] as? [String] ?? []))
        item["alerts"] = MeetingLevelWatch.Alert.allCases.map(\.rawValue).filter(alerts.contains)
        let wa = a["rms_dbfs_windows"] as? [String: Any], wb = b["rms_dbfs_windows"] as? [String: Any]
        switch (wa, wb) {
        case let (wa?, wb?):
            let ca = Int(number(wa["count"]) ?? 0), cb = Int(number(wb["count"]) ?? 0)
            item["rms_dbfs_windows"] = [
                "min": min(number(wa["min"]) ?? 0, number(wb["min"]) ?? 0),
                "max": max(number(wa["max"]) ?? 0, number(wb["max"]) ?? 0),
                "median": (cb > ca ? number(wb["median"]) : number(wa["median"])) ?? 0,
                "count": ca + cb,
            ] as [String: Any]
        case let (wa?, nil): item["rms_dbfs_windows"] = wa
        case let (nil, wb?): item["rms_dbfs_windows"] = wb
        default: break
        }
        return item
    }
}

/// Предупреждения посреди встречи — в манифест сразу, как всплыли (REC-3): итог `recording.quality`
/// пишется только при остановке, и после падения посреди записи от них не оставалось следа.
/// `recording.warnings` для этого не годится: массив при слиянии заменяется целиком, и следующее
/// предупреждение стирало бы прежнее. Поэтому словарь `recording.alerts`, ключ — «дорожка.тревога»
/// (`mic.digital_zeros`): слияние по ключам ничего не теряет, а продолженная встреча (W16) дописывает
/// в тот же ключ, сохраняя первую секунду.
public enum MeetingAlertLog {
    public static func key(_ track: MeetingWatchdog.Track, _ name: String) -> String { "\(track.rawValue).\(name)" }

    /// Новое значение записи: `existing` — то, что уже лежит под этим ключом, `at` — секунда встречи.
    public static func entry(existing: [String: Any]?, at seconds: Double) -> [String: Any] {
        let at = (seconds * 10).rounded() / 10
        let first = (existing?["first_at_seconds"] as? NSNumber)?.doubleValue ?? at
        let count = (existing?["count"] as? NSNumber)?.intValue ?? 0
        return ["first_at_seconds": min(first, at), "last_at_seconds": at, "count": count + 1]
    }

    /// Заплатка манифеста: `manifest` — нынешний манифест папки (для счёта и первой секунды).
    public static func patch(manifest: [String: Any]?, track: MeetingWatchdog.Track, name: String,
                             at seconds: Double) -> [String: Any] {
        let key = key(track, name)
        let existing = ((manifest?["recording"] as? [String: Any])?["alerts"] as? [String: Any])?[key] as? [String: Any]
        return ["recording": ["alerts": [key: entry(existing: existing, at: seconds)]]]
    }
}
