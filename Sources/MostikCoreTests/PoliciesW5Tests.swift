import Foundation
import MostikCore

/// Волна 5, политики: пауза живой расшифровки и черновик (GAP-5), хранение звука встреч (REC-8).
func runLiveTranscriptPolicyTests() {
    // Пауза: нагрев serious/critical, энергосбережение, батарея ниже 20 %.
    do {
        equal(LivePause.reason(thermal: "nominal", lowPower: false, onBattery: false, batteryPercent: 5), nil, "на сети заряд не важен")
        equal(LivePause.reason(thermal: "fair", lowPower: false, onBattery: true, batteryPercent: 20), nil, "20 % — ещё не мало")
        equal(LivePause.reason(thermal: "serious", lowPower: false, onBattery: false, batteryPercent: nil), .thermal)
        equal(LivePause.reason(thermal: "critical", lowPower: true, onBattery: true, batteryPercent: 3), .thermal, "нагрев важнее")
        equal(LivePause.reason(thermal: "nominal", lowPower: true, onBattery: false, batteryPercent: nil), .lowPower)
        equal(LivePause.reason(thermal: "nominal", lowPower: false, onBattery: true, batteryPercent: 19), .lowBattery)
        equal(LivePause.reason(thermal: "nominal", lowPower: false, onBattery: true, batteryPercent: nil), nil, "нет батареи — нет паузы")
        for pause in [LivePause.thermal, .lowPower, .lowBattery] {
            UIText.isRussian = true
            let ru = pause.text
            UIText.isRussian = false
            let en = pause.text
            check(ru != en && !ru.isEmpty && !en.isEmpty && !pause.short.isEmpty, "у паузы \(pause) есть строки ru и en")
        }
        UIText.isRussian = true
    }

    // Умолчание: на 8 ГБ и меньше выключена, на 16 ГБ — включена.
    do {
        check(!LiveTranscriptDefault.isOn(memoryBytes: 8 << 30), "8 ГБ — по умолчанию выключена")
        check(LiveTranscriptDefault.isOn(memoryBytes: 16 << 30), "16 ГБ — включена")
        var s = MeetingLiveSettings()
        equal(s.liveTranscript, LiveTranscriptDefault.isOn(), "без выбора — по памяти")
        s.liveTranscript = true
        equal(s.liveTranscriptChoice, true, "переключатель — это выбор")
    }

    // Миграция: прежний `liveTranscript: true` — умолчание без контрола, не выбор; `false` — выбор.
    do {
        func decode(_ json: String) -> MostikSettings? { try? JSONDecoder().decode(MostikSettings.self, from: Data(json.utf8)) }
        let legacyTrue = decode(#"{"meetingLive":{"liveTranscript":true}}"#)
        equal(legacyTrue?.meetingLive.liveTranscriptChoice, Optional<Bool>.none, "сохранённое true не держит 8 ГБ включённой")
        equal(decode(#"{"meetingLive":{"liveTranscript":false}}"#)?.meetingLive.liveTranscriptChoice, false, "false читается")
        equal(decode(#"{"meetingLive":{"liveTranscriptChoice":true}}"#)?.meetingLive.liveTranscript, true, "новый ключ")
        var chosen = MostikSettings()
        chosen.meetingLive.liveTranscript = true
        let back = (try? JSONEncoder().encode(chosen)).flatMap { try? JSONDecoder().decode(MostikSettings.self, from: $0) }
        equal(back?.meetingLive.liveTranscriptChoice, true, "выбор переживает сохранение")
        let plain = (try? JSONEncoder().encode(MostikSettings())).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        check(!plain.contains("liveTranscriptChoice"), "без выбора ключ не пишется — умолчание остаётся по железу")
    }

    // Черновик по ходу встречи: заголовок-предупреждение, строки, продолжение.
    do {
        var transcript = LiveTranscript(session: UUID())
        transcript.add(track: "mic", start: 3, text: "Начнём с бюджета")
        transcript.add(track: "system", start: 15, text: "Да, давайте")
        let first = LiveDraft.markdown(transcript, previous: nil, russian: true)
        check(first.hasPrefix("# Черновик по ходу встречи"), "заголовок черновика")
        check(first.contains("Предварительный текст, не расшифровка"), "черновик помечен как предварительный")
        check(first.contains("[00:03] Я: Начнём с бюджета") && first.contains("[00:15] Собеседники: Да, давайте"), "строки")
        var next = LiveTranscript(session: UUID())
        next.add(track: "mic", start: 70, text: "Продолжаем")
        let second = LiveDraft.markdown(next, previous: first, russian: true)
        check(second.contains("Начнём с бюджета") && second.contains("— продолжение записи —") && second.contains("Продолжаем"),
              "продолжение дописывает, а не затирает")
        equal(second.components(separatedBy: "# Черновик").count, 2, "заголовок один")
        check(LiveDraft.markdown(transcript, previous: nil, russian: false).hasPrefix("# Live draft"), "английский заголовок")
        let value = LiveDraft.manifestValue(lines: 2, date: Date(timeIntervalSince1970: 0))
        equal(value["provisional"] as? Bool, true, "манифест: provisional")
        equal(value["file"] as? String, "live-draft.md")
    }

    // Когда показывать черновик вместо расшифровки.
    do {
        func manifest(_ status: String) -> [String: Any] { ["transcript": ["status": status]] }
        check(LiveDraft.isFallback(manifest: manifest("failed"), draftExists: true), "не удалась — черновик")
        check(!LiveDraft.isFallback(manifest: manifest("failed"), draftExists: false), "черновика нет")
        check(!LiveDraft.isFallback(manifest: manifest("done"), draftExists: true), "полная готова")
        check(!LiveDraft.isFallback(manifest: manifest("processing"), draftExists: true), "полная идёт")
        check(LiveDraft.isFallback(manifest: manifest("missing"), draftExists: true), "полной нет")
        // w5-data: отмена расшифровки — свой статус cancelled, черновик по ходу встречи остаётся доступен.
        check(LiveDraft.isFallback(manifest: manifest("cancelled"), draftExists: true), "отменена — черновик")
    }
}

func runAudioStoragePolicyTests() {
    // Формат: умолчание FLAC, неизвестное значение — умолчание, расширения.
    do {
        equal(MeetingAudioFormat.default, .flac)
        equal(MeetingAudioFormat.setting("opus-9000"), .flac, "неизвестное — умолчание")
        equal(MeetingAudioFormat.setting("compact"), .compact)
        equal(MeetingAudioFormat.of(fileName: "mic.2.flac"), .flac)
        equal(MeetingAudioFormat.of(fileName: "system.caf"), .compact)
        equal(MeetingAudioFormat.of(fileName: "notes.md"), nil)
        check(MeetingAudioFormat.compact.sizeRatio < 0.12, "компактно — около 10× меньше")
        let s = try? JSONDecoder().decode(MostikSettings.self, from: Data(#"{"meetingAudioStorage":"zip"}"#.utf8))
        equal(s?.meetingAudioStorage, "flac", "битое значение в настройках — FLAC")
    }

    // Имена: дорожки во всех форматах, скрытые недописанные — не дорожки.
    do {
        equal(MeetingAudioName.partial("system.2.caf"), ".system.2.partial.caf")
        check(MeetingAudioName.isPartial(MeetingAudioName.partial("mic.flac")), "недописанная копия узнаётся для уборки")
        for name in ["mic.flac", ".mic.flac", ".notes.partial.flac", "mic.partial.flac"] {
            check(!MeetingAudioName.isPartial(name), "\(name) — не недописанная копия")
        }
        for name in ["mic.wav", "system.wav", "mic.2.wav", "mic.flac", "system.3.flac", "mic.caf"] {
            check(MeetingAudioName.isAudio(name), "\(name) — дорожка")
            check(MeetingFolder.isAudioName(name), "\(name) — в audio.files")
        }
        for name in [".mic.partial.flac", "mic.m4a", "clip.flac", "mic.wav.bak"] {
            check(!MeetingAudioName.isAudio(name), "\(name) — не дорожка")
        }
        equal(MeetingAudioName.name("mic.2.wav", as: .flac), "mic.2.flac")
        equal(MeetingAudioName.partial("mic.2.flac"), ".mic.2.partial.flac")
        let folder = URL(fileURLWithPath: "/m")
        equal(MeetingAudioName.resolve(folder, "mic.wav", exists: { $0 == "/m/mic.flac" })?.lastPathComponent, "mic.flac")
        equal(MeetingAudioName.resolve(folder, "mic.wav", exists: { $0 == "/m/mic.wav" || $0 == "/m/mic.flac" })?.lastPathComponent,
              "mic.wav", "оба на месте (сбой посреди замены) — WAV, он исходник")
        equal(MeetingAudioName.resolve(folder, "mic.2.wav", exists: { $0 == "/m/mic.2.caf" })?.lastPathComponent, "mic.2.caf")
        equal(MeetingAudioName.resolve(folder, "mic.wav", exists: { _ in false }), nil)
        equal(MeetingAudioStorage.wavFiles(["system.flac", "mic.wav", "mic.2.wav", "notes.md"]), ["mic.2.wav", "mic.wav"])
    }

    // Когда сжимать: только после удачной расшифровки, не во время записи, после затирания «только текст».
    do {
        let done: [String: Any] = ["transcript": ["status": "done"]]
        let wav = ["mic.wav"]
        equal(MeetingAudioStorage.block(manifest: done, wavFiles: wav, format: .flac, recording: false), nil)
        equal(MeetingAudioStorage.block(manifest: done, wavFiles: wav, format: .wav, recording: false), .formatIsWAV)
        equal(MeetingAudioStorage.block(manifest: done, wavFiles: wav, format: .flac, recording: true), .recording)
        for status in ["pending", "processing", "failed", "missing"] {
            equal(MeetingAudioStorage.block(manifest: ["transcript": ["status": status]], wavFiles: wav, format: .compact,
                                            recording: false), .transcriptNotDone, "расшифровка \(status) — не сжимаем")
        }
        equal(MeetingAudioStorage.block(manifest: nil, wavFiles: wav, format: .flac, recording: false), .transcriptNotDone)
        var trashed = done
        trashed["audio"] = ["kept": false]
        equal(MeetingAudioStorage.block(manifest: trashed, wavFiles: wav, format: .flac, recording: false), .audioRemoved)
        var textOnly = done
        textOnly["text_only"] = ["whole": false, "spans": [[1.0, 5.0]]]
        equal(MeetingAudioStorage.block(manifest: textOnly, wavFiles: wav, format: .flac, recording: false),
              .textOnlyNotSilenced, "нули ещё не записаны — WAV не трогаем")
        textOnly["text_only"] = ["whole": false, "spans": [[1.0, 5.0]], "silenced_at": "2026-12-21T10:00:00+03:00"]
        equal(MeetingAudioStorage.block(manifest: textOnly, wavFiles: wav, format: .flac, recording: false), nil)
        equal(MeetingAudioStorage.block(manifest: done, wavFiles: [], format: .flac, recording: false), .nothingToCompress)
    }

    // Проверка длительности и оценка места.
    do {
        check(MeetingAudioStorage.durationMatches(sourceFrames: 480_000, decodedFrames: 480_000))
        check(MeetingAudioStorage.durationMatches(sourceFrames: 480_000, decodedFrames: 480_000 - 320), "20 мс — в допуске")
        check(!MeetingAudioStorage.durationMatches(sourceFrames: 480_000, decodedFrames: 470_000), "0,6 с — нет")
        equal(MeetingAudioStorage.estimate(wavBytes: 1_000_000, format: .flac), 550_000)
        equal(MeetingAudioStorage.estimate(wavBytes: 1_000_000, format: .wav), 1_000_000)
        UIText.isRussian = true
        let text = MeetingAudioStorage.estimateText(meetings: 12, wavBytes: 8_000_000_000, format: .flac)
        check(text.hasPrefix("12 встреч, ") && text.contains("→ около"), "оценка: \(text)")
        let patch = MeetingAudioStorage.manifestPatch(format: .compact, originalBytes: 10, storedBytes: 1,
                                                      date: Date(timeIntervalSince1970: 0))
        equal((patch["audio"] as? [String: Any])?["storage"] as? String, "compact")
    }

    // audio.files манифеста видит сжатые дорожки, скрытые недописанные — нет.
    do {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mostik-rec8-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["mic.flac", "system.caf", "mic.2.wav", ".mic.partial.flac"] {
            FileManager.default.createFile(atPath: folder.appendingPathComponent(name).path, contents: Data([0]))
        }
        equal(MeetingFolder.audioFiles(folder), ["mic.2.wav", "mic.flac", "system.caf"])
        // После слияния с w5-data `audio.files` считает движок, единственный писатель манифеста
        // (engine/tests/test_manifest_outbox.py::test_audio_storage_patch_through_outbox_lists_compressed_tracks);
        // приложение кладёт патч в журнал, и чтение сразу видит его поверх файла.
        let manifest = MeetingFolder.update(folder, MeetingAudioStorage.manifestPatch(format: .flac, originalBytes: 4, storedBytes: 2, date: Date()))
        equal((manifest["audio"] as? [String: Any])?["storage"] as? String, "flac")
        check(!FileManager.default.fileExists(atPath: MeetingFolder.manifestURL(folder).path), "сжатие само manifest.json не пишет")
        check(ManifestOutbox.entries(folder).count == 1, "патч сжатия лежит в журнале папки")
    }
}
