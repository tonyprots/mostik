/// С какого шага открыть онбординг (0 — микрофон, 1 — Универсальный доступ, 2 — встречи).
///
/// Право вставлять macOS даёт только новому процессу, поэтому Mostik перезапускается сам, как только
/// выдан Универсальный доступ. После такого перезапуска окно возвращается на тот же шаг и говорит
/// «Доступ получен»: иначе оно исчезало и появлялось уже на другом шаге, как после сбоя.
public struct OnboardingStart: Equatable, Sendable {
    /// Метка в UserDefaults: перезапуск случился при открытом онбординге.
    public static let relaunchKey = "onboarding.returnAfterAccess"

    public let step: Int
    /// Показать «Доступ получен» вместо просьбы о доступе.
    public let accessJustGranted: Bool

    public init(microphone: Bool, accessibility: Bool, postEvents: Bool, relaunchedForAccess: Bool) {
        let access = accessibility && postEvents
        accessJustGranted = relaunchedForAccess && microphone && access
        step = !microphone ? 0 : (!access || accessJustGranted ? 1 : 2)
    }
}
