import Foundation

/// Сводка уровня дорожки за отрезок записи (REC-3): сколько отсчётов, сколько из них ровно ноль,
/// сколько упёрлось в край шкалы и сумма квадратов для RMS. Считается в колбэке звука по уже
/// сведённым в моно 16 кГц отсчётам, складывается между опросами сторожа.
public struct TrackLevelStats: Equatable, Sendable {
    public var samples = 0
    /// Отсчёты, равные нулю точно (не «тихо», а цифровой ноль). Живой микрофон даёт шум даже в тишине,
    /// ровный ноль — признак залипшего входа (обработка голоса Apple, гарнитура, отключённое устройство).
    public var zeros = 0
    /// Отсчёты по модулю не меньше `clipLevel` — перегруз.
    public var clipped = 0
    public var sumSquares: Double = 0

    /// Край шкалы: int16 после ограничения до ±1 — это ±32767; 0,999 ловит упёршийся сигнал с запасом
    /// на ошибку ресемплера.
    public static let clipLevel: Float = 0.999

    public init(samples: Int = 0, zeros: Int = 0, clipped: Int = 0, sumSquares: Double = 0) {
        self.samples = samples; self.zeros = zeros; self.clipped = clipped; self.sumSquares = sumSquares
    }

    /// Сводка по отсчётам (значения −1…1, ограничение — на стороне вызывающего).
    public static func measure<S: Sequence>(_ values: S) -> TrackLevelStats where S.Element == Float {
        var stats = TrackLevelStats()
        for value in values { stats.add(value) }
        return stats
    }

    @inline(__always)
    public mutating func add(_ value: Float) {
        samples += 1
        if value == 0 { zeros += 1 }
        if abs(value) >= Self.clipLevel { clipped += 1 }
        sumSquares += Double(value) * Double(value)
    }

    public mutating func merge(_ other: TrackLevelStats) {
        samples += other.samples; zeros += other.zeros; clipped += other.clipped; sumSquares += other.sumSquares
    }

    /// Все отсчёты — ровный ноль (и отсчёты были).
    public var allZero: Bool { samples > 0 && zeros == samples }

    /// RMS в dBFS; nil — отсчётов нет. Ровный ноль — `MeetingLevelWatch.floorDB`.
    public var rmsDB: Double? {
        guard samples > 0 else { return nil }
        let rms = (sumSquares / Double(samples)).squareRoot()
        return max(MeetingLevelWatch.floorDB, 20 * log10(max(rms, 1e-12)))
    }
}

/// Звук каждой дорожки на всей встрече, а не только в первые секунды (REC-3).
///
/// `MeetingWatchdog` следит, идут ли буферы, и один раз в начале говорит «нет звука»; флаг «звук был»
/// у него общий на обе дорожки, поэтому нули в `mic.wav` маскировались звуком собеседников. Здесь
/// у каждой дорожки свой счёт: доля ровных нулей, перегруз, RMS по окнам — и два предупреждения
/// посреди встречи, которые снимаются сами, когда звук вернулся:
///
/// - `digitalZeros` у микрофона — `micZeroAlertAfter` секунд подряд ровные нули. Живой вход нуля не даёт
///   даже в тишине; так выглядит залипшая обработка голоса и отвалившаяся гарнитура. Порог 20 с, а не
///   1,2 с, как у диктовки (`SilentInputWatch`): посреди встречи вход и сам на секунду-другую отдаёт
///   нули при перенастройке (AirPods уходят в HFP, `WarmMicPolicy.settleDelay`), а кнопка «без звука»
///   на гарнитуре — осознанное действие, о нём не тревожим, пока оно не затянулось.
/// - `callAudioLost` у звука звонка — идёт звонок, собеседников уже было слышно, а потом
///   `systemLostAfter` секунд дорожка молчит или пропала. Две минуты: в живом разговоре собеседники
///   столько не молчат, а пауза на чужую презентацию или «минуту, перезайду» короче. Пока звонка нет
///   (очная встреча, звонок закончился), тишина законна — не говорим.
///
/// Чистая логика: вызывающий раз в тик отдаёт сводку уровня за прошедший отрезок. На паузе не кормят.
public struct MeetingLevelWatch: Equatable, Sendable {
    public typealias Track = MeetingWatchdog.Track

    public enum Alert: String, Equatable, Sendable, CaseIterable {
        case digitalZeros = "digital_zeros"
        case callAudioLost = "call_audio_lost"
    }

    public enum Event: Equatable, Sendable {
        case alert(Track, Alert)
        case recovered(Track, Alert)
    }

    public static let micZeroAlertAfter: Double = 20
    public static let systemLostAfter: Double = 120
    /// Окно RMS для сводки: 10 с — достаточно, чтобы реплика с паузами не дала ложной «тишины»,
    /// и достаточно мелко, чтобы провал в пару минут был виден в минимуме.
    public static let window: Double = 10
    /// Тише этого отрезок считается неслышным: −50 dBFS — та же граница, что у индикатора уровня
    /// и у `MeetingWatchdog` (уровень 0).
    public static let audibleDB: Double = -50
    /// Нижняя граница dBFS в сводке: ровный ноль в JSON не записать как −∞.
    public static let floorDB: Double = -120

    struct TrackState: Equatable, Sendable {
        var total = TrackLevelStats()
        var seconds: Double = 0
        var zeroRun: Double = 0
        var longestZeroRun: Double = 0
        /// Секунды без слышимого звука подряд (молчание и отсутствие буферов вместе).
        var quietRun: Double = 0
        var longestQuietRun: Double = 0
        var heard = false
        /// Секунды записи (по часам этого счётчика), когда дорожку последний раз было слышно.
        var lastAudibleAt: Double?
        var block = TrackLevelStats()
        var blockSeconds: Double = 0
        var blockDB: [Double] = []
        var active: Set<Alert> = []
        var raised: Set<Alert> = []
    }

    private(set) var tracks: [Track: TrackState] = [:]
    /// Секунды записи, которые видел счётчик (без пауз).
    public private(set) var clock: Double = 0

    public init(tracks: [Track] = Track.allCases) {
        for track in tracks { self.tracks[track] = TrackState() }
    }

    /// Отрезок записи длиной `seconds`: сводки дорожек за него (дорожки без буферов — пустые сводки).
    /// `callActive` — приложение звонка держит микрофон.
    public mutating func feed(_ stats: [Track: TrackLevelStats], seconds: Double, callActive: Bool) -> [Event] {
        guard seconds > 0 else { return [] }
        clock += seconds
        var events: [Event] = []
        for track in Track.allCases {
            guard var state = tracks[track] else { continue }
            let chunk = stats[track] ?? TrackLevelStats()
            state.total.merge(chunk)
            state.seconds += seconds
            // Ровные нули: только когда буферы были и все нулевые; без буферов — дело сторожа дорожек.
            if chunk.allZero {
                state.zeroRun += seconds
                state.longestZeroRun = max(state.longestZeroRun, state.zeroRun)
            } else if chunk.samples > 0 {
                state.zeroRun = 0
            }
            let audible = (chunk.rmsDB ?? Self.floorDB) > Self.audibleDB
            if audible {
                state.heard = true
                state.lastAudibleAt = clock
                state.quietRun = 0
            } else {
                state.quietRun += seconds
                state.longestQuietRun = max(state.longestQuietRun, state.quietRun)
            }
            state.block.merge(chunk)
            state.blockSeconds += seconds
            if state.blockSeconds >= Self.window {
                state.blockDB.append(state.block.rmsDB ?? Self.floorDB)
                state.block = TrackLevelStats()
                state.blockSeconds = 0
            }

            let zeros = track == .mic && state.zeroRun >= Self.micZeroAlertAfter
            let lost = track == .system && callActive && state.heard && state.quietRun >= Self.systemLostAfter
            for (alert, on) in [(Alert.digitalZeros, zeros), (.callAudioLost, lost)] {
                let off: Bool
                switch alert {
                case .digitalZeros: off = chunk.samples > 0 && !chunk.allZero
                // Звонок кончился — молчание законно, предупреждение снимаем.
                case .callAudioLost: off = audible || !callActive
                }
                if on, !state.active.contains(alert) {
                    state.active.insert(alert)
                    state.raised.insert(alert)
                    events.append(.alert(track, alert))
                } else if off, state.active.contains(alert) {
                    state.active.remove(alert)
                    events.append(.recovered(track, alert))
                }
            }
            tracks[track] = state
        }
        return events
    }

    /// Предупреждения, которые висят сейчас.
    public func active(_ track: Track) -> Set<Alert> { tracks[track]?.active ?? [] }

    /// Дорожку хоть раз было слышно.
    public func heard(_ track: Track) -> Bool { tracks[track]?.heard ?? false }

    /// Секунды без слышимого звука подряд (молчание и отсутствие буферов вместе) — для напоминания
    /// о долгой тишине (GAP-4). Дорожки нет в записи — 0.
    public func quietFor(_ track: Track) -> Double { tracks[track]?.quietRun ?? 0 }

    /// Меньшее «молчит подряд» по всем дорожкам записи: столько секунд не слышно никого.
    public var allQuietFor: Double { tracks.values.map(\.quietRun).min() ?? 0 }

    /// Секунды записи с момента, когда дорожку последний раз было слышно; nil — не было слышно ни разу.
    public func secondsSinceAudible(_ track: Track) -> Double? {
        tracks[track]?.lastAudibleAt.map { clock - $0 }
    }

    /// Итог для `manifest.recording.quality`: по дорожке — секунды, доли нулей и перегруза, RMS всего
    /// и по 10-секундным окнам (минимум, медиана, максимум), самые длинные нули и тишина, предупреждения.
    public var manifestValue: [String: Any] {
        var result: [String: Any] = [:]
        for track in Track.allCases {
            guard let state = tracks[track], state.seconds > 0 else { continue }
            func r(_ x: Double, _ scale: Double = 10) -> Double { (x * scale).rounded() / scale }
            var item: [String: Any] = [
                "seconds": r(state.seconds),
                "zero_fraction": state.total.samples > 0 ? r(Double(state.total.zeros) / Double(state.total.samples), 10_000) : 0,
                "clip_fraction": state.total.samples > 0 ? r(Double(state.total.clipped) / Double(state.total.samples), 10_000) : 0,
                "rms_dbfs": r(state.total.rmsDB ?? Self.floorDB),
                "longest_zero_seconds": r(state.longestZeroRun),
                "longest_quiet_seconds": r(state.longestQuietRun),
                "alerts": Alert.allCases.filter { state.raised.contains($0) }.map(\.rawValue),
            ]
            var windows = state.blockDB
            if state.blockSeconds >= 1, let db = state.block.rmsDB { windows.append(db) }
            if !windows.isEmpty {
                let sorted = windows.sorted()
                item["rms_dbfs_windows"] = ["min": r(sorted.first!), "median": r(sorted[sorted.count / 2]),
                                            "max": r(sorted.last!), "count": sorted.count]
            }
            result[track.rawValue] = item
        }
        return result
    }
}

/// Тексты предупреждений `MeetingLevelWatch` — для плашки записи и всплывающей карточки.
public enum MeetingLevelText {
    public static func title(_ alert: MeetingLevelWatch.Alert) -> String {
        switch alert {
        case .digitalZeros: return UIText.pick("Микрофон пишет тишину", "The microphone is recording silence")
        case .callAudioLost: return UIText.pick("Собеседников не слышно", "The other side has gone quiet")
        }
    }

    public static func detail(_ alert: MeetingLevelWatch.Alert) -> String {
        switch alert {
        case .digitalZeros:
            return UIText.pick("Уже 20 секунд с микрофона идут ровные нули. Если звук не выключен кнопкой на гарнитуре, переподключите её или выберите другой микрофон.",
                               "The microphone has sent pure digital silence for 20 seconds. Unless you muted the headset, reconnect it or pick another microphone.")
        case .callAudioLost:
            return UIText.pick("Звонок идёт, а звука собеседников нет уже две минуты. Проверьте вывод звука и громкость звонка.",
                               "The call is on, but there’s been no audio from the other side for two minutes. Check the audio output and call volume.")
        }
    }
}
