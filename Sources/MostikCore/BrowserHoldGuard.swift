import Foundation

/// Удержание клавиши записи в браузере (2026-11-09, Антон): ⌘+клик по вкладке — не диктовка.
/// В браузере запись по удержанию начинается, только когда в фокусе поле ввода.
public enum BrowserHoldGuard {
    /// Браузеры по bundle id: здесь же их берёт контекст причёсывания (`PolishContextReader`).
    public static let browsers: Set<String> = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome", "com.google.Chrome.beta",
        "com.microsoft.edgemac", "company.thebrowser.Browser", "com.brave.Browser", "ru.yandex.desktop.yandex-browser",
        "org.mozilla.firefox", "app.zen-browser.zen", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
    ]

    /// `field` — поле в фокусе; nil — AX недоступен: тогда не мешаем, как было раньше.
    public static func allowsStart(frontBundleID: String, field: FieldSnapshot?) -> Bool {
        guard browsers.contains(frontBundleID), let field else { return true }
        return field.editable == .yes
    }

    /// Отказы, после которых человек явно хотел диктовать: два быстрых нажатия подряд без клика и клавиш.
    /// Одиночный отказ молчит: это обычно ⌘+клик или сочетание, и плашка на каждый мешала бы.
    public struct Refusals: Equatable, Sendable {
        /// От начала первого нажатия до начала второго: тап и пауза двойного нажатия (0,3 + 0,4 с).
        public static let window: Double = 0.7
        private var lastAt: Double?

        public init() {}

        /// Нажатие в `time` отклонено; `quietFor` — сколько секунд не было кликов и обычных клавиш.
        /// true — пора объяснить, почему запись не началась.
        public mutating func refused(at time: Double, quietFor: Double) -> Bool {
            defer { lastAt = time }
            guard let lastAt, time >= lastAt, time - lastAt <= Self.window else { return false }
            return quietFor > time - lastAt
        }
    }
}
