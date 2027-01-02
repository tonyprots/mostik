import Foundation

/// Раскладывает ли приложение звонка голоса по стерео. Если да, по балансу левого и правого каналов
/// собеседников можно отличать друг от друга, пока дорожка не сведена в моно. Считаем на ходу, звук
/// не храним: в журнал в конце записи идёт одна строка долей.
public struct StereoSpread: Equatable, Sendable {
    /// Буферы тише не считаются: в тишине баланс случайный (−60 дБ).
    public static let quiet = 1e-6
    /// С такого перекоса энергии голос считается сдвинутым вбок.
    public static let offCentre = 0.2

    public private(set) var loud = 0.0
    public private(set) var left = 0.0
    public private(set) var right = 0.0
    /// Громкие секунды, где каналы вообще различаются.
    public private(set) var different = 0.0
    public init() {}

    /// Буфер: средняя энергия левого и правого каналов и их разности, длина в секундах.
    public mutating func add(left l: Double, right r: Double, side: Double, seconds: Double) {
        guard l + r > Self.quiet, seconds > 0 else { return }
        loud += seconds
        if side > 0.001 * (l + r) { different += seconds }
        let balance = (r - l) / (r + l)
        if balance < -Self.offCentre { left += seconds } else if balance > Self.offCentre { right += seconds }
    }

    /// Строка журнала; громкого звука не было — nil.
    public var summary: String? {
        guard loud >= 1 else { return nil }
        func percent(_ value: Double) -> Int { Int((value / loud * 100).rounded()) }
        return "system stereo: loud \(Int(loud)) s, channels differ \(percent(different))%, left \(percent(left))%, right \(percent(right))%"
    }
}
