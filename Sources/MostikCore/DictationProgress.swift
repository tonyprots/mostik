import Foundation

/// Полоса в плашке после отпускания клавиши. Событий о ходе у движка одно–три на диктовку: прямо по ним
/// полоса стояла бы и прыгала. Поэтому событие задаёт не место, а скорость: движок присылает прогноз, сколько
/// осталось до готового текста (`eta_ms`), и полоса едет к концу сама. Одна на все этапы, назад не ходит.
public struct DictationProgress: Equatable, Sendable {
    /// Какую часть оставшегося пути полоса проходит ровно за прогноз; остальное — запас на опоздание.
    public static let onTime = 0.85
    /// Прогноза нет (первая диктовка после запуска движка), с.
    public static let unknownRemaining: TimeInterval = 4
    /// Совсем короткий прогноз: полоса всё равно должна проехать, а не прыгнуть, с.
    public static let minRemaining: TimeInterval = 0.3
    /// За сколько полоса добегает до конца, когда текст готов, с.
    public static let finishRun: TimeInterval = 0.2
    /// Сколько держать полосу перед итогом, с: пробег до конца и мгновение на полные 100 %.
    public static let finishHold: TimeInterval = 0.3

    /// Доля в момент `since`.
    public let from: Double
    public let since: Date
    public let remaining: TimeInterval
    public let isFinished: Bool

    public init(from: Double = 0, at since: Date = Date(), remaining: TimeInterval? = nil) {
        self.init(from: from, since: since, remaining: max(remaining ?? Self.unknownRemaining, Self.minRemaining),
                  isFinished: false)
    }

    private init(from: Double, since: Date, remaining: TimeInterval, isFinished: Bool) {
        self.from = min(max(from, 0), 1)
        self.since = since
        self.remaining = remaining
        self.isFinished = isFinished
    }

    /// Новый прогноз: полоса продолжает с того же места с другой скоростью.
    public func expecting(_ remaining: TimeInterval?, at now: Date) -> DictationProgress {
        guard !isFinished else { return self }
        // Событие без прогноза ничего не уточняет: едем как ехали.
        guard let remaining else { return self }
        return DictationProgress(from: shown(at: now), at: now, remaining: remaining)
    }

    /// Текст готов: быстро, но видимо добежать до 100 %.
    public func finished(at now: Date) -> DictationProgress {
        guard !isFinished else { return self }
        return DictationProgress(from: shown(at: now), since: now, remaining: Self.finishRun, isFinished: true)
    }

    /// Видимая доля 0…1. До срока — равномерно, после — всё медленнее, но не останавливаясь;
    /// 100 % бывает только по готовности.
    public func shown(at now: Date) -> Double {
        let x = max(now.timeIntervalSince(since), 0) / remaining
        if isFinished { return from + (1 - from) * min(x, 1) }
        let late = 1 - Self.onTime
        // Наклон хвоста в точке x = 1 равен наклону прямой: перелома скорости на сроке не видно.
        let part = x <= 1 ? Self.onTime * x : 1 - late / (1 + (x - 1) * Self.onTime / late)
        return from + (1 - from) * part
    }
}
