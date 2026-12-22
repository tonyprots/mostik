import AVFoundation
import Foundation
import MostikCore

// REC-8: чтение дорожек встречи в любом формате хранения и сжатие WAV после расшифровки.
// Кодируем системным `/usr/bin/afconvert` (FLAC и Opus умеет сам macOS, новых зависимостей нет),
// читаем и проверяем — AVFoundation. Решения — `MeetingAudioStorage` в MostikCore.

/// PCM16 16 кГц моно из файла дорожки: WAV — напрямую по байтам, FLAC и Opus/CAF — через AVAudioFile.
public enum MeetingAudioReader {
    static let header = 44

    /// Кадров (сэмплов) в файле; nil — файла нет или он не читается.
    public static func frames(_ url: URL) -> Int64? {
        if MeetingAudioFormat.of(fileName: url.lastPathComponent) == .wav {
            guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int else { return nil }
            return Int64(max(0, size - header) / 2)
        }
        guard let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true) else { return nil }
        return file.length
    }

    /// Длительность в секундах.
    public static func seconds(_ url: URL) -> Double? {
        if MeetingAudioFormat.of(fileName: url.lastPathComponent) == .wav { return frames(url).map { Double($0) / 16_000 } }
        guard let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true),
              file.processingFormat.sampleRate > 0 else { return nil }
        return Double(file.length) / file.processingFormat.sampleRate
    }

    /// Кадры `[from, from + count)` как PCM16 LE. Короче — если файл кончился.
    public static func pcm16(_ url: URL, from: Int64, count: Int) -> Data {
        guard count > 0, from >= 0 else { return Data() }
        if MeetingAudioFormat.of(fileName: url.lastPathComponent) == .wav {
            return MeetingAudioFiles.read(url, from: Int(from) * 2, count: count * 2)
        }
        guard let file = try? AVAudioFile(forReading: url, commonFormat: .pcmFormatInt16, interleaved: true),
              from < file.length else { return Data() }
        file.framePosition = from
        let wanted = AVAudioFrameCount(min(Int64(count), file.length - from))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: wanted),
              (try? file.read(into: buffer, frameCount: wanted)) != nil,
              let channel = buffer.int16ChannelData?[0] else { return Data() }
        // Стерео (чужой файл) — берём первый канал: дорожки Mostik всегда моно.
        let stride = Int(file.processingFormat.channelCount)
        var out = [Int16](repeating: 0, count: Int(buffer.frameLength))
        for i in out.indices { out[i] = channel[i * stride] }
        return out.withUnsafeBufferPointer { Data(buffer: $0) }
    }
}

/// Сжатие WAV-дорожек папки встречи — атомарно и с проверкой.
public enum MeetingAudioCodec {
    public static let afconvert = "/usr/bin/afconvert"

    public enum Failure: Error, Equatable {
        case encoder(String)
        case verify(String)
        case replace(String)
    }

    public struct Result: Equatable, Sendable {
        public var converted: [String] = []
        public var failed: [String: String] = [:]
        /// Сжатый файл был готов, но заменить WAV не дали (папку взяли в работу): WAV остаётся, без сбоя.
        public var deferred: [String] = []
        public var originalBytes: Int64 = 0
        public var storedBytes: Int64 = 0
        public init() {}
    }

    /// Аргументы `afconvert` для формата.
    public static func arguments(source: URL, target: URL, format: MeetingAudioFormat) -> [String] {
        switch format {
        case .flac: ["-f", "flac", "-d", "flac", source.path, target.path]
        case .compact: ["-f", "caff", "-d", "opus", "-b", String(MeetingAudioFormat.compactBitRate), source.path, target.path]
        case .wav: ["-f", "WAVE", "-d", "LEI16@16000", "-c", "1", source.path, target.path]
        }
    }

    /// Шаг замены под контролем вызывающего: он заново проверяет, можно ли менять звук этой папки, — под тем
    /// же замком, под которым ставятся повтор расшифровки, хук и Корзина, — и только тогда зовёт `replace`.
    /// false — нельзя: сжатое выбрасывается, WAV остаётся, остальные дорожки папки не трогаются.
    public typealias Gate = (_ replace: () throws -> Void) throws -> Bool

    /// Без внешних проверок — для синтетики и утилит.
    public static let ungated: Gate = { replace in
        try replace()
        return true
    }

    /// Сжать все WAV-дорожки папки. Каждый файл: новый рядом под скрытым именем → проверка → `gate` → на место →
    /// WAV удаляется. Сбой любого шага — WAV остаётся, недописанное убирается, причина — в `failed` и в `log`.
    public static func compress(folder: URL, format: MeetingAudioFormat, log: (String) -> Void = { _ in },
                                gate: Gate = ungated) -> Result {
        var result = Result()
        guard format != .wav else { return result }
        let fm = FileManager.default
        for name in MeetingAudioStorage.wavFiles(MeetingFolder.audioFiles(folder)) {
            let source = folder.appendingPathComponent(name)
            let targetName = MeetingAudioName.name(name, as: format)
            let target = folder.appendingPathComponent(targetName)
            let partial = folder.appendingPathComponent(MeetingAudioName.partial(targetName))
            try? fm.removeItem(at: partial)
            // Прошлый раз упал между «на место» и «удалить WAV»: сжатый не доверяем, делаем заново.
            if fm.fileExists(atPath: target.path) { try? fm.removeItem(at: target) }
            do {
                try encode(source: source, target: partial, format: format)
                try verify(source: source, encoded: partial, format: format)
                let before = size(source)
                let allowed = try gate {
                    // WAV успели убрать (Корзина после сводки, «только текст»): сжатую копию не ставим.
                    guard fm.fileExists(atPath: source.path) else { throw Failure.replace("source gone") }
                    try fm.moveItem(at: partial, to: target)
                    do {
                        try fm.removeItem(at: source)
                    } catch {
                        // WAV забрали между проверкой и удалением — сжатая копия не должна пережить его.
                        if !fm.fileExists(atPath: source.path) { try? fm.removeItem(at: target) }
                        // Иначе оба файла на месте — читатели берут WAV; следующий прогон повторит.
                        throw Failure.replace(error.localizedDescription)
                    }
                }
                guard allowed else {
                    try? fm.removeItem(at: partial)
                    result.deferred.append(name)
                    log("compress \(name) → \(format.rawValue) deferred: meeting is busy, WAV kept")
                    break
                }
                result.converted.append(name)
                result.originalBytes += before
                result.storedBytes += size(target)
            } catch {
                try? fm.removeItem(at: partial)
                let why = describe(error)
                result.failed[name] = why
                log("compress \(name) → \(format.rawValue) failed, WAV kept: \(logReason(error))")
            }
        }
        return result
    }

    static func encode(source: URL, target: URL, format: MeetingAudioFormat) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: afconvert)
        process.arguments = arguments(source: source, target: target, format: format)
        process.environment = ToolEnvironment.minimal(ProcessInfo.processInfo.environment)
        let errors = Pipe()
        process.standardError = errors
        process.standardOutput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw Failure.encoder(error.localizedDescription)
        }
        let message = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, FileManager.default.fileExists(atPath: target.path) else {
            let text = String(decoding: message.prefix(300), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure.encoder("afconvert exit \(process.terminationStatus)\(text.isEmpty ? "" : ": " + text)")
        }
    }

    /// Новый файл декодируется целиком и совпадает по длительности; FLAC — ещё и сэмпл в сэмпл.
    static func verify(source: URL, encoded: URL, format: MeetingAudioFormat) throws {
        guard let sourceFrames = MeetingAudioReader.frames(source) else { throw Failure.verify("source unreadable") }
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: encoded, commonFormat: .pcmFormatInt16, interleaved: true)
        } catch {
            throw Failure.verify("decode: \(error.localizedDescription)")
        }
        guard file.processingFormat.sampleRate == 16_000, file.processingFormat.channelCount == 1 else {
            throw Failure.verify("format \(file.processingFormat.sampleRate) Hz × \(file.processingFormat.channelCount)")
        }
        let chunk: AVAudioFrameCount = 16_000 * 30
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk) else {
            throw Failure.verify("buffer")
        }
        let exact = format == .flac
        var decoded: Int64 = 0
        while file.framePosition < file.length {
            do {
                try file.read(into: buffer, frameCount: chunk)
            } catch {
                throw Failure.verify("decode at \(decoded): \(error.localizedDescription)")
            }
            let n = Int(buffer.frameLength)
            if n == 0 { break }
            if exact, let channel = buffer.int16ChannelData?[0] {
                let original = MeetingAudioReader.pcm16(source, from: decoded, count: n)
                let same = original.withUnsafeBytes { raw -> Bool in
                    let values = raw.bindMemory(to: Int16.self)
                    guard values.count == n else { return false }
                    for i in 0..<n where Int16(littleEndian: values[i]) != channel[i] { return false }
                    return true
                }
                guard same else { throw Failure.verify("samples differ near frame \(decoded)") }
            }
            decoded += Int64(n)
        }
        guard MeetingAudioStorage.durationMatches(sourceFrames: sourceFrames, decodedFrames: decoded) else {
            throw Failure.verify("duration \(decoded) vs \(sourceFrames) frames")
        }
        if exact && decoded != sourceFrames { throw Failure.verify("length \(decoded) vs \(sourceFrames) frames") }
    }

    /// Брошенные недописанные копии (`.mic.partial.flac`): приложение закрыли посреди сжатия.
    /// Скрытые — ни читатели, ни Корзина, ни удаление звука их не видят, поэтому убираем при запуске.
    @discardableResult
    public static func removeAbandonedPartials(folder: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let stale = names.filter(MeetingAudioName.isPartial)
        for name in stale { try? FileManager.default.removeItem(at: folder.appendingPathComponent(name)) }
        return stale
    }

    static func size(_ url: URL) -> Int64 {
        Int64(((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int) ?? 0)
    }

    /// Причина сбоя для app.log: вид сбоя, код выхода afconvert и признаки через `LogLine.diagnostic`.
    /// Сырой stderr afconvert и описания Cocoa несут пути с логином — они остаются только в `failed`.
    public static func logReason(_ error: Error) -> String {
        switch error {
        case Failure.encoder(let why):
            let exit = why.range(of: #"^afconvert exit -?\d+"#, options: .regularExpression).map { String(why[$0]) + " " } ?? ""
            return "encoder: \(exit)\(LogLine.diagnostic(why))"
        case Failure.verify(let why): return "verify: \(LogLine.diagnostic(why))"
        case Failure.replace(let why): return "replace: \(LogLine.diagnostic(why))"
        default: return "\(type(of: error)): \(LogLine.diagnostic(error.localizedDescription))"
        }
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case Failure.encoder(let why): "encoder: \(why)"
        case Failure.verify(let why): "verify: \(why)"
        case Failure.replace(let why): "replace: \(why)"
        default: error.localizedDescription
        }
    }
}
