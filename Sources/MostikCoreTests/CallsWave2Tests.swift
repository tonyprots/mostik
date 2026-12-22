import Foundation
import MostikCore

// Волна 2 ревью 2026-12-21: звук посреди встречи (REC-3), tap на процессы звонка (REC-5),
// звонок вне списка (VKS-8), событие календаря по звонку (VKS-2), строка «источник имён» (VKS-5).

private let second = 16_000

private func chunk(zeros: Bool = false, level: Float = 0.1, clipped: Int = 0) -> TrackLevelStats {
    if zeros { return TrackLevelStats(samples: second, zeros: second) }
    var stats = TrackLevelStats.measure(Array(repeating: level, count: second - clipped))
    stats.merge(TrackLevelStats.measure(Array(repeating: Float(1), count: clipped)))
    return stats
}

func runMeetingLevelWatchTests() {
    // Сводка буфера: нули, перегруз, RMS.
    do {
        let s = TrackLevelStats.measure([0, 0, 0.5, -1, 1])
        equal(s.samples, 5); equal(s.zeros, 2); equal(s.clipped, 2)
        check(!s.allZero)
        check(TrackLevelStats.measure([0, 0]).allZero, "одни нули")
        check(!TrackLevelStats().allZero, "пустая сводка — не нули")
        equal(TrackLevelStats.measure([0, 0]).rmsDB, MeetingLevelWatch.floorDB, "ровный ноль — нижняя граница, не −∞")
        check(abs((TrackLevelStats.measure([0.1, -0.1]).rmsDB ?? 0) - (-20)) < 0.01, "0,1 — −20 dBFS")
    }

    // Микрофон уходит в нули на 21-й минуте — предупреждение через 20 с нулей, снимается со звуком.
    do {
        var watch = MeetingLevelWatch()
        var events: [MeetingLevelWatch.Event] = []
        for _ in 0..<1200 { events += watch.feed([.mic: chunk(), .system: chunk()], seconds: 1, callActive: true) }
        equal(events, [], "живой звук — тихо")
        for i in 0..<19 {
            equal(watch.feed([.mic: chunk(zeros: true), .system: chunk()], seconds: 1, callActive: true), [], "нули \(i + 1) с — ещё рано")
        }
        equal(watch.feed([.mic: chunk(zeros: true), .system: chunk()], seconds: 1, callActive: true),
              [.alert(.mic, .digitalZeros)], "20 с нулей посреди встречи")
        equal(watch.feed([.mic: chunk(zeros: true), .system: chunk()], seconds: 1, callActive: true), [], "второй раз не повторяем")
        check(watch.active(.mic).contains(.digitalZeros))
        equal(watch.feed([.mic: TrackLevelStats(), .system: chunk()], seconds: 1, callActive: true), [],
              "нет буферов — дело сторожа дорожек, предупреждение не снимаем")
        equal(watch.feed([.mic: chunk(), .system: chunk()], seconds: 1, callActive: true),
              [.recovered(.mic, .digitalZeros)], "звук вернулся — снимаем")
        let quality = watch.manifestValue
        let mic = quality["mic"] as? [String: Any] ?? [:]
        equal(mic["alerts"] as? [String], ["digital_zeros"], "в сводке остаётся, что было")
        equal(mic["longest_zero_seconds"] as? Double, 21)
        check((mic["zero_fraction"] as? Double ?? 0) > 0, "доля нулей")
        equal(((quality["system"] as? [String: Any])?["alerts"] as? [String]), [], "у собеседников всё хорошо")
    }

    // Нули у звука звонка — это просто тишина; тревога — только если собеседников было слышно и звонок идёт.
    do {
        var watch = MeetingLevelWatch()
        var events: [MeetingLevelWatch.Event] = []
        for _ in 0..<300 { events += watch.feed([.mic: chunk(), .system: chunk(zeros: true)], seconds: 1, callActive: true) }
        equal(events, [], "собеседников не было слышно ни разу — не наша тревога (её даёт сторож про разрешение)")
        _ = watch.feed([.mic: chunk(), .system: chunk()], seconds: 1, callActive: true)
        for _ in 0..<119 { events += watch.feed([.mic: chunk(), .system: chunk(zeros: true)], seconds: 1, callActive: true) }
        equal(events, [], "до двух минут тишины — пауза")
        equal(watch.feed([.mic: chunk(), .system: TrackLevelStats()], seconds: 1, callActive: true),
              [.alert(.system, .callAudioLost)], "две минуты без собеседников при идущем звонке")
        equal(watch.feed([.mic: chunk(), .system: chunk(zeros: true)], seconds: 1, callActive: false),
              [.recovered(.system, .callAudioLost)], "звонок закончился — молчание законно")
    }

    // Очная встреча (звонка нет) — тишина собеседников не тревожит; у встречи в комнате дорожки системы нет вовсе.
    do {
        var watch = MeetingLevelWatch(tracks: [.mic])
        var events: [MeetingLevelWatch.Event] = []
        for _ in 0..<400 { events += watch.feed([.mic: chunk()], seconds: 1, callActive: false) }
        equal(events, [])
        check(watch.manifestValue["system"] == nil, "дорожки нет — нет и сводки")
    }

    // Перегруз и окна RMS в сводке.
    do {
        var watch = MeetingLevelWatch(tracks: [.mic])
        for _ in 0..<10 { _ = watch.feed([.mic: chunk(level: 0.01)], seconds: 1, callActive: false) }
        for _ in 0..<10 { _ = watch.feed([.mic: chunk(level: 0.5, clipped: 1600)], seconds: 1, callActive: false) }
        let mic = watch.manifestValue["mic"] as? [String: Any] ?? [:]
        equal(mic["clip_fraction"] as? Double, 0.05, "5 % отсчётов в перегрузе")
        let windows = mic["rms_dbfs_windows"] as? [String: Any] ?? [:]
        equal(windows["count"] as? Int, 2, "два окна по 10 с")
        equal(windows["min"] as? Double, -40, "тихое окно")
        check((windows["max"] as? Double ?? -100) > -7, "громкое окно")
        equal(mic["seconds"] as? Double, 20)
    }
    check(!MeetingLevelText.detail(.digitalZeros).isEmpty && !MeetingLevelText.title(.callAudioLost).isEmpty)
}

func runCallAudioScopeTests() {
    let prefixes = ["us.zoom.", "com.google.Chrome", "ru.yandex.desktop.telemost", "com.microsoft.teams"]
    equal(CallAudioScope.family(of: "com.google.Chrome.helper", knownPrefixes: prefixes), "com.google.Chrome")
    equal(CallAudioScope.family(of: "us.zoom.xos", knownPrefixes: prefixes), "us.zoom.")
    equal(CallAudioScope.family(of: "ru.example.talk.helper.renderer", knownPrefixes: prefixes), "ru.example.talk",
          "неизвестное приложение — без хвоста .helper")
    equal(CallAudioScope.family(of: "", knownPrefixes: prefixes), nil)

    let processes = [
        CallAudioScope.Process(object: 10, pid: 100, bundleID: "com.google.Chrome"),
        CallAudioScope.Process(object: 11, pid: 101, bundleID: "com.google.Chrome.helper"),
        CallAudioScope.Process(object: 12, pid: 102, bundleID: "com.google.Chrome.helper.renderer"),
        CallAudioScope.Process(object: 20, pid: 200, bundleID: "com.apple.Music"),
        CallAudioScope.Process(object: 30, pid: 300, bundleID: "us.zoom.xos"),
        CallAudioScope.Process(object: 31, pid: 301, bundleID: "us.zoom.CptHost"),
        CallAudioScope.Process(object: 40, pid: 999, bundleID: "app.mostik.mac"),
        CallAudioScope.Process(object: 50, pid: 500, bundleID: ""),
    ]
    equal(CallAudioScope.select(processes, family: "com.google.Chrome", ownPID: 999).map(\.object), [10, 11, 12],
          "браузер вместе со всеми хелперами, музыка — нет")
    equal(CallAudioScope.select(processes, family: "us.zoom.", ownPID: 999).map(\.object), [30, 31], "Zoom и CptHost")
    equal(CallAudioScope.select(processes, family: "app.mostik", ownPID: 999), [], "свой процесс — никогда")
    equal(CallAudioScope.select(processes, family: nil, ownPID: 999), [], "звонок неизвестен — глобальный tap")
    equal(CallAudioScope.select(processes, family: "ru.yandex.desktop.telemost", ownPID: 999), [],
          "процессов звонка нет среди звуковых — глобальный tap")

    let value = CallAudioScope.manifestValue(mode: .process, reason: nil, family: "us.zoom.",
                                             processes: ["us.zoom.xos", "us.zoom.CptHost", "us.zoom.xos"])
    equal(value["mode"] as? String, "process")
    equal(value["processes"] as? [String], ["us.zoom.CptHost", "us.zoom.xos"], "без повторов, по порядку")
    check(value["reason"] == nil)

    // Запасной путь: молчит с начала — через 10 с звонка; был звук и пропал — через минуту; без звонка — никогда.
    do {
        var f = SystemCaptureFallback(mode: .process)
        check(!f.shouldSwitch(elapsed: 9, heard: false, quietFor: 9, callActive: true), "рано")
        check(!f.shouldSwitch(elapsed: 30, heard: false, quietFor: 30, callActive: false), "звонка нет — тишина законна")
        check(f.shouldSwitch(elapsed: 10, heard: false, quietFor: 10, callActive: true), "10 с без звука на звонке")
        equal(f.mode, .global); equal(f.reason, .processSilent); equal(f.switchedAt, 10)
        check(!f.shouldSwitch(elapsed: 100, heard: false, quietFor: 100, callActive: true), "переключение одно")
    }
    do {
        var f = SystemCaptureFallback(mode: .process)
        check(!f.shouldSwitch(elapsed: 300, heard: true, quietFor: 59, callActive: true), "пауза в разговоре")
        check(f.shouldSwitch(elapsed: 301, heard: true, quietFor: 60, callActive: true), "клиент перезапустил звуковой процесс")
        check(SystemCaptureFallback.firstSoundWithin < MeetingWatchdog.systemSilentWarnAfter,
              "переключаемся раньше, чем сторож скажет «нет разрешения»")
        check(SystemCaptureFallback.silentAfter < MeetingLevelWatch.systemLostAfter, "и раньше, чем «собеседников не слышно»")
    }
    do {
        var f = SystemCaptureFallback(mode: .process)
        f.tapFailed()
        equal(f.mode, .global); equal(f.reason, .tapFailed)
        // Посреди записи: секунда перехода пишется для любой причины, не только для тишины.
        var mid = SystemCaptureFallback(mode: .process)
        mid.tapFailed(at: 120)
        equal(mid.reason, .tapFailed); equal(mid.switchedAt, 120, "tap не пересобрался после смены устройства вывода")
        var gone = SystemCaptureFallback(mode: .process)
        gone.processesGone(at: 300)
        equal(gone.mode, .global); equal(gone.reason, .noProcesses, "пересборка не нашла процессов звонка")
        equal(gone.switchedAt, 300)
        gone.tapFailed(at: 400)
        equal(gone.reason, .noProcesses, "переход один: следующая причина прежнюю не затирает")
        // Звонок перешёл в другое приложение — tap на прежнее слышит не тот звонок.
        var moved = SystemCaptureFallback(mode: .process)
        check(!moved.shouldSwitch(current: "com.google.Chrome", captured: "com.google.Chrome", elapsed: 50), "тот же звонок")
        check(!moved.shouldSwitch(current: nil, captured: "com.google.Chrome", elapsed: 51), "детектор мигнул — не повод")
        check(moved.shouldSwitch(current: "us.zoom.", captured: "com.google.Chrome", elapsed: 95), "из Meet в Zoom")
        equal(moved.reason, .callChanged); equal(moved.switchedAt, 95)
        check(!moved.shouldSwitch(current: "com.hnc.Discord", captured: "com.google.Chrome", elapsed: 99), "уже глобальный")
        // Манифест сливается глубоко: пустой список процессов пишется явно и затирает прежний.
        let global = CallAudioScope.manifestValue(mode: .global, reason: .noCallApp, family: nil, processes: [])
        equal(global["processes"] as? [String], [], "без ключа остался бы список процессов со старта")
        let merged = ManifestOutbox.overlayMerge(["system_capture": ["mode": "process", "processes": ["us.zoom.xos"]]],
                                         ["system_capture": global])
        equal((merged["system_capture"] as? [String: Any])?["processes"] as? [String], [])
        let g = SystemCaptureFallback(mode: .global)
        equal(g.reason, .noCallApp, "глобальный без причины — звонок неизвестен")
    }
}

func runWatchdogRearmTests() {
    // Tap на процессы молчал 10 с и ушёл на глобальный — «нет разрешения» не раньше, чем через 15 с после этого.
    var dog = MeetingWatchdog(startedAt: 0)
    for t in 1...10 {
        dog.buffer(.mic, at: Double(t), level: 0.5); dog.buffer(.system, at: Double(t), level: 0)
        _ = dog.tick(at: Double(t), systemExpected: true)
    }
    dog.rearmSystemSilent()
    var warned: [Double] = []
    for t in 11...30 {
        dog.buffer(.mic, at: Double(t), level: 0.5); dog.buffer(.system, at: Double(t), level: 0)
        if dog.tick(at: Double(t), systemExpected: true).contains(.warnSystemSilent) { warned.append(Double(t)) }
    }
    equal(warned, [25], "15 с от переключения, а не от начала записи")
}

func runProbableCallTests() {
    let known: (String) -> Bool = { $0.hasPrefix("us.zoom.") || $0.hasPrefix("com.google.Chrome") }
    var p = ProbableCall()
    let talk = ProbableCall.Seen(bundleID: "ru.example.talk", input: true, output: true)
    let dictation = ProbableCall.Seen(bundleID: "com.example.Handy", input: true, output: true)
    let wispr = ProbableCall.Seen(bundleID: "com.electron.wispr-flow", input: true, output: true)
    let recorder = ProbableCall.Seen(bundleID: "com.example.recorder", input: true, output: false)
    let zoom = ProbableCall.Seen(bundleID: "us.zoom.xos", input: true, output: true)
    equal(p.feed([talk, dictation, wispr, recorder, zoom], at: 0, known: known), nil, "сразу — нет")
    equal(p.feed([talk, dictation, wispr, recorder, zoom], at: 14, known: known), nil, "14 с — ещё нет")
    equal(p.feed([talk, dictation, wispr, recorder, zoom], at: 15, known: known), "ru.example.talk",
          "вход и выход 15 с — похоже на звонок; диктовки, запись без вывода и известные — нет")
    equal(p.feed([recorder], at: 16, known: known), nil, "отпустил — сбрасываем")
    equal(p.feed([talk], at: 17, known: known), nil, "снова с нуля")
    equal(p.feed([ProbableCall.Seen(bundleID: "ru.example.talk", input: true, output: false)], at: 20, known: known), nil,
          "вывод пропал — счёт заново")
    check(ProbableCall.isExcluded("app.mostik.mac.helper"), "свои хелперы")
    check(ProbableCall.isExcluded("com.apple.SpeechRecognitionCore.speechrecognitiond"))
    check(ProbableCall.isExcluded(""), "без bundle id — системная служба")
    check(!ProbableCall.isExcluded("ru.example.talk"))

    // Кто звонок, когда микрофон держат несколько: утилита со входом и выходом не перебивает браузер.
    equal(CallPrecedence.pick(known: nil, browser: "com.google.Chrome.helper", generic: "com.rogueamoeba.audiohijack")?.kind, .browser,
          "Meet в Chrome и Audio Hijack — звонок в браузере")
    equal(CallPrecedence.pick(known: nil, browser: "com.google.Chrome.helper", generic: "com.rogueamoeba.audiohijack")?.bundle,
          "com.google.Chrome.helper")
    equal(CallPrecedence.pick(known: "us.zoom.xos", browser: "com.google.Chrome.helper", generic: "ru.example.talk")?.kind, .known)
    equal(CallPrecedence.pick(known: nil, browser: nil, generic: "ru.example.talk")?.kind, .generic, "клиент вне списка")
    check(CallPrecedence.pick(known: nil, browser: nil, generic: nil) == nil)

    equal(CallServiceName.name(urls: ["https://ktalk.ru/abc"], russian: true), "Контур.Толк")
    equal(CallServiceName.name(windowTitles: ["Meet – abc-defg-hij"], russian: false), "Google Meet")
    equal(CallServiceName.name(windowTitles: ["Почта", "Телемост"], russian: true), "Телемост")
    equal(CallServiceName.name(windowTitles: ["How to meet - people"], russian: true), nil, "«meet» в середине — не Meet")
    equal(CallServiceName.name(windowTitles: ["Документ"], russian: true), nil)
}

func runCalendarMatchTests() {
    let base = Date(timeIntervalSince1970: 1_766_300_000)
    func at(_ minutes: Double) -> Date { base.addingTimeInterval(minutes * 60) }
    // Два пересекающихся слота: «Синк Альфа» в Meet и «Обзор Бета» в Телемосте, оба идут сейчас.
    let alpha = CalendarEvent(id: "a", title: "Синк Альфа", start: at(-5), end: at(55),
                              attendees: ["Я", "Зоя Тестова"], link: "https://meet.google.com/abc-defg-hij")
    let beta = CalendarEvent(id: "b", title: "Обзор Бета / regular", start: at(-3), end: at(27),
                             attendees: ["Я", "Яков Примеров"],
                             notes: "Ссылка: https://telemost.360.yandex.ru/j/12345678901234")
    let zoom = CalendarEvent(id: "z", title: "Созвон", start: at(0), end: at(30), attendees: ["Я", "Ада Условная"],
                             notes: "Join Zoom Meeting\nMeeting ID: 912 3456 7890")
    let teams = CalendarEvent(id: "t", title: "Teams sync", start: at(0), end: at(30), attendees: ["Я", "Ян Пример"],
                              link: "https://teams.microsoft.com/l/meetup-join/19%3ameeting_ZmFrZQ%40thread.v2/0")
    let events = [alpha, beta, zoom, teams]

    // По времени раньше выигрывал бы начатый раньше (alpha); код звонка выбирает правильный.
    let tele = CalendarMatch.choose(events, at: at(1), call: .init(urls: ["https://telemost.360.yandex.ru/j/12345678901234"]))
    equal(tele?.event.id, "b"); equal(tele?.method, .callID)
    let meet = CalendarMatch.choose(events, at: at(1), call: .init(titles: ["Meet – abc-defg-hij"]))
    equal(meet?.event.id, "a"); equal(meet?.method, .callID, "код Meet из заголовка вкладки")
    let z = CalendarMatch.choose(events, at: at(1), call: .init(urls: ["https://us02web.zoom.us/j/91234567890?pwd=x"]))
    equal(z?.event.id, "z"); equal(z?.method, .callID, "номер Zoom из ссылки против «Meeting ID» в описании")
    let t = CalendarMatch.choose(events, at: at(1), call: .init(urls: ["https://teams.microsoft.com/l/meetup-join/19:meeting_zmfrzq@thread.v2/0"]))
    equal(t?.event.id, "t"); equal(t?.method, .callID)
    // Код совпал, но встреча начнётся через 40 минут — всё равно она: код надёжнее времени.
    let early = CalendarMatch.choose([alpha], at: at(-45), call: .init(titles: ["Meet - abc-defg-hij"]))
    equal(early?.method, .callID)

    // Названия: из журнала Телемоста без хвоста календаря.
    let byTitle = CalendarMatch.choose(events, at: at(1), call: .init(titles: ["Обзор Бета"]))
    equal(byTitle?.event.id, "b"); equal(byTitle?.method, .title)
    // Ничего не известно — время, как раньше (`CalendarLogic.current`).
    let byTime = CalendarMatch.choose(events, at: at(1), call: .init())
    equal(byTime?.event.id, CalendarLogic.current(in: events, at: at(1))?.id); equal(byTime?.method, .time)
    let unrelated = CalendarMatch.choose(events, at: at(1), call: .init(titles: ["Zoom Meeting"]))
    equal(unrelated?.method, .time, "служебный заголовок окна — не название")
    equal(CalendarMatch.choose(events, at: at(200), call: .init()).map(\.method), nil, "ничего не идёт")
    // Чужой код не цепляет: звонок в другом Meet — по времени.
    equal(CalendarMatch.choose(events, at: at(1), call: .init(titles: ["Meet - xyz-abcd-efg"]))?.method, .time)

    check(CalendarMatch.similarity("Синк Альфа", "синк альфа / regular") >= 1, "хвост календаря не мешает")
    check(CalendarMatch.similarity("Синк Альфа", "Обзор Бета") == 0)

    // Одно слово из служебного заголовка окна не равно названию события.
    check(CalendarMatch.similarity("Chat | Microsoft Teams", "Chat platform review") < CalendarMatch.titleThreshold,
          "остаток заголовка главного окна Teams")
    check(CalendarMatch.similarity("Стендап", "Стендап / regular") >= 1, "короткое название целиком — по-прежнему то же")
    check(CalendarMatch.similarity("Weekly sync | Microsoft Teams", "Weekly sync: квартал") >= CalendarMatch.titleThreshold)
    do {
        let weekly = CalendarEvent(id: "w", title: "Weekly sync", start: at(-30), end: at(30), attendees: ["Я"])
        let chat = CalendarEvent(id: "c", title: "Chat platform review", start: at(5), end: at(35), attendees: ["Я"])
        let pick = CalendarMatch.choose([weekly, chat], at: at(0), call: .init(titles: ["Chat | Microsoft Teams"]))
        equal(pick?.event.id, "w"); equal(pick?.method, .time, "идущее событие, а не совпавшее одним словом")
    }
    // Личная комната на встречах подряд: код совпал с закончившимся событием, а идёт другое.
    do {
        let room = "https://telemost.yandex.ru/j/55555555555"
        let a = CalendarEvent(id: "a", title: "Разбор", start: at(-76), end: at(-16), attendees: ["Я"], link: room)
        let b = CalendarEvent(id: "b", title: "Планирование", start: at(-1), end: at(44), attendees: ["Я"])
        let pick = CalendarMatch.choose([a, b], at: at(0), call: .init(urls: [room]))
        equal(pick?.event.id, "b"); equal(pick?.method, .time, "закончившееся по коду не перебивает идущее")
        let alone = CalendarMatch.choose([a], at: at(0), call: .init(urls: [room]))
        equal(alone?.event.id, "a"); equal(alone?.method, .callID, "рядом по времени ничего — код всё ещё лучше, чем ничего")
    }
}

func runTelemostCurrentMeetingTests() {
    typealias E = TelemostLog.Event
    let x = "https://telemost.360.yandex.ru/j/111", y = "https://telemost.360.yandex.ru/j/222"
    let inX: [E] = [E(method: "handleMeetingInfo", meetingID: x, meetingName: "Встреча А"),
                    E(method: "handleMeetingConnect", meetingID: x)]
    equal(TelemostLog.currentMeeting(inX)?.id, x); equal(TelemostLog.currentMeeting(inX)?.name, "Встреча А")
    let left = inX + [E(method: "handleMeetingDisconnect", meetingID: x)]
    check(TelemostLog.currentMeeting(left) == nil, "вышел из встречи — номер прошлой не выдаём за текущую")
    let lobbyY = left + [E(method: "handleMeetingInfo", meetingID: y, meetingName: "Встреча Б")]
    check(TelemostLog.currentMeeting(lobbyY) == nil, "в лобби новой встречи ещё не подключён")
    let inY = lobbyY + [E(method: "handleMeetingConnect", meetingID: y)]
    equal(TelemostLog.currentMeeting(inY)?.id, y, "подключился к новой — её номер")
    equal(TelemostLog.currentMeeting(inY)?.name, "Встреча Б")
    let bareReconnect = left + [E(method: "handleMeetingConnect")]
    check(TelemostLog.currentMeeting(bareReconnect) == nil, "подключение без номера после выхода — не знаем, к какой")
    let bareFirst: [E] = [E(method: "handleMeetingInfo", meetingID: x), E(method: "handleMeetingConnect")]
    equal(TelemostLog.currentMeeting(bareFirst)?.id, x, "подключение без номера сразу после сведений о встрече")
    check(TelemostLog.currentMeeting([E(method: "handleMeetingInfo", meetingID: x)]) == nil, "подключения в хвосте нет")
}

func runSpeakerNameStatusTests() {
    typealias S = SpeakerNameStatus
    equal(S.line(.init(source: nil)), nil, "звонка нет — строки нет")
    let noAX = S.line(.init(source: .zoom, accessibility: false))
    check(noAX?.action == true && noAX?.text.contains("Универсальный доступ") == true)

    let zoomNoScreen = S.line(.init(source: .zoom, screenRecording: false))
    check(zoomNoScreen?.action == true && zoomNoScreen?.opensScreenSettings == true
          && zoomNoScreen?.text.contains("Запись экрана") == true, "Zoom без «Записи экрана»")
    equal(S.line(.init(source: .zoom, screenRecording: true))?.action, false)

    // Десктопный Телемост: имена из списка участников читаются через Универсальный доступ, без кадров.
    let teleNoScreen = S.line(.init(source: .telemostDesktop, screenRecording: false))
    check(teleNoScreen?.text.contains("список участников") == true && teleNoScreen?.text.contains("Запись экрана") == true
          && teleNoScreen?.opensScreenSettings == true, "без «Записи экрана» — откройте список, запись добавит плитки")
    check(teleNoScreen?.text.contains("календар") == false, "имена не «только из календаря»")
    let teleList = S.line(.init(source: .telemostDesktop, screenRecording: true, namesSeen: false))
    check(teleList?.action == true && teleList?.text.contains("список участников") == true, "Телемост: откройте список")
    let teleRead = S.line(.init(source: .telemostDesktop, screenRecording: false, namesSeen: true))
    check(teleRead?.action == false && teleRead?.opensScreenSettings == false, "имена уже читаются — «Запись экрана» не просим")
    let textOnly = S.line(.init(source: .telemostDesktop, screenRecording: true, framesAllowed: false))
    check(textOnly?.text.contains("Только текст") == true && textOnly?.text.contains("список участников") == true
          && textOnly?.text.contains("календар") == false, "«только текст» — список участников всё равно читается")
    equal(S.line(.init(source: .telemostDesktop, screenRecording: true, framesAllowed: false, namesSeen: true))?.action, false)
    // Веб-Телемост: имена из дерева страницы, «Запись экрана» не нужна вовсе.
    equal(S.line(.init(source: .telemostWeb, screenRecording: true, namesSeen: true))?.action, false)
    let web = S.line(.init(source: .telemostWeb, screenRecording: false))
    check(web?.opensScreenSettings == false && web?.text.contains("Запис") == false, "веб-Телемост не просит «Запись экрана»")

    for (source, app) in [(S.Source.teams, "Teams"), (.slack, "Slack")] {
        let off = S.line(.init(source: source, screenRecording: true))
        check(off?.action == true && off?.text.contains("включите субтитры") == true && off?.text.hasPrefix(app) == true, app)
        equal(S.line(.init(source: source, captionsSeen: true))?.action, false)
    }
    check(S.line(.init(source: .meet))?.text.contains("включите субтитры") == true, "Meet без имён и субтитров")
    equal(S.line(.init(source: .meet, namesSeen: true))?.action, false)
    check(S.line(.init(source: .unsupported(app: "Контур.Толк"), accessibility: false))?.text.contains("Универсальный доступ") == true,
          "без доступа не говорим, что клиент не читается: окна не видно никакого")
    let other = S.line(.init(source: .unsupported(app: "Контур.Толк")))
    check(other?.action == false && other?.text.contains("Контур.Толк") == true && other?.text.contains("календаря") == true)

    // Память источника: вкладку звонка увели на документ — цель пропала, но источник и прочитанное остаются.
    do {
        var m = S.Memory()
        m.callApp("Google Meet")
        equal(m.facts(elapsed: 3, accessibility: true, screenRecording: false, framesAllowed: true), nil,
              "первые секунды записи окно ещё ищут — «не читается» не говорим")
        equal(m.facts(elapsed: 12, accessibility: true, screenRecording: false, framesAllowed: true)?.source,
              .unsupported(app: "Google Meet"), "так и не нашли — честно: окно не читается")
        m.report(source: .meet, namesSeen: false, captionsSeen: true)
        m.report(source: nil, namesSeen: false, captionsSeen: false)
        let away = m.facts(elapsed: 60, accessibility: true, screenRecording: false, framesAllowed: true)
        equal(away?.source, .meet, "вкладка в фоне — источник прежний")
        equal(away?.captionsSeen, true, "и субтитры не забыты")
        m.report(source: .meet, namesSeen: false, captionsSeen: false)
        equal(m.facts(elapsed: 61, accessibility: true, screenRecording: false, framesAllowed: true)?.captionsSeen, true,
              "вернулся на вкладку — снова субтитры не просим")
        m.callApp("Zoom")
        equal(m.facts(elapsed: 62, accessibility: true, screenRecording: false, framesAllowed: true)?.source, .unsupported(app: "Zoom"),
              "другой звонок — прежние сведения к нему не относятся")
    }
    do {
        var m = S.Memory()
        m.report(source: .zoom, namesSeen: true, captionsSeen: false)
        m.callApp("Zoom")
        equal(m.facts(elapsed: 1, accessibility: true, screenRecording: true, framesAllowed: true)?.source, .zoom,
              "наблюдатель отчитался раньше детектора — не сбрасываем")
        m.callApp(nil)
        equal(m.facts(elapsed: 100, accessibility: true, screenRecording: true, framesAllowed: true), nil, "звонок кончился")
    }

    check(S.checkupDetail(screenRecording: false, russian: true).contains("Телемоста"),
          "в «Проверке» сказано, что без «Записи экрана» не работают имена, а не только слайды")
    check(S.checkupDetail(screenRecording: false, russian: false).contains("Zoom"))
}
