import Foundation
import MostikCore

/// «Ничего не отправлять», сроки хранения встреч, FileVault и канал курьера.
func runSecurityMeasuresTests() {
    // Выключатель закрывает всё, что уходит, и ничего из выбранного не стирает.
    var s = MostikSettings()
    s.polish.backend = .claude
    s.polish.cloudConsent = true
    s.grantMeetingAI()
    s.meetingBackend = .claude
    s.agentContext.askCloud = true
    s.calendarEnabled = true
    s.calendarAccounts.google = CalendarAccounts.Account(login: "alex@example.com")
    s.calendarAccounts.google?.calendars = [RemoteCalendar(id: "work", name: "Work")]
    s.meetingHook.enabled = true
    s.meetingHook.command = "~/bin/after.sh"
    let before = s
    let open = DataLeaving(s, agentAccess: true)
    check(open.polishToCloud && open.meetingsToCloud && open.questionsToCloud && open.agents && open.meetingCommand
          && open.calendars == [.google], "до паузы уходит всё, что включено")

    s.sendNothing = true
    let closed = DataLeaving(s, agentAccess: true)
    check(!closed.dictationToCloud && !closed.voiceEditToCloud && !closed.voiceIntentsToCloud, "диктовка не уходит")
    check(!closed.meetingsToCloud && !closed.questionsToCloud, "встречи и вопросы не уходят")
    check(!closed.agents && !closed.meetingCommand && closed.calendars.isEmpty, "агенты, команда и календари на паузе")
    equal(s.polish.effectiveBackend, .off)
    equal(s.polish.consentedBackend, .claude, "выбор виден в Настройках")
    let grants = CloudGrants(settings: s)
    check(!grants.dictation && !grants.meetings, "движку согласие не передаётся")
    equal(MeetingAIPolicy.gate(s, localModel: false), .nothingLeaves)
    equal(MeetingAIPolicy.gate(s, sensitive: true, localModel: false), .sensitiveCloud, "причина встречи важнее общей")
    check(MeetingAIPolicy.gate(s, localModel: true) != .ready(.claude), "не облако и с локальной моделью")

    // Замена всего причёсывания целиком (экран настроек пишет структуру) паузу не снимает.
    s.polish = before.polish
    equal(s.polish.effectiveBackend, .off, "новое причёсывание тоже на паузе")

    // Файл настроек: пауза переживает перезапуск, согласия — тоже.
    if let data = try? JSONEncoder().encode(s), let back = try? JSONDecoder().decode(MostikSettings.self, from: data) {
        check(back.sendNothing, "пауза сохранилась")
        equal(back.polish.effectiveBackend, .off, "и действует после чтения")
        var resumed = back
        resumed.sendNothing = false
        equal(resumed.polish.effectiveBackend, .claude, "после паузы причёсывание прежнее")
        check(MeetingCloudPolicy.cloudAllowed(resumed), "согласие встреч не стёрто")
        equal(DataLeaving(resumed, agentAccess: true), open, "уходит ровно то же, что до паузы")
    } else { check(false, "настройки кодируются") }

    // Локальная модель от паузы не зависит.
    var local = MostikSettings()
    local.polish.backend = .mlx
    local.sendNothing = true
    equal(local.polish.effectiveBackend, .mlx, "модель на этом Mac работает")

    equal(MeetingHook.decide(before.meetingHook, event: .transcript, sensitive: false, trusted: true, nothingLeaves: true),
          .skip("send_nothing"), "команда после встречи не запускается")

    // Сроки: по умолчанию «всегда», чужие значения в файле — тоже «всегда».
    check(MostikSettings().meetingDays == nil && MostikSettings().meetingAudioDays == nil, "по умолчанию ничего не удаляется")
    let odd = try? JSONDecoder().decode(MostikSettings.self, from: Data("{\"meetingDays\":1,\"meetingAudioDays\":-5}".utf8))
    check(odd != nil && odd?.meetingDays == nil && odd?.meetingAudioDays == nil, "срок не из списка — всегда")
    let kept = try? JSONDecoder().decode(MostikSettings.self, from: Data("{\"meetingDays\":365,\"meetingAudioDays\":30}".utf8))
    check(kept?.meetingDays == 365 && kept?.meetingAudioDays == 30, "срок из списка читается")

    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func meeting(_ id: String, _ days: Double, transcribed: Bool = true, audio: Bool = true) -> MeetingRetention.Meeting {
        .init(id: id, since: now.addingTimeInterval(-days * 86_400), transcribed: transcribed, hasAudio: audio)
    }
    let all = [meeting("new", 5), meeting("mid", 40), meeting("old", 100), meeting("raw", 40, transcribed: false),
               meeting("silent", 40, audio: false), meeting("busy", 400), meeting("future", -3)]
    check(MeetingRetention.plan(all, audioDays: nil, meetingDays: nil, now: now).isEmpty, "без сроков план пуст")
    let plan = MeetingRetention.plan(all, audioDays: 30, meetingDays: 90, now: now, busy: ["busy"])
    equal(plan.meetings, ["old"], "встреча целиком")
    equal(plan.audio, ["mid"], "только звук; без расшифровки звук не трогаем")
    check(MeetingRetention.plan(all, audioDays: 1, meetingDays: 0, now: now).isEmpty, "срок не из списка ничего не удаляет")
    check(MeetingRetention.plan([meeting("edge", 30)], audioDays: nil, meetingDays: 30, now: now).isEmpty, "ровно срок — ещё живёт")

    equal(FileVault.isOn(status: "FileVault is On.\n"), true)
    equal(FileVault.isOn(status: "FileVault is On.\nEncryption in progress: Percent completed = 12\n"), true)
    equal(FileVault.isOn(status: "FileVault is Off.\n"), false)
    equal(FileVault.isOn(status: "Error: Unable to determine status"), nil, "не узнали — молчим")

    // Канал курьера приходит только от самого движка: снаружи он обошёл бы запрет сети.
    let env = EngineLaunch.environment(base: ["MOSTIK_COURIER": "3,4", "PATH": "/usr/bin"],
                                       home: URL(fileURLWithPath: "/tmp/m"), crashDir: nil)
    check(env["MOSTIK_COURIER"] == nil, "MOSTIK_COURIER снаружи не принимается")
}

/// Всё, что Mostik кладёт в буфер сам, помечено «только этот Mac»: иначе Universal Clipboard отдаёт его на iPhone.
func runHostOnlyClipboardTests() {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let paster = (try? String(contentsOf: root.appendingPathComponent("Sources/MostikKit/Paster.swift"), encoding: .utf8)) ?? ""
    for name in ["public func write(_ text: String", "public func writeTransient("] {
        guard let start = paster.range(of: name) else { check(false, "буфер: есть \(name)"); continue }
        let body = paster[start.upperBound...].prefix(900)
        check(body.contains("prepareForNewContents(with: .currentHostOnly)"), "буфер: \(name) — только этот Mac")
    }
}
