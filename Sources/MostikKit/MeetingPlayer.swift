import AVFoundation
import Foundation
import MostikCore

/// Проигрыватель встречи целиком (плеер под расшифровкой): дорожки читаются с диска по сегментам,
/// не грузятся в память; скорость — `AVAudioUnitTimePitch` без смены высоты голоса.
/// Арифметика сегментов и позиции — `MeetingPlayback` в MostikCore.
/// Свой `AVAudioEngine` только на выход: микрофон диктовки он не трогает.
@MainActor
public final class MeetingPlayer {
    public enum LoadError: Error { case noAudio }

    private struct Track {
        let node: AVAudioPlayerNode
        let format: AVAudioFormat
        var files: [String: AVAudioFile]
        var pieces: [MeetingPlayback.Piece]
    }

    private let engine = AVAudioEngine()
    private let mixer = AVAudioMixerNode()
    private let pitch = AVAudioUnitTimePitch()
    private var tracks: [Track] = []
    /// Позиция, с которой последний раз ставили сегменты в очередь узлов.
    private var base: Double = 0
    /// Позиция на паузе (когда узлы стоят).
    private var parked: Double = 0
    private var ticker: Timer?
    private var configObserver: NSObjectProtocol?

    public private(set) var folder: URL?
    public private(set) var duration: Double = 0
    public private(set) var isPlaying = false
    public var rate: Float = 1 {
        didSet { pitch.rate = rate }
    }
    /// Позиция раз в ~0,1 с, пока играет.
    public var onTick: ((Double) -> Void)?
    /// Доиграла до конца или остановилась сама (сменилось устройство вывода и запуск не удался).
    public var onStop: (() -> Void)?

    public init() {
        engine.attach(mixer)
        engine.attach(pitch)
        engine.connect(mixer, to: pitch, format: nil)
        engine.connect(pitch, to: engine.mainMixerNode, format: nil)
        // Сменился выход (наушники, AirPods): движок останавливается сам — продолжаем с той же позиции.
        configObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                                                queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.configurationChanged() }
        }
    }

    deinit {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
    }

    /// Открыть встречу: файлы сегментов и длительность. Звука нет (удалён, «только текст») — `LoadError.noAudio`.
    @discardableResult
    public func load(folder: URL, segments: [MeetingSegment]) throws -> Double {
        if self.folder == folder, !tracks.isEmpty { return duration }
        unload()
        var segments = segments
        if segments.isEmpty {
            // Старые встречи и импорт без манифеста: дорожки по именам, со смещением 0.
            segments = MeetingWatchdog.Track.allCases.map { MeetingSegment(track: $0, file: "\($0.rawValue).wav", offset: 0) }
        }
        for kind in MeetingWatchdog.Track.allCases {
            var files: [String: AVAudioFile] = [:]
            var pieces: [MeetingPlayback.Piece] = []
            var format: AVAudioFormat?
            for segment in segments where segment.track == kind {
                // После сжатия (REC-8) `mic.wav` лежит как `mic.flac` или `mic.caf`.
                guard let url = MeetingAudioName.resolve(folder, segment.file) else { continue }
                guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { continue }
                if let format, format != file.processingFormat { continue }  // сегменты одной дорожки — одного формата
                format = file.processingFormat
                files[segment.file] = file
                pieces.append(.init(file: segment.file, offset: segment.offset,
                                    length: Double(file.length) / file.processingFormat.sampleRate))
            }
            guard let format, !pieces.isEmpty else { continue }
            let node = AVAudioPlayerNode()
            engine.attach(node)
            engine.connect(node, to: mixer, format: format)
            tracks.append(Track(node: node, format: format, files: files, pieces: pieces))
        }
        guard !tracks.isEmpty else { throw LoadError.noAudio }
        self.folder = folder
        duration = MeetingPlayback.duration(tracks.flatMap(\.pieces))
        parked = 0
        return duration
    }

    public var position: Double {
        guard isPlaying else { return parked }
        for track in tracks {
            if let nodeTime = track.node.lastRenderTime, nodeTime.isSampleTimeValid,
               let time = track.node.playerTime(forNodeTime: nodeTime) {
                return MeetingPlayback.clamp(base + max(0, Double(time.sampleTime) / time.sampleRate), duration: duration)
            }
        }
        return base
    }

    /// Играть с секунды `from` (nil — с того места, где стоит).
    public func play(from: Double? = nil) {
        guard !tracks.isEmpty else { return }
        var start = MeetingPlayback.clamp(from ?? position, duration: duration)
        if start >= duration - 0.2 { start = 0 }  // доиграли — «Играть» начинает сначала
        halt()
        do {
            if !engine.isRunning { engine.prepare(); try engine.start() }
        } catch {
            NSLog("Mostik player: engine start failed: \(error.localizedDescription)")
            return
        }
        schedule(from: start)
        // Узлы стартуют в один момент — дорожки звучат вместе.
        let at = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.05))
        for track in tracks { track.node.play(at: at) }
        isPlaying = true
        startTicker()
    }

    public func pause() {
        guard isPlaying else { return }
        parked = position
        halt()
        stopTicker()
        onTick?(parked)
    }

    public func toggle() { isPlaying ? pause() : play() }

    /// Перемотка: играет — продолжает с новой позиции, стоит — просто переставляет.
    public func seek(to seconds: Double) {
        let target = MeetingPlayback.clamp(seconds, duration: duration)
        if isPlaying { play(from: target) } else { parked = target; onTick?(target) }
    }

    public func skip(by seconds: Double) { seek(to: position + seconds) }

    /// Закрыть встречу: узлы и файлы отпускаются, движок останавливается.
    public func unload() {
        halt()
        stopTicker()
        for track in tracks { engine.detach(track.node) }
        tracks = []
        folder = nil
        duration = 0
        parked = 0
        if engine.isRunning { engine.stop() }
    }

    // MARK: - Внутреннее

    private func schedule(from start: Double) {
        base = start
        for track in tracks {
            let rate = track.format.sampleRate
            for cue in MeetingPlayback.cues(track.pieces, from: start) {
                guard let file = track.files[cue.file] else { continue }
                let first = AVAudioFramePosition(cue.startInFile * rate)
                guard first < file.length else { continue }
                let when = AVAudioTime(sampleTime: AVAudioFramePosition(cue.delay * rate), atRate: rate)
                track.node.scheduleSegment(file, startingFrame: first, frameCount: AVAudioFrameCount(file.length - first),
                                           at: when, completionHandler: nil)
            }
        }
    }

    /// Остановить узлы и снять очередь сегментов; позицию держит вызывающий.
    private func halt() {
        for track in tracks { track.node.stop() }
        isPlaying = false
    }

    private func startTicker() {
        stopTicker()
        ticker = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private func tick() {
        let now = position
        if now >= duration - 0.05 {
            parked = duration
            halt()
            stopTicker()
            onTick?(duration)
            onStop?()
            return
        }
        onTick?(now)
    }

    private func configurationChanged() {
        guard isPlaying else { return }
        let at = position
        play(from: at)
        if !isPlaying { parked = at; stopTicker(); onStop?() }
    }
}
