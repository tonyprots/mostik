import Foundation

// REC-8: в каком виде хранить звук встречи после расшифровки.
// Запись всегда идёт в WAV (PCM16, 16 кГц, моно): рекордер дописывает его на лету, живая расшифровка
// читает растущий файл. Перекодирование — только после удачной расшифровки, атомарно: новый файл рядом,
// проверка декодированием и длительностью, потом замена. Любой сбой — WAV остаётся, в лог строка.
// Решения здесь; кодек (`afconvert`, AVFoundation) — в MostikKit (`MeetingAudioCodec.swift`).

/// Формат хранения звука встречи — настройка «Формат звука встреч».
public enum MeetingAudioFormat: String, CaseIterable, Sendable {
    /// Без потерь: FLAC, примерно вдвое меньше WAV, звук бит в бит. Умолчание.
    case flac
    /// Компактно: Opus 24 кбит/с в CAF — примерно в 10 раз меньше WAV, речь разборчива.
    case compact
    /// Как записано: WAV без сжатия.
    case wav

    public static let `default`: MeetingAudioFormat = .flac

    /// Расширение файла дорожки в этом формате.
    public var fileExtension: String {
        switch self {
        case .flac: "flac"
        case .compact: "caf"
        case .wav: "wav"
        }
    }

    /// Битрейт Opus для «Компактно»: 24 кбит/с — речь 16 кГц без заметных артефактов.
    public static let compactBitRate = 24_000

    /// Чем был записан файл по его расширению; nil — не звук встречи.
    public static func of(fileName name: String) -> MeetingAudioFormat? {
        switch (name as NSString).pathExtension.lowercased() {
        case "wav": .wav
        case "flac": .flac
        case "caf": .compact
        default: nil
        }
    }

    /// Значение настройки: неизвестное (правили руками, версия новее) — умолчание.
    public static func setting(_ raw: String?) -> MeetingAudioFormat {
        raw.flatMap(MeetingAudioFormat.init(rawValue:)) ?? .default
    }

    /// Во сколько раз примерно меньше WAV — для оценки «Сжать старые записи». FLAC на речи с паузами
    /// даёт 0,4–0,6 от WAV; берём 0,55, чтобы не обещать лишнего. Opus 24 кбит/с против 256 кбит/с PCM.
    public var sizeRatio: Double {
        switch self {
        case .flac: 0.55
        case .compact: Double(Self.compactBitRate + 2_000) / 256_000
        case .wav: 1
        }
    }
}

/// Имена файлов дорожек. В `recording.segments` манифеста и в `sync.jsonl` остаётся имя, под которым
/// сегмент записывался (`mic.wav`, `mic.2.wav`); на диске после сжатия он `mic.flac` или `mic.caf`.
/// Читатели ищут файл по основе имени — так старые манифесты и записи без сжатия работают как раньше.
public enum MeetingAudioName {
    /// Расширения дорожек в порядке предпочтения: WAV — исходник, пока он есть, он и правда.
    public static let extensions = ["wav", "flac", "caf"]

    /// `mic.wav`, `system.2.flac`, `mic.caf`…
    public static func isAudio(_ name: String) -> Bool {
        name.range(of: #"^(mic|system)(\.\d+)?\.(wav|flac|caf)$"#, options: .regularExpression) != nil
    }

    /// Основа имени без расширения: `mic.2.wav` → `mic.2`.
    public static func stem(_ name: String) -> String {
        (name as NSString).deletingPathExtension
    }

    /// Имя в другом формате: `mic.2.wav` → `mic.2.flac`.
    public static func name(_ logical: String, as format: MeetingAudioFormat) -> String {
        stem(logical) + "." + format.fileExtension
    }

    /// Файл сегмента на диске: сначала имя как записано, потом сжатые варианты. nil — звука нет.
    public static func resolve(_ folder: URL, _ logical: String,
                               exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> URL? {
        let base = stem(logical)
        let ordered = [(logical as NSString).pathExtension.lowercased()] + extensions
        var seen: Set<String> = []
        for ext in ordered where !ext.isEmpty && seen.insert(ext).inserted {
            let url = folder.appendingPathComponent(base + "." + ext)
            if exists(url.path) { return url }
        }
        return nil
    }

    /// Временное имя при перекодировании: скрытое (ни один читатель не примет его за дорожку),
    /// расширение — настоящее, чтобы кодек и декодер узнали формат: `mic.flac` → `.mic.partial.flac`.
    public static func partial(_ target: String) -> String {
        ".\(stem(target)).partial.\((target as NSString).pathExtension)"
    }

    /// Недописанная копия от `partial`: `.mic.partial.flac`, `.system.2.partial.caf`.
    public static func isPartial(_ name: String) -> Bool {
        name.range(of: #"^\.(mic|system)(\.\d+)?\.partial\.(wav|flac|caf)$"#, options: .regularExpression) != nil
    }
}

/// Когда перекодировать и что писать в манифест.
public enum MeetingAudioStorage {
    /// Допуск по длительности после перекодирования: Opus выравнивает по кадрам 20 мс, CAF хранит
    /// точное число кадров; 50 мс — с запасом, но меньше любого слова.
    public static let durationTolerance: Double = 0.05

    /// Что мешает сжать звук этой папки; nil — можно.
    public enum Block: String, Equatable, Sendable {
        case formatIsWAV = "format_wav"
        case recording
        case transcriptNotDone = "transcript_not_done"
        case audioRemoved = "audio_removed"
        case textOnlyNotSilenced = "text_only_not_silenced"
        case nothingToCompress = "nothing"
    }

    /// Сжимать ли звук. Только после удачной расшифровки (`transcript.status == done`), не во время записи,
    /// не раньше, чем «только текст» затёр свои отрезки (затирание пишет нули в WAV на месте).
    public static func block(manifest: [String: Any]?, wavFiles: [String], format: MeetingAudioFormat,
                             recording: Bool) -> Block? {
        if format == .wav { return .formatIsWAV }
        if recording { return .recording }
        let transcript = (manifest?["transcript"] as? [String: Any])?["status"] as? String
        guard transcript == "done" else { return .transcriptNotDone }
        let audio = manifest?["audio"] as? [String: Any]
        if audio?["kept"] as? Bool == false { return .audioRemoved }
        if let block = TextOnlyRanges.fromManifest(manifest), !block.spans.isEmpty {
            let raw = manifest?["text_only"] as? [String: Any]
            if raw?["silenced_at"] == nil { return .textOnlyNotSilenced }
        }
        if wavFiles.isEmpty { return .nothingToCompress }
        return nil
    }

    /// WAV-дорожки папки (по списку файлов), которые ещё не сжаты.
    public static func wavFiles(_ names: [String]) -> [String] {
        names.filter { MeetingAudioName.isAudio($0) && MeetingAudioFormat.of(fileName: $0) == .wav }.sorted()
    }

    /// Сошлась ли длительность: декодированное против исходного, в кадрах.
    public static func durationMatches(sourceFrames: Int64, decodedFrames: Int64, sampleRate: Double = 16_000) -> Bool {
        guard sourceFrames >= 0, decodedFrames >= 0, sampleRate > 0 else { return false }
        return abs(Double(sourceFrames - decodedFrames)) / sampleRate <= durationTolerance
    }

    /// Заплатка манифеста после сжатия: формат, когда, сколько было и стало. `files` манифест пересчитает сам.
    public static func manifestPatch(format: MeetingAudioFormat, originalBytes: Int64, storedBytes: Int64,
                                     date: Date) -> [String: Any] {
        ["audio": ["storage": format.rawValue, "compressed_at": MeetingFolder.iso(date),
                   "original_bytes": originalBytes, "stored_bytes": storedBytes]]
    }

    /// Оценка для «Сжать старые записи»: сколько займёт после сжатия.
    public static func estimate(wavBytes: Int64, format: MeetingAudioFormat) -> Int64 {
        Int64((Double(wavBytes) * format.sizeRatio).rounded())
    }

    /// Строка-оценка для кнопки: «12 встреч, 8,4 ГБ → около 4,6 ГБ».
    public static func estimateText(meetings: Int, wavBytes: Int64, format: MeetingAudioFormat) -> String {
        let before = ModelCatalog.size(wavBytes, russian: UIText.isRussian)
        let after = ModelCatalog.size(estimate(wavBytes: wavBytes, format: format), russian: UIText.isRussian)
        let count = UIText.plural(meetings, ru: "встреча", "встречи", "встреч", en: "meeting", "meetings")
        return count + ", " + before + UIText.pick(" → около ", " → about ") + after
    }
}
