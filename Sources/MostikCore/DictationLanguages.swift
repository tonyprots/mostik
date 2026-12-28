import Foundation

/// Языки диктовки и встреч с их собственными названиями: человек ищет в списке «Deutsch», а не «Немецкий».
/// Русский распознаёт GigaAM, `parakeet` — Parakeet, остальные — Whisper Turbo. Список тот же и в том же порядке, что в движке
/// (`languages.py`); расхождение ловит `engine/tests/test_languages.py`, он читает строки ниже.
/// Язык интерфейса сюда не относится: он выбирается по языку системы (`UIText.isRussian`).
public enum DictationLanguages {
    public static let all: [(code: String, name: String)] = [
        ("ru", "Русский"),
        ("en", "English"),
        ("af", "Afrikaans"),
        ("ar", "العربية"),
        ("az", "Azərbaycan"),
        ("be", "Беларуская"),
        ("bg", "Български"),
        ("bs", "Bosanski"),
        ("ca", "Català"),
        ("cs", "Čeština"),
        ("cy", "Cymraeg"),
        ("da", "Dansk"),
        ("de", "Deutsch"),
        ("el", "Ελληνικά"),
        ("es", "Español"),
        ("et", "Eesti"),
        ("fa", "فارسی"),
        ("fi", "Suomi"),
        ("fr", "Français"),
        ("gl", "Galego"),
        ("he", "עברית"),
        ("hi", "हिन्दी"),
        ("hr", "Hrvatski"),
        ("hu", "Magyar"),
        ("hy", "Հայերեն"),
        ("id", "Bahasa Indonesia"),
        ("is", "Íslenska"),
        ("it", "Italiano"),
        ("ja", "日本語"),
        ("kk", "Қазақ тілі"),
        ("kn", "ಕನ್ನಡ"),
        ("ko", "한국어"),
        ("lt", "Lietuvių"),
        ("lv", "Latviešu"),
        ("mi", "Te Reo Māori"),
        ("mk", "Македонски"),
        ("mr", "मराठी"),
        ("ms", "Bahasa Melayu"),
        ("ne", "नेपाली"),
        ("nl", "Nederlands"),
        ("no", "Norsk"),
        ("pl", "Polski"),
        ("pt", "Português"),
        ("ro", "Română"),
        ("sk", "Slovenčina"),
        ("sl", "Slovenščina"),
        ("sr", "Српски"),
        ("sv", "Svenska"),
        ("sw", "Kiswahili"),
        ("ta", "தமிழ்"),
        ("th", "ไทย"),
        ("tl", "Filipino"),
        ("tr", "Türkçe"),
        ("uk", "Українська"),
        ("ur", "اردو"),
        ("vi", "Tiếng Việt"),
        ("zh", "中文"),
    ]

    /// Языки, которые Parakeet распознаёт точнее Whisper (`catalog.PARAKEET_LANGUAGES`, совпадение проверяет тот же тест).
    public static let parakeet: Set<String> = ["cs", "de", "es", "fr", "hr", "it", "nl", "pl", "ro", "sk"]

    public static let codes: [String] = all.map { $0.code }

    /// macOS и Whisper зовут один язык по-разному.
    private static let aliases: [String: String] = [
        "nb": "no", "nn": "no", "iw": "he", "fil": "tl", "in": "id", "cmn": "zh",
    ]

    /// «de-DE» → «de», «nb_NO» → «no»; язык не из списка — nil.
    public static func normalize(_ code: String) -> String? {
        let base = code.lowercased().replacingOccurrences(of: "_", with: "-")
            .split(separator: "-").first.map(String.init) ?? ""
        let known = aliases[base] ?? base
        return codes.contains(known) ? known : nil
    }

    /// Название на самом языке; незнакомый код — как есть, заглавными.
    public static func name(_ code: String) -> String {
        all.first { $0.code == code }?.name ?? code.uppercased()
    }

    /// Есть ли у языка свои правила речи, слова-паразиты и модель перепроверки: пока это русский и английский.
    public static func hasSpeechRules(_ code: String) -> Bool { code == "ru" || code == "en" }

    /// Короткий список для начала меню: выбранные языки, языки Mac и английский.
    public static func suggested(chosen: [String], preferred: [String] = Locale.preferredLanguages) -> [String] {
        LanguageChoice.normalize(chosen + preferred + ["en"])
    }

    /// Остальные языки — по алфавиту их названий.
    public static func others(except shown: [String]) -> [String] {
        let rest = all.filter { !shown.contains($0.code) }
        return rest.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.map { $0.code }
    }
}
