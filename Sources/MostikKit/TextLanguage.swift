import Foundation
import MostikCore
import NaturalLanguage

/// Язык готового текста. Короткую фразу легко принять за родственный язык,
/// поэтому выбор — только из языков человека (`LanguageChoice.used`) и английского.
public enum TextLanguage {
    public static func guess(_ text: String, among languages: [String]) -> String? {
        let recognizer = NLLanguageRecognizer()
        let candidates = LanguageChoice.normalize(languages + ["en"])
        recognizer.languageConstraints = candidates.flatMap(identifiers)
        recognizer.processString(text)
        guard let found = recognizer.dominantLanguage else { return nil }
        return DictationLanguages.normalize(found.rawValue)
    }

    /// Система зовёт норвежский «nb», а китайский делит на упрощённый и традиционный.
    private static func identifiers(_ code: String) -> [NLLanguage] {
        switch code {
        case "no": return [.norwegian]
        case "zh": return [.simplifiedChinese, .traditionalChinese]
        default: return [NLLanguage(rawValue: code)]
        }
    }
}
