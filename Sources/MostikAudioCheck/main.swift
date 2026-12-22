import Foundation
import MostikCore
import MostikKit

// REC-8: сжатие дорожек встречи и чтение после него — на синтетике, без микрофона и разрешений.
// Запуск: scripts/swift.sh run MostikAudioCheck. Нужен системный /usr/bin/afconvert (есть в любой macOS).

nonisolated(unsafe) var passed = 0
nonisolated(unsafe) var failures = 0

func check(_ condition: Bool, _ message: String, line: Int = #line) {
    if condition { passed += 1 } else {
        failures += 1
        print("FAIL main.swift:\(line) — \(message)")
    }
}

/// Тон с шумом и паузой: похоже на речь по сжимаемости, детерминированно.
func pcm(seconds: Double, frequency: Double, seed: UInt64) -> Data {
    var state = seed
    let count = Int(seconds * 16_000)
    var samples = [Int16](repeating: 0, count: count)
    for i in 0..<count {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        let noise = Double(Int64(bitPattern: state >> 1) % 600)
        let t = Double(i) / 16_000
        let gate = (Int(t * 2) % 5 == 4) ? 0.0 : 1.0  // каждые 2,5 с полсекунды тишины
        samples[i] = Int16(clamping: Int(gate * (6000 * sin(2 * .pi * frequency * t) + noise)))
    }
    return samples.withUnsafeBufferPointer { Data(buffer: $0) }
}

func makeMeeting(_ root: URL, name: String) -> URL {
    let folder = root.appendingPathComponent(name)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let files: [(String, Data)] = [("mic.wav", pcm(seconds: 30, frequency: 220, seed: 1)),
                                   ("system.wav", pcm(seconds: 25, frequency: 330, seed: 2)),
                                   ("mic.2.wav", pcm(seconds: 5, frequency: 440, seed: 3))]
    for (name, data) in files { try? LivePCM.wav(data).write(to: folder.appendingPathComponent(name)) }
    let segments = [MeetingSegment(track: .mic, file: "mic.wav", offset: 0),
                    MeetingSegment(track: .system, file: "system.wav", offset: 0),
                    MeetingSegment(track: .mic, file: "mic.2.wav", offset: 40)]
    MeetingFolder.update(folder, ["transcript": ["status": "done"], "recording": ["segments": segments.map(\.manifestValue)]])
    return folder
}

func rms(_ data: Data) -> Double {
    data.withUnsafeBytes { raw -> Double in
        let v = raw.bindMemory(to: Int16.self)
        guard !v.isEmpty else { return 0 }
        return (v.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(v.count)).squareRoot()
    }
}

let root = FileManager.default.temporaryDirectory.appendingPathComponent("mostik-audio-check-\(UUID().uuidString)")
defer { try? FileManager.default.removeItem(at: root) }

let segments = [MeetingSegment(track: .mic, file: "mic.wav", offset: 0),
                MeetingSegment(track: .system, file: "system.wav", offset: 0),
                MeetingSegment(track: .mic, file: "mic.2.wav", offset: 40)]

// Эталон до сжатия: «Прослушать» на двух местах, длительности, отрывок через границу сегмента.
let lossless = makeMeeting(root, name: "2026-12-21-100000")
let before = MeetingAudioFiles.snippet(folder: lossless, segments: segments, tracks: [.mic, .system], start: 10, end: 12.5)
let beforeSecond = MeetingAudioFiles.snippet(folder: lossless, segments: segments, tracks: [.mic], start: 39, end: 43)
check(before.count == 80_000, "эталон: 2,5 с обеих дорожек")
check(rms(beforeSecond) > 100, "эталон: второй сегмент слышен")

// FLAC: файлы заменены, WAV нет, звук бит в бит.
do {
    var logged: [String] = []
    let result = MeetingAudioCodec.compress(folder: lossless, format: .flac) { logged.append($0) }
    check(result.failed.isEmpty, "FLAC без сбоев: \(result.failed) \(logged)")
    check(result.converted.sorted() == ["mic.2.wav", "mic.wav", "system.wav"], "сжаты все дорожки: \(result.converted)")
    check(MeetingFolder.audioFiles(lossless) == ["mic.2.flac", "mic.flac", "system.flac"],
          "на диске FLAC: \(MeetingFolder.audioFiles(lossless))")
    check(result.storedBytes < result.originalBytes, "FLAC меньше WAV: \(result.storedBytes) < \(result.originalBytes)")
    let hidden = (try? FileManager.default.contentsOfDirectory(atPath: lossless.path))?.filter { $0.contains("partial") } ?? []
    check(hidden.isEmpty, "недописанных не осталось: \(hidden)")
    let after = MeetingAudioFiles.snippet(folder: lossless, segments: segments, tracks: [.mic, .system], start: 10, end: 12.5)
    check(after == before, "«Прослушать» после FLAC — те же сэмплы")
    let afterSecond = MeetingAudioFiles.snippet(folder: lossless, segments: segments, tracks: [.mic], start: 39, end: 43)
    check(afterSecond == beforeSecond, "второй сегмент после FLAC — те же сэмплы")
    let mic = MeetingAudioName.resolve(lossless, "mic.wav")
    check(mic?.lastPathComponent == "mic.flac", "mic.wav находится как mic.flac")
    check(mic.flatMap(MeetingAudioReader.frames) == 480_000, "длина в кадрах та же")
    let seconds = MeetingAudioName.resolve(lossless, "mic.2.wav").flatMap(MeetingAudioReader.seconds) ?? 0
    check(abs(seconds - 5) < 0.001, "длительность сжатого сегмента для продолжения записи: \(seconds)")
    // Продолжение записи (W16) пишет новый WAV-сегмент со следующим номером, сжатые не трогает.
    let next = MeetingContinuation.nextSegments(after: segments, offset: 45)
    check(next.map(\.file) == ["mic.3.wav", "system.2.wav"], "продолжение — новые WAV: \(next.map(\.file))")
    let offset = MeetingContinuation.baseOffset(segments: segments, seconds: { file in
        MeetingAudioName.resolve(lossless, file).flatMap(MeetingAudioReader.seconds)
    }, manifestDuration: nil)
    check(abs(offset - 45) < 0.01, "смещение продолжения по сжатым файлам: \(offset)")
    // Повторный прогон ничего не делает.
    check(MeetingAudioCodec.compress(folder: lossless, format: .flac).converted.isEmpty, "сжатое не сжимается второй раз")
}

// Компактно (Opus в CAF): длительность в допуске, звук на месте.
do {
    let compact = makeMeeting(root, name: "2026-12-21-110000")
    let result = MeetingAudioCodec.compress(folder: compact, format: .compact)
    check(result.failed.isEmpty, "Opus без сбоев: \(result.failed)")
    check(MeetingFolder.audioFiles(compact) == ["mic.2.caf", "mic.caf", "system.caf"], "на диске CAF: \(MeetingFolder.audioFiles(compact))")
    let ratio = Double(result.storedBytes) / Double(max(1, result.originalBytes))
    check(ratio < 0.2, "компактно меньше WAV в 5+ раз: \(ratio)")
    for (name, frames) in [("mic.wav", Int64(480_000)), ("system.wav", 400_000), ("mic.2.wav", 80_000)] {
        let decoded = MeetingAudioName.resolve(compact, name).flatMap(MeetingAudioReader.frames) ?? -1
        check(MeetingAudioStorage.durationMatches(sourceFrames: frames, decodedFrames: decoded), "\(name): \(decoded) из \(frames)")
    }
    let after = MeetingAudioFiles.snippet(folder: compact, segments: segments, tracks: [.mic, .system], start: 10, end: 12.5)
    check(after.count == before.count, "«Прослушать» после Opus — та же длина")
    check(abs(rms(after) - rms(before)) / rms(before) < 0.25, "громкость после Opus близка: \(rms(after)) vs \(rms(before))")
}

// Сбой кодека: WAV остаётся, недописанного нет, причина в журнале.
do {
    let broken = root.appendingPathComponent("2026-12-21-120000")
    try? FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
    let junk = Data("RIFF-not-really-a-wave-file".utf8) + Data(count: 2000)
    try? junk.write(to: broken.appendingPathComponent("mic.wav"))
    var logged: [String] = []
    let result = MeetingAudioCodec.compress(folder: broken, format: .flac) { logged.append($0) }
    check(result.converted.isEmpty && result.failed["mic.wav"] != nil, "битый WAV не сжат: \(result.failed)")
    check(MeetingFolder.audioFiles(broken) == ["mic.wav"], "WAV на месте: \(MeetingFolder.audioFiles(broken))")
    check(logged.contains { $0.contains("WAV kept") }, "в журнале: \(logged)")
    check(!logged.contains { $0.contains(broken.path) || $0.contains(NSHomeDirectory()) }, "пути в журнале нет: \(logged)")
    let rest = (try? FileManager.default.contentsOfDirectory(atPath: broken.path)) ?? []
    check(!rest.contains { $0.contains("partial") }, "недописанное убрано: \(rest)")
}

// Сбой посреди замены прошлым запуском: оба файла на месте — читатели берут WAV, повтор доводит до конца.
do {
    let half = makeMeeting(root, name: "2026-12-21-130000")
    try? Data("stale".utf8).write(to: half.appendingPathComponent("mic.flac"))
    check(MeetingAudioName.resolve(half, "mic.wav")?.lastPathComponent == "mic.wav", "пока WAV есть — читается он")
    let result = MeetingAudioCodec.compress(folder: half, format: .flac)
    check(result.failed.isEmpty && MeetingFolder.audioFiles(half) == ["mic.2.flac", "mic.flac", "system.flac"],
          "недоделанное доделано: \(MeetingFolder.audioFiles(half))")
    check(MeetingAudioName.resolve(half, "mic.wav").flatMap(MeetingAudioReader.frames) == 480_000, "старый mic.flac заменён настоящим")
}

// Ревью: замену проверяют заново перед ней. Не дали — сжатое выброшено, WAV на месте, остальные дорожки не тронуты.
do {
    let held = makeMeeting(root, name: "2026-12-21-140000")
    var logged: [String] = []
    var asked = 0
    let result = MeetingAudioCodec.compress(folder: held, format: .flac, log: { logged.append($0) }) { _ in
        asked += 1
        return false
    }
    check(asked == 1, "после отказа остальные дорожки не кодируются: \(asked)")
    check(result.converted.isEmpty && result.failed.isEmpty && result.deferred == ["mic.2.wav"], "отложено без сбоя: \(result)")
    check(MeetingFolder.audioFiles(held) == ["mic.2.wav", "mic.wav", "system.wav"], "WAV на месте: \(MeetingFolder.audioFiles(held))")
    let rest = (try? FileManager.default.contentsOfDirectory(atPath: held.path)) ?? []
    check(!rest.contains { $0.contains("partial") }, "недописанное убрано: \(rest)")
    check(logged.contains { $0.contains("deferred") }, "в журнале: \(logged)")
}

// Причина сбоя в app.log — без stderr afconvert и описаний Cocoa: там пути с логином.
do {
    let path = "/Users/demo/Library/Application Support/Mostik/meetings/2026-12-21-120000/mic.wav"
    let encoder = MeetingAudioCodec.logReason(MeetingAudioCodec.Failure.encoder("afconvert exit 1: \(path): Error opening"))
    check(encoder.hasPrefix("encoder: afconvert exit 1 ") && !encoder.contains("/Users/demo"), "encoder: \(encoder)")
    let replace = MeetingAudioCodec.logReason(MeetingAudioCodec.Failure.replace("“mic.wav” couldn’t be removed from “2026-12-21-120000”. \(path)"))
    check(replace.hasPrefix("replace: ") && !replace.contains("/Users/demo") && !replace.contains("mic.wav"), "replace: \(replace)")
    let other = MeetingAudioCodec.logReason(CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: path]))
    check(!other.contains("/Users/demo"), "Cocoa: \(other)")
}
// Отложенный manifest_patch (ARCH-2, тот же app.log): код ошибки движка, без сырого сообщения.
do {
    let reason = EngineClient.manifestPatchLogReason(
        EngineError.engine(code: "internal", message: "Встреча Альфа: /Users/demo/meetings/2026-12-21-120000"))
    check(reason.hasPrefix("internal: ") && !reason.contains("/Users/demo") && !reason.contains("Альфа"), "manifest_patch: \(reason)")
    check(EngineClient.manifestPatchLogReason(EngineError.timeout("manifest_patch")) == "timeout", "timeout")
}
// Ревью: WAV ушёл в Корзину между проверкой и заменой — сжатая копия не остаётся.
do {
    let trashed = makeMeeting(root, name: "2026-12-21-150000")
    let result = MeetingAudioCodec.compress(folder: trashed, format: .flac) { replace in
        try? FileManager.default.removeItem(at: trashed.appendingPathComponent("mic.2.wav"))
        try replace()
        return true
    }
    check(result.failed["mic.2.wav"] != nil, "без исходника замены нет: \(result.failed)")
    let rest = (try? FileManager.default.contentsOfDirectory(atPath: trashed.path)) ?? []
    check(!rest.contains("mic.2.flac") && !rest.contains { $0.contains("partial") }, "сжатой копии нет: \(rest)")
}

// Ревью: брошенные недописанные копии убираются, дорожки — нет.
do {
    let abandoned = makeMeeting(root, name: "2026-12-21-160000")
    for name in [".mic.partial.flac", ".system.2.partial.caf"] {
        try? Data("half".utf8).write(to: abandoned.appendingPathComponent(name))
    }
    let removed = MeetingAudioCodec.removeAbandonedPartials(folder: abandoned).sorted()
    check(removed == [".mic.partial.flac", ".system.2.partial.caf"], "убраны недописанные: \(removed)")
    check(MeetingFolder.audioFiles(abandoned) == ["mic.2.wav", "mic.wav", "system.wav"], "дорожки на месте")
}

// Ревью: пауза живой расшифровки, смена сегмента на паузе, снятие паузы — новый сегмент читается.
do {
    let tailFolder = root.appendingPathComponent("tail")
    try? FileManager.default.createDirectory(at: tailFolder, withIntermediateDirectories: true)
    try? LivePCM.wav(pcm(seconds: 10, frequency: 220, seed: 4)).write(to: tailFolder.appendingPathComponent("mic.wav"))
    let tail = LiveTrackTail(track: .mic)
    var tracks = [MeetingSegment(track: .mic, file: "mic.wav", offset: 0)]
    tail.skip(folder: tailFolder, segments: tracks)  // пауза: 10 с первого сегмента пропущены
    try? LivePCM.wav(pcm(seconds: 3, frequency: 330, seed: 5)).write(to: tailFolder.appendingPathComponent("mic.2.wav"))
    tracks.append(MeetingSegment(track: .mic, file: "mic.2.wav", offset: 12))
    tail.skip(folder: tailFolder, segments: tracks)  // сторож перезапустил дорожку, пауза ещё идёт
    try? LivePCM.wav(pcm(seconds: 6, frequency: 330, seed: 5)).write(to: tailFolder.appendingPathComponent("mic.2.wav"))
    tail.poll(folder: tailFolder, segments: tracks)  // пауза снята
    let piece = tail.take(final: true)
    check(piece != nil, "после паузы новый сегмент читается")
    if let piece {
        check(abs(piece.start - 15) < 0.01, "с места снятия паузы: \(piece.start)")
        check(piece.pcm.count <= 3 * 32_000, "только новое: \(piece.pcm.count) байт")
    }
}

print("MostikAudioCheck: \(passed) passed, \(failures) failed")
exit(failures == 0 ? 0 : 1)
