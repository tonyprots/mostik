import Foundation
import MostikCore

// Трек «надёжность записи» после ревью 2026-12-21: GAP-4 (граница записи, место, очередь),
// VKS-7 (автостоп с выдержкой), REC-6 («Продолжить запись?» после падения), REC-9 (приглушение),
// REC-2 (метки синхронизации), остатки волны 2: REC-3 (качество продолженной встречи, тревоги в
// манифест сразу), два звонка сразу, VKS-2 (событие календаря после старта).

func runRecordingRemindersTests() {
    // Два часа записи — одно напоминание, следующее через два часа; тишина 15 минут — одно, пока не прервётся.
    do {
        var r = RecordingReminders()
        equal(r.update(elapsed: 7199, quietFor: 0), [], "до двух часов молчим")
        equal(r.update(elapsed: 7200, quietFor: 0), [.longRecording(hours: 2)], "два часа")
        equal(r.update(elapsed: 7201, quietFor: 0), [], "одно напоминание, не каждую секунду")
        equal(r.update(elapsed: 4 * 3600 - 1, quietFor: 0), [])
        equal(r.update(elapsed: 4 * 3600, quietFor: 0), [.longRecording(hours: 4)], "повтор через два часа")
        // Тик пропустил несколько границ (сон): одно напоминание, а не пачка.
        equal(r.update(elapsed: 9 * 3600, quietFor: 0), [.longRecording(hours: 9)])
        equal(r.update(elapsed: 9 * 3600 + 10, quietFor: 0), [], "граница ушла дальше 9 ч")
    }
    do {
        var r = RecordingReminders()
        equal(r.update(elapsed: 100, quietFor: 899), [])
        equal(r.update(elapsed: 101, quietFor: 900), [.longSilence(minutes: 15)], "15 минут тишины")
        equal(r.update(elapsed: 200, quietFor: 1000), [], "одно напоминание на одну тишину")
        equal(r.update(elapsed: 201, quietFor: 0), [], "звук вернулся")
        equal(r.update(elapsed: 1200, quietFor: 900), [.longSilence(minutes: 15)], "новая тишина — новое напоминание")
    }
    // Тишина считается по обеим дорожкам: одна звучит — тишины нет.
    do {
        var watch = MeetingLevelWatch(tracks: [.mic, .system])
        let loud = TrackLevelStats.measure(Array(repeating: Float(0.1), count: 16_000))
        let quiet = TrackLevelStats.measure(Array(repeating: Float(0.0001), count: 16_000))
        for _ in 0..<30 { _ = watch.feed([.mic: quiet, .system: loud], seconds: 1, callActive: true) }
        equal(watch.allQuietFor, 0, "собеседников слышно — общей тишины нет")
        equal(watch.quietFor(.mic), 30)
        for _ in 0..<5 { _ = watch.feed([.mic: quiet, .system: quiet], seconds: 1, callActive: true) }
        equal(watch.allQuietFor, 5, "молчат обе — с момента, как замолчала вторая")
        let room = MeetingLevelWatch(tracks: [.mic])
        equal(room.allQuietFor, 0, "пустой счётчик")
    }
    // Тексты — парой, с числом.
    do {
        check(RecordingLimitText.title(.longRecording(hours: 2)).contains("2"), "часы в заголовке")
        check(RecordingLimitText.title(.longSilence(minutes: 15)).contains("15"), "минуты в заголовке")
        check(RecordingLimitText.diskLowDetail(minutesLeft: 42).contains("42"))
    }
}

func runDiskSpacePolicyTests() {
    let mb: Int64 = 1_000_000
    // Байты в минуту и пороги: 1,92 МБ/мин на дорожку.
    do {
        equal(DiskSpacePolicy.bytesPerSecond(tracks: 1) * 60, 1_920_000)
        equal(DiskSpacePolicy.bytesPerSecond(tracks: 2) * 60, 3_840_000)
        equal(DiskSpacePolicy.warnBelow(tracks: 2), 2_000_000_000, "две дорожки — 2 ГБ: час звука меньше")
        equal(DiskSpacePolicy.minutesLeft(free: 500 * mb + 3_840_000 * 30, tracks: 2), 30, "минуты до остановки")
        equal(DiskSpacePolicy.minutesLeft(free: 100 * mb, tracks: 2), 0, "ниже пола — ноль, не минус")
    }
    do {
        var p = DiskSpacePolicy()
        equal(p.check(free: nil, tracks: 2), .none, "не узнали — ничего")
        equal(p.check(free: 50_000 * mb, tracks: 2), .none)
        equal(p.check(free: 1_500 * mb, tracks: 2), .warn(minutesLeft: 260), "меньше 2 ГБ — предупреждение с минутами")
        equal(p.check(free: 1_400 * mb, tracks: 2), .none, "одно предупреждение")
        equal(p.check(free: 2_200 * mb, tracks: 2), .none, "место чуть вернулось — без нового счёта")
        equal(p.check(free: 1_900 * mb, tracks: 2), .none, "и снова ниже — без повтора: запаса не было")
        equal(p.check(free: 2_600 * mb, tracks: 2), .none, "вернулось с запасом")
        equal(p.check(free: 1_900 * mb, tracks: 2), .warn(minutesLeft: 364), "после запаса — снова предупреждает")
        equal(p.check(free: 499 * mb, tracks: 2), .stop, "ниже 500 МБ — остановка")
        equal(p.check(free: 10 * mb, tracks: 1), .stop)
    }
}

func runFreeSpaceReadTests() {
    // Свободное место читается по пути, каждый раз заново; несуществующий путь — nil, а не 0
    // (0 остановил бы запись как «диск полон»).
    equal(DiskSpacePolicy.freeSpace(important: 0, plain: 90_000), 90_000, "ноль от macOS при свободном диске — не «диск полон»")
    equal(DiskSpacePolicy.freeSpace(important: nil, plain: 90_000), 90_000)
    equal(DiskSpacePolicy.freeSpace(important: 95_000, plain: 90_000), 95_000, "обычно — место с тем, что macOS освободит")
    equal(DiskSpacePolicy.freeSpace(important: 0, plain: 0), 0, "диск и правда полон")
    equal(DiskSpacePolicy.freeSpace(important: nil, plain: nil), nil)
    let tmp = FileManager.default.temporaryDirectory.path
    check((DiskSpacePolicy.freeSpace(atPath: tmp) ?? 0) > 0, "временная папка — место известно")
    check((DiskSpacePolicy.freeSpace(atPath: tmp) ?? 0) > 0, "повторное чтение тоже")
    equal(DiskSpacePolicy.freeSpace(atPath: tmp + "/mostik-no-such-dir-\(UUID().uuidString)"), nil)
}

func runWriteQueueBudgetTests() {
    let rate = 16_000
    do {
        var b = WriteQueueBudget.forTrack(sampleRate: rate)
        equal(b.limit, 1_920_000, "60 с звука дорожки")
        check(b.admit(1_000_000))
        check(b.admit(900_000))
        check(!b.admit(100_000), "больше предела — отброшено")
        check(!b.admit(64_000))
        equal(b.droppedChunks, 2); equal(b.droppedBytes, 164_000); equal(b.dropRun, 2)
        b.finished(1_000_000)
        check(b.admit(100_000), "очередь разгрузилась — снова принимает")
        equal(b.dropRun, 0, "серия отбросов кончилась")
        equal(b.pending, 1_164_000, "в очереди и 164 000 байт тишины вместо отброшенного")
        check(abs(b.droppedSeconds(sampleRate: rate) - 5.125) < 1e-9)
        equal(b.manifestValue(sampleRate: rate)?["chunks"] as? Int, 2)
        equal(b.manifestValue(sampleRate: rate)?["seconds"] as? Double, 5.13)
    }
    do {
        var b = WriteQueueBudget(limit: 1000)
        check(b.admit(5000), "пустая очередь берёт и большой буфер (заливка разрыва тишиной)")
        check(!b.admit(1), "но дальше — предел")
        b.finished(5000)
        b.finished(5000)
        equal(b.pending, 0, "не уходит в минус")
        check(WriteQueueBudget(limit: 10).manifestValue(sampleRate: rate) == nil, "без отбросов — ничего в манифест")
        var empty = WriteQueueBudget(limit: 10)
        check(empty.admit(0), "пустой буфер не считается")
        equal(empty.pending, 0)
    }
    // Отброшенное становится тишиной: следующий принятый буфер идёт после нулей той же длины,
    // шкала дорожки (и метки sync.jsonl) не съезжает.
    do {
        var b = WriteQueueBudget(limit: 1000)
        equal(b.admitPadded(800), 0, "долга нет — без нулей")
        equal(b.admitPadded(300), nil, "не влезло — отброшено")
        equal(b.admitPadded(100), nil, "сам бы влез, но с долгом нет: без нулей лёг бы раньше своего места")
        equal(b.owedBytes, 400, "оба отброшенных — в долг")
        equal(b.timelineBytes, 1200, "шкала считает и отброшенное")
        b.finished(800)
        equal(b.admitPadded(200), 400, "принят — перед ним 400 байт тишины")
        equal(b.owedBytes, 0)
        equal(b.pending, 600, "в очереди и нули, и звук")
        equal(b.timelineBytes, 1400)
        equal(b.droppedBytes, 400, "статистика отбросов не меняется")
        equal(b.admitPadded(500), nil)
        equal(b.settleOwed(), 500, "при закрытии остаток долга — дописать нулями")
        equal(b.owedBytes, 0)
        equal(b.settleOwed(), 0)
    }
}

func runAutoStopReleaseTests() {
    // VKS-7: веб-клиент отпустил микрофон на секунду — запись идёт; закрыл звонок — стоп через 10 с.
    do {
        var a = MeetingAutoStop()
        _ = a.update(now: 0, eventEnd: nil, callActive: true)
        equal(a.update(now: 100, eventEnd: nil, callActive: false), .none, "первый опрос без микрофона")
        equal(a.update(now: 102, eventEnd: nil, callActive: false), .none)
        equal(a.update(now: 104, eventEnd: nil, callActive: true), .none, "микрофон вернулся — счёт сброшен")
        equal(a.releasedAt, nil)
        equal(a.update(now: 106, eventEnd: nil, callActive: false), .none)
        equal(a.update(now: 115, eventEnd: nil, callActive: false), .none, "9 с — ещё ждём")
        equal(a.update(now: 116, eventEnd: nil, callActive: false), .stop, "10 с подряд — стоп")
    }
    do {
        // Отсчёт по календарю уже идёт, звонок закрылся — стоп по выдержке, не ждём конца минуты.
        var a = MeetingAutoStop()
        _ = a.update(now: 0, eventEnd: 100, callActive: true)
        equal(a.update(now: 100, eventEnd: 100, callActive: true), .started(deadline: 160))
        equal(a.update(now: 110, eventEnd: 100, callActive: false), .none)
        equal(a.update(now: 120, eventEnd: 100, callActive: false), .stop)
    }
    do {
        // «Не останавливать» действует и на закрытый звонок.
        var a = MeetingAutoStop()
        _ = a.update(now: 0, eventEnd: 10, callActive: true)
        _ = a.update(now: 10, eventEnd: 10, callActive: true)
        a.cancel()
        _ = a.update(now: 20, eventEnd: 10, callActive: false)
        equal(a.update(now: 60, eventEnd: 10, callActive: false), .none)
    }
    do {
        // Звонка не было вовсе — отпускать нечего.
        var a = MeetingAutoStop()
        equal(a.update(now: 0, eventEnd: nil, callActive: false), .none)
        equal(a.update(now: 100, eventEnd: nil, callActive: false), .none)
        equal(a.releasedAt, nil)
    }
}

func runMeetingResumeTests() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func c(_ id: String, crashed: Bool = true, ago: Double = 60, audio: Bool = true, kept: Bool = true, room: Bool = false)
        -> MeetingResume.Candidate {
        .init(id: id, crashed: crashed, hasAudio: audio, audioKept: kept, inRoom: room, lastWrite: now.addingTimeInterval(-ago))
    }
    equal(MeetingResume.pick([c("a")], callActive: true, recordingNow: false, now: now), "a", "упала минуту назад, звонок идёт")
    equal(MeetingResume.pick([c("a")], callActive: false, recordingNow: false, now: now), nil, "звонка нет — как раньше")
    equal(MeetingResume.pick([c("a")], callActive: true, recordingNow: true, now: now), nil, "уже пишем")
    equal(MeetingResume.pick([c("a", ago: 15 * 60)], callActive: true, recordingNow: false, now: now), nil, "давно — другой разговор")
    equal(MeetingResume.pick([c("a", ago: -5)], callActive: true, recordingNow: false, now: now), nil, "время из будущего — не верим")
    equal(MeetingResume.pick([c("a", audio: false)], callActive: true, recordingNow: false, now: now), nil, "без звука нечего продолжать")
    equal(MeetingResume.pick([c("a", kept: false)], callActive: true, recordingNow: false, now: now), nil, "звук в Корзине")
    equal(MeetingResume.pick([c("a", room: true)], callActive: true, recordingNow: false, now: now), nil, "встреча в комнате")
    equal(MeetingResume.pick([c("a", ago: 120), c("b", crashed: false, ago: 30)], callActive: true, recordingNow: false, now: now),
          nil, "после упавшей записали другую — упавшая уже прошлое")
    equal(MeetingResume.pick([c("a", ago: 30), c("b", crashed: false, ago: 300)], callActive: true, recordingNow: false, now: now),
          "a", "самая свежая упала")
    equal(MeetingResume.pick([], callActive: true, recordingNow: false, now: now), nil)
    // Продолженная после падения — «incomplete»: «recovered» значит «дорожку перезапустили», здесь это неправда.
    equal(MeetingResume.stoppedStatus(watchdog: "complete", recording: ["resumed_after_crash": true]), "incomplete")
    equal(MeetingResume.stoppedStatus(watchdog: "recovered", recording: ["resumed_after_crash": true]), "incomplete")
    equal(MeetingResume.stoppedStatus(watchdog: "complete", recording: ["status": "recording"]), "complete")
    equal(MeetingResume.stoppedStatus(watchdog: "recovered", recording: nil), "recovered")
    equal(MeetingResume.stoppedStatus(watchdog: nil, recording: nil), "complete")
}

func runDictationDuckingTests() {
    check(DictationDucking.shouldMute(setting: true, meetingRecording: false), "обычная диктовка приглушает")
    check(!DictationDucking.shouldMute(setting: true, meetingRecording: true), "REC-9: посреди встречи — нет")
    check(!DictationDucking.shouldMute(setting: false, meetingRecording: false), "настройка выключена")
}

func runTrackSyncMapTests() {
    func near(_ a: Double, _ b: Double, _ message: String) { check(abs(a - b) < 0.002, "\(message): \(a) ≠ \(b)") }
    // Не выравнивали — карты нет, время как есть.
    check(TrackSyncMap(transcript: [:]) == nil)
    check(TrackSyncMap(transcript: ["track_sync": ["applied": false, "reason": "negligible"]]) == nil)
    // Старый формат: одна прямая. Реплика «Я» в 3600,76 по системной шкале — это 3600 в mic.wav.
    let one = TrackSyncMap(transcript: ["track_sync": ["applied": true, "drift_ppm": 100.0, "offset_seconds": 0.4]])
    near(one?.micTime(0.4 + 3600 * 1.0001) ?? -1, 3600, "уход 100 ppm и сдвиг 0,4 с")
    near(one?.micTime(0.1) ?? -1, 0, "до начала — не в минус")
    // Две записи (продолжение сбросило отношение), у второй своя прямая; третья без пар — без сдвига.
    let root: [String: Any] = ["track_sync": ["applied": true, "drift_ppm": 100.0, "offset_seconds": 0.0, "sessions": [
        ["mic_from": 0.0, "drift_ppm": 100.0, "offset_seconds": 0.0, "pairs": 300],
        ["mic_from": 3601.0, "drift_ppm": 100.0, "offset_seconds": -0.3601, "pairs": 300],
        ["mic_from": 7300.0, "applied": false],
    ]]]
    let map = TrackSyncMap(transcript: root)
    equal(map?.pieces.count, 3)
    near(map?.micTime(3590 * 1.0001) ?? -1, 3590, "конец первой записи")
    near(map?.micTime(3602) ?? -1, 3602, "сразу после продолжения сдвига нет")
    near(map?.micTime(3601 + 3589 * 1.0001) ?? -1, 7190, "конец второй записи")
    near(map?.micTime(7400) ?? -1, 7400, "запись без прямой — как есть")
    // Из файла папки встречи.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mostik-sync-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    check(TrackSyncMap.load(folder: folder) == nil, "расшифровки нет")
    if let data = try? JSONSerialization.data(withJSONObject: root) {
        try? data.write(to: folder.appendingPathComponent("transcript.json"))
    }
    equal(TrackSyncMap.load(folder: folder), map)
    try? FileManager.default.removeItem(at: folder)
}

func runTrackSyncLogTests() {
    var log = TrackSyncLog(session: "s1")
    check(log.due(.mic, hostTime: 100), "первый буфер — сразу")
    check(!log.due(.mic, hostTime: 105), "раньше 10 с — нет")
    check(log.due(.system, hostTime: 105), "у дорожки свой счёт")
    check(log.due(.mic, hostTime: 110), "10 с — да")
    check(!log.due(.mic, hostTime: 0), "нет метки времени — нет строки")
    check(log.due(.mic, hostTime: 50), "часы пошли назад (перезагрузка, новая запись) — пишем")
    log.reset(.system)
    check(log.due(.system, hostTime: 106), "новый сегмент — первая метка сразу")
    equal(TrackSyncLog.sample(segmentOffset: 12.5, samplesInSegment: 1000, rate: 16_000), 201_000)
    let line = log.line(track: .system, sample: 201_000, hostTime: 123.4567891, rate: 16_000, file: "system.2.wav")
    check(line.hasSuffix("\n"), "строка JSONL")
    let parsed = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
    equal(parsed?["track"] as? String, "system")
    equal((parsed?["sample"] as? NSNumber)?.int64Value, 201_000)
    equal(parsed?["host_time"] as? Double, 123.456789)
    equal(parsed?["session"] as? String, "s1")
    equal(parsed?["file"] as? String, "system.2.wav")
    equal((parsed?["rate"] as? NSNumber)?.intValue, 16_000)
}

func runQualityHistoryTests() {
    // Две части одной встречи: секунды складываются, доли — по секундам, RMS — энергией, тревоги — объединением.
    let first: [String: Any] = [
        "mic": ["seconds": 600.0, "zero_fraction": 0.1, "clip_fraction": 0.0, "rms_dbfs": -30.0,
                "longest_zero_seconds": 25.0, "longest_quiet_seconds": 40.0, "alerts": ["digital_zeros"],
                "rms_dbfs_windows": ["min": -60.0, "median": -32.0, "max": -20.0, "count": 60]] as [String: Any],
    ]
    let second: [String: Any] = [
        "mic": ["seconds": 1800.0, "zero_fraction": 0.0, "clip_fraction": 0.004, "rms_dbfs": -30.0,
                "longest_zero_seconds": 2.0, "longest_quiet_seconds": 90.0, "alerts": [String](),
                "rms_dbfs_windows": ["min": -55.0, "median": -28.0, "max": -10.0, "count": 180]] as [String: Any],
        "system": ["seconds": 1800.0, "zero_fraction": 0.0, "clip_fraction": 0.0, "rms_dbfs": -40.0,
                   "longest_zero_seconds": 0.0, "longest_quiet_seconds": 200.0, "alerts": ["call_audio_lost"]] as [String: Any],
    ]
    let once = MeetingQualityHistory.combine(previous: nil, current: first)
    equal(once["sessions"] as? Int, 1, "первая часть")
    let both = MeetingQualityHistory.combine(previous: once, current: second)
    let mic = both["mic"] as? [String: Any] ?? [:]
    equal(both["sessions"] as? Int, 2)
    equal(mic["seconds"] as? Double, 2400)
    equal(mic["zero_fraction"] as? Double, 0.025, "доля нулей по секундам: 60 из 2400")
    equal(mic["clip_fraction"] as? Double, 0.003)
    equal(mic["rms_dbfs"] as? Double, -30, "одинаковый RMS остаётся")
    equal(mic["longest_zero_seconds"] as? Double, 25, "самые длинные нули — из первой части")
    equal(mic["longest_quiet_seconds"] as? Double, 90)
    equal(mic["alerts"] as? [String], ["digital_zeros"], "тревога первой части не теряется")
    let windows = mic["rms_dbfs_windows"] as? [String: Any] ?? [:]
    equal(windows["min"] as? Double, -60); equal(windows["max"] as? Double, -10)
    equal(windows["count"] as? Int, 240); equal(windows["median"] as? Double, -28, "медиана — у части с большим числом окон")
    equal((both["system"] as? [String: Any])?["seconds"] as? Double, 1800, "дорожка только во второй части")
    // RMS энергией: −20 и −40 по равному времени — около −23 dBFS, а не −30.
    let loud = MeetingQualityHistory.combineTrack(["seconds": 10.0, "rms_dbfs": -20.0], ["seconds": 10.0, "rms_dbfs": -40.0])
    equal(loud["rms_dbfs"] as? Double, -23)
    // Пустая вторая часть (запись тут же остановили) не прибавляет сессий.
    equal(MeetingQualityHistory.combine(previous: both, current: [:])["sessions"] as? Int, 2)
    check(MeetingQualityHistory.combine(previous: nil, current: [:])["sessions"] == nil, "ничего не было — ничего не пишем")
}

func runAlertLogTests() {
    equal(MeetingAlertLog.key(.mic, "digital_zeros"), "mic.digital_zeros")
    let first = MeetingAlertLog.entry(existing: nil, at: 125.04)
    equal(first["first_at_seconds"] as? Double, 125); equal(first["count"] as? Int, 1)
    let again = MeetingAlertLog.entry(existing: first, at: 1900)
    equal(again["first_at_seconds"] as? Double, 125, "первая секунда остаётся")
    equal(again["last_at_seconds"] as? Double, 1900); equal(again["count"] as? Int, 2)

    // В папке: две тревоги подряд и слияние манифеста — обе на месте, в отличие от `warnings`.
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mostik-alerts-\(UUID().uuidString)/2026-12-21-100000")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
    MeetingFolder.update(folder, MeetingAlertLog.patch(manifest: MeetingFolder.readManifest(folder), track: .mic, name: "digital_zeros", at: 30))
    MeetingFolder.update(folder, MeetingAlertLog.patch(manifest: MeetingFolder.readManifest(folder), track: .system, name: "call_audio_lost", at: 600))
    MeetingFolder.update(folder, MeetingAlertLog.patch(manifest: MeetingFolder.readManifest(folder), track: .mic, name: "digital_zeros", at: 900))
    let alerts = (MeetingFolder.readManifest(folder)?["recording"] as? [String: Any])?["alerts"] as? [String: Any] ?? [:]
    equal(Set(alerts.keys), ["mic.digital_zeros", "system.call_audio_lost"], "обе тревоги пережили слияние")
    let mic = alerts["mic.digital_zeros"] as? [String: Any]
    equal(mic?["count"] as? Int, 2); equal(mic?["first_at_seconds"] as? Double, 30)
}

func runCallConcurrencyTests() {
    // Счёт звонков.
    equal(CallConcurrency.count(known: [], browsers: [], generic: []), 0)
    equal(CallConcurrency.count(known: ["Discord"], browsers: ["Google Chrome"], generic: []), 2, "Discord и Meet во вкладке")
    equal(CallConcurrency.count(known: ["Zoom", "Zoom"], browsers: [], generic: []), 1, "хелперы одного приложения — один звонок")
    equal(CallConcurrency.count(known: ["FaceTime", "FaceTime"], browsers: [], generic: []), 1, "FaceTime и avconferenced")
    equal(CallConcurrency.count(known: ["Zoom"], browsers: [], generic: ["com.rogueamoeba.Loopback"]), 1,
          "утилита со входом и выходом рядом со звонком — не второй звонок")
    equal(CallConcurrency.count(known: [], browsers: [], generic: ["a", "b"]), 1, "неизвестные — один кандидат")

    // Старт: два звонка — глобальный tap с причиной.
    do {
        let multi = CallAudioScope.startCapture(family: "com.hnc.Discord", processesFound: true, concurrentCalls: 2)
        equal(multi.mode, .global); equal(multi.reason, .multipleCalls)
        equal(CallAudioScope.startCapture(family: "us.zoom.", processesFound: true, concurrentCalls: 1).mode, .process)
        equal(CallAudioScope.startCapture(family: nil, processesFound: false, concurrentCalls: 0).reason, .noCallApp)
        equal(CallAudioScope.startCapture(family: "us.zoom.", processesFound: false, concurrentCalls: 1).reason, .noProcesses)
        equal(CallAudioScope.manifestValue(mode: multi.mode, reason: multi.reason, family: nil, processes: [])["reason"] as? String,
              "multiple_calls")
    }
    // Посреди записи: второй звонок держится 6 с — переход, вспышка на опрос — нет.
    do {
        var watch = CallConcurrency.Watch()
        check(!watch.feed(count: 2, at: 100), "только появился")
        check(!watch.feed(count: 1, at: 102), "пропал — сброс")
        check(!watch.feed(count: 2, at: 104))
        check(!watch.feed(count: 2, at: 109))
        check(watch.feed(count: 2, at: 110), "6 с подряд — переход")
        var capture = SystemCaptureFallback(mode: .process)
        check(capture.multipleCalls(at: 95.25))
        equal(capture.mode, .global); equal(capture.reason, .multipleCalls); equal(capture.switchedAt, 95.25)
        check(!capture.multipleCalls(at: 200), "уже глобальный — повторно не переключаем")
        var global = SystemCaptureFallback(mode: .global, reason: .noCallApp)
        check(!global.multipleCalls(at: 1), "глобальный с начала — менять нечего")
        equal(global.reason, .noCallApp)
    }
}

func runCalendarRematchTests() {
    equal(CalendarRematch.rank(nil), 0)
    check(CalendarRematch.improves(current: nil, candidate: .time), "не было события — время лучше")
    check(CalendarRematch.improves(current: .time, candidate: .title))
    check(CalendarRematch.improves(current: .title, candidate: .callID))
    check(!CalendarRematch.improves(current: .title, candidate: .time), "хуже не меняем")
    check(!CalendarRematch.improves(current: .title, candidate: .title), "тот же способ не меняем")
    check(!CalendarRematch.improves(current: .callID, candidate: .callID))
    check(CalendarRematch.due(elapsed: 5, lastProbe: nil, current: .time), "первый повтор сразу")
    check(!CalendarRematch.due(elapsed: 14, lastProbe: 5, current: .time), "раньше 15 с — нет")
    check(CalendarRematch.due(elapsed: 20, lastProbe: 5, current: nil))
    check(!CalendarRematch.due(elapsed: 301, lastProbe: 280, current: .time), "после пяти минут — нет")
    check(!CalendarRematch.due(elapsed: 30, lastProbe: nil, current: .callID), "по коду уже найдено — хватит")

    // Другое событие заменяет всё от прежнего: ссылка на звонок прежнего не переживает слияние манифеста.
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let a = CalendarEvent(id: "A", title: "Планёрка", start: start, end: start.addingTimeInterval(3600),
                          others: ["Олег"], notes: "Повестка:\n- бюджет\n- найм", link: "https://telemost.yandex.ru/j/1")
    let b = CalendarEvent(id: "B", title: "Созвон с партнёром", start: start, end: start.addingTimeInterval(1800), others: ["Ира"])
    var manifest: [String: Any] = ["title": "Планёрка", "title_source": "calendar",
                                   "calendar": CalendarRematch.calendarValue(a, match: .time),
                                   "agenda": UpcomingMeeting(event: a).agenda]
    check(!(manifest["agenda"] as? [String] ?? []).isEmpty, "у прежнего события повестка есть")
    manifest = ManifestOutbox.overlayMerge(manifest, CalendarRematch.patch(found: b, method: .title, sameEvent: false, titleSource: "calendar"))
    let calendar = manifest["calendar"] as? [String: Any]
    equal(calendar?["event_id"] as? String, "B")
    check(calendar?["link"] is NSNull, "ссылка прежнего события стёрта явным null")
    equal(calendar?["match"] as? String, "title")
    equal(manifest["agenda"] as? [String], [], "повестка прежнего события стёрта")
    equal(manifest["title"] as? String, "Созвон с партнёром")
    equal((manifest["attendees"] as? [[String: Any]])?.first?["name"] as? String, "Ира")
    // То же событие — меняется только способ, остальное не трогаем.
    let same = CalendarRematch.patch(found: b, method: .callID, sameEvent: true, titleSource: nil)
    equal(Array(same.keys), ["calendar"])
    equal((same["calendar"] as? [String: Any])?.count, 1)
    // Название, введённое человеком, не заменяется.
    check(CalendarRematch.patch(found: b, method: .title, sameEvent: false, titleSource: "user")["title"] == nil)
    check(CalendarRematch.patch(found: b, method: .title, sameEvent: false, titleSource: nil)["title"] != nil, "нет источника — умолчание")
    // При старте (не замена) пустая ссылка не пишется вовсе.
    check(CalendarRematch.calendarValue(b, match: nil)["link"] == nil)
}
