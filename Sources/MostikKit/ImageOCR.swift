import Foundation
import ImageIO
import MostikCore
import Vision

/// Языки текста на экране: те, на которых человек говорит, языки Mac и английский — из тех, что знает Vision.
public enum OCRLanguages {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var chosen: [String] = ["ru", "en"]

    /// Коды языков диктовки (`LanguageChoice.used`); зовётся при запуске и смене настроек.
    public static func use(_ codes: [String], preferred: [String] = Locale.preferredLanguages) {
        let list = ordered(codes, preferred: preferred)
        lock.withLock { chosen = list }
    }

    /// Порядок для Vision — это приоритет. Русский — первым: иначе кириллица читается латиницей.
    static func ordered(_ codes: [String], preferred: [String]) -> [String] {
        let list = LanguageChoice.normalize(codes.filter { $0 != "en" } + preferred + ["en"])
        return list.filter { $0 == "ru" } + list.filter { $0 != "ru" && $0 != "en" } + ["en"]
    }

    public static func pick(for request: VNRecognizeTextRequest) -> [String] {
        let known = (try? request.supportedRecognitionLanguages()) ?? []
        let codes = lock.withLock { chosen }
        let found = codes.compactMap { code in known.first { DictationLanguages.normalize($0) == code } }
        return found.isEmpty ? ["en-US"] : found
    }
}

/// Текст с картинки локально через Vision (W23): облачная модель картинок не видит, ей идёт подпись
/// и этот текст. Ничего не отправляется; результат кладётся рядом: `<картинка>.ocr.txt`.
public enum ImageOCR {
    public static func recognize(_ url: URL, languages: [String]? = nil) -> String {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return "" }
        return recognize(image, languages: languages)
    }

    public static func recognize(_ image: CGImage, languages: [String]? = nil) -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = languages ?? OCRLanguages.pick(for: request)
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do { try handler.perform([request]) } catch { return "" }
        let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
        return lines.joined(separator: "\n")
    }

    /// Файл рядом с картинкой, его читает движок (`meeting_ai.ocr_sidecar`).
    public static func sidecar(for image: URL) -> URL {
        image.deletingLastPathComponent().appendingPathComponent(image.lastPathComponent + ".ocr.txt")
    }
}
