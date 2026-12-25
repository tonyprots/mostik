import AVFoundation
import Foundation
import MostikCore

/// Звуковая дорожка аудио- или видеофайла → WAV 16 кГц, моно, PCM16 — формат дорожек встречи.
/// Декодирует и сводит каналы AVFoundation (`AVAssetReaderAudioMixOutput`), пишет потоком:
/// часовой файл не держится в памяти. Исходный файл не меняется.
public enum AudioFileImporter {
    public static let sampleRate = 16_000

    /// - Returns: длительность записанного звука в секундах.
    /// - Throws: `MeetingImport.Failure` или `CancellationError`.
    public static func convert(_ source: URL, to target: URL,
                               progress: @escaping @Sendable (Double) -> Void) async throws -> Double {
        let asset = AVURLAsset(url: source)
        let tracks: [AVAssetTrack]
        let total: Double
        do {
            tracks = try await asset.loadTracks(withMediaType: .audio)
            total = try await asset.load(.duration).seconds
        } catch {
            throw failure(for: source, error)
        }
        guard !tracks.isEmpty else { throw MeetingImport.Failure.noAudio }
        let reader: AVAssetReader
        do { reader = try AVAssetReader(asset: asset) } catch { throw failure(for: source, error) }
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw MeetingImport.Failure.unreadable }
        reader.add(output)
        guard reader.startReading() else { throw failure(for: source, reader.error) }

        let writer = try WAVWriter(url: target, sampleRate: sampleRate)
        var lastReport = -1.0
        do {
            while let buffer = output.copyNextSampleBuffer() {
                try Task.checkCancellation()
                if let block = CMSampleBufferGetDataBuffer(buffer) {
                    var length = 0
                    var pointer: UnsafeMutablePointer<Int8>?
                    if CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length,
                                                   dataPointerOut: &pointer) == kCMBlockBufferNoErr, let pointer,
                       CMBlockBufferIsRangeContiguous(block, atOffset: 0, length: length) {
                        writer.append(Data(bytes: pointer, count: length))
                    } else {
                        // Несплошной блок — копией.
                        var data = Data(count: CMBlockBufferGetDataLength(block))
                        _ = data.withUnsafeMutableBytes { raw in
                            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: raw.count, destination: raw.baseAddress!)
                        }
                        writer.append(data)
                    }
                }
                // Диск заполнился: дальше писать некуда, а обрезанная запись не должна сойти за целую.
                if writer.failed { throw MeetingImport.Failure.notWritten }
                if total > 0 {
                    let at = CMSampleBufferGetPresentationTimeStamp(buffer).seconds
                    let share = min(max(at / total, 0), 1)
                    if share - lastReport >= 0.01 { lastReport = share; progress(share) }
                }
            }
        } catch {
            reader.cancelReading()
            writer.close()
            throw error
        }
        writer.close()
        guard !writer.failed else { throw MeetingImport.Failure.notWritten }
        guard reader.status == .completed else { throw failure(for: source, reader.error) }
        progress(1)
        let seconds = Double(writer.dataBytes) / Double(sampleRate * 2)
        guard seconds >= 1 else { throw MeetingImport.Failure.tooShort }
        return seconds
    }

    private static func failure(for source: URL, _ error: Error?) -> Error {
        if let error, error is CancellationError { return error }
        let ns = error as NSError?
        // «Формат не поддерживается» у AVFoundation — свои коды; так отвечают WebM и MKV (OGG, Opus и FLAC macOS 26 открывает).
        let unsupported: Set<Int> = [AVError.fileFormatNotRecognized.rawValue, AVError.decoderNotFound.rawValue,
                                     AVError.failedToParse.rawValue, -11829, -11828]
        if let ns, ns.domain == AVFoundationErrorDomain, unsupported.contains(ns.code) {
            return MeetingImport.Failure.unsupported(ext: source.pathExtension.lowercased())
        }
        return MeetingImport.Failure.unreadable
    }
}

extension MeetingImport.Failure: LocalizedError {
    public var errorDescription: String? { text }
}
