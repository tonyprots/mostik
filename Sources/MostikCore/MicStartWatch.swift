import Foundation

/// Запись началась, а звука с микрофона ещё нет: что сказать и когда пробовать заново.
///
/// 2026-12-25: `AVAudioEngine.start()` не возвращался 48 с. Плашка всё это время показывала запись,
/// и диктовка на 32 с пропала целиком. Обычный запуск — около 0,2 с, Bluetooth — до 2 с.
public enum MicStartWatch {
    /// Раньше этого молчим: обычный запуск подсказкой не мигает.
    public static let noticeAfter: Double = 0.6
    /// Запуск завис: переходим на новый рекордер (один раз за запись).
    public static let restartAfter: Double = 4
    /// И новый не ответил.
    public static let lostAfter: Double = 9
    /// Клавишу отпустили раньше первого звука: с этой длительности ждать запуск незачем, записи нет.
    public static let failStopAfter: Double = 1

    public enum Stage: Equatable, Sendable { case quiet, starting, restarting, lost }

    public static func stage(after seconds: Double) -> Stage {
        if seconds >= lostAfter { return .lost }
        if seconds >= restartAfter { return .restarting }
        return seconds >= noticeAfter ? .starting : .quiet
    }

    /// Ход одного запуска: что показать нового. Пауза в счёт не идёт, а перезапуск не пропускается,
    /// даже если главный поток был занят и опрос перескочил его срок.
    public struct Progress: Sendable {
        private var began: Double
        private var last: Double
        private var shown = Stage.quiet
        private var retried = false

        public init(at now: Double) { began = now; last = now }

        /// Новая ступень; nil — ничего не изменилось.
        public mutating func tick(at now: Double, paused: Bool = false) -> Stage? {
            defer { last = now }
            if paused { began += now - last; return nil }
            var stage = MicStartWatch.stage(after: now - began)
            if stage == .lost, !retried {
                stage = .restarting
                began = now - restartAfter  // у нового рекордера полный срок
            }
            if stage == .restarting { retried = true }
            guard stage != shown else { return nil }
            shown = stage
            return stage
        }
    }

    /// Запись остановили, а звука так и не было: сразу сказать об этом, а не распознавать пустоту.
    public static func failsStop(heard: Bool, after seconds: Double) -> Bool { !heard && seconds >= failStopAfter }
}
