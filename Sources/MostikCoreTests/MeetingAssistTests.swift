import Foundation
import MostikCore

/// П7: вопросы по ходу встречи (M19), подсказки (M9), кадры окна звонка (W26). Данные и картинки синтетические.
func runMeetingAssistTests() {
    // MARK: настройки — умолчания, старый файл, битый шаг
    do {
        let old = try? JSONDecoder().decode(MostikSettings.self, from: Data(#"{"language":"ru"}"#.utf8))
        equal(old?.meetingAssist, MeetingAssistSettings(), "без поля — умолчания")
        check(old?.meetingAssist.hints == false, "подсказки выключены по умолчанию")
        check(old?.meetingAssist.questions == true, "журнал вопросов включён: локально и без новой модели")
        let bad = try? JSONDecoder().decode(MeetingAssistSettings.self, from: Data(#"{"frameInterval":1}"#.utf8))
        equal(bad?.frameInterval, MeetingAssistSettings.defaultFrameInterval, "шаг вне списка — по умолчанию")
        let ten = try? JSONDecoder().decode(MeetingAssistSettings.self, from: Data(#"{"frameInterval":10}"#.utf8))
        equal(ten?.frameInterval, 3, "прежнее умолчание 10 с — теперь 3 с")
        func assist(_ json: String) -> MeetingAssistSettings? { try? JSONDecoder().decode(MeetingAssistSettings.self, from: Data(json.utf8)) }
        equal(assist("{}")?.messengerWindow, false, "новый человек ничего не выбирал — переписку не снимаем")
        equal(assist(#"{"slides":true}"#)?.messengerWindow, true, "слайды включил сам ещё до умолчания — выбор явный")
        equal(assist(#"{"slides":false}"#)?.messengerWindow, false)
        let fresh = (try? JSONEncoder().encode(MeetingAssistSettings())).flatMap { String(data: $0, encoding: .utf8) }
        equal(assist(fresh ?? "")?.messengerWindow, false, "сохранённое умолчание выбором не становится")
        var s = MostikSettings()
        s.meetingAssist.hints = true
        s.meetingAssist.frameInterval = 20
        let back = (try? JSONEncoder().encode(s)).flatMap { try? JSONDecoder().decode(MostikSettings.self, from: $0) }
        equal(back?.meetingAssist.hints, true)
        equal(back?.meetingAssist.frameInterval, 20)
        // Согласия на кадры в настройках нет вовсе — оно не может «запомниться» между встречами.
        let keys = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(MeetingAssistSettings()))) as? [String: Any]
        check(keys?.keys.contains { $0.lowercased().contains("consent") || $0.lowercased().contains("frames") } == false,
              "в настройках нет согласия на кадры")
    }

    // MARK: M19 — журнал из ответа движка и из файла
    do {
        let reply: JSONValue = .array([
            .object(["id": .string("q1"), "at": .number(12), "track": .string("system"),
                     "text": .string("Сколько стоит лицензия?"), "status": .string("pending"), "layer": .string("judge")]),
            .object(["id": .string("q2"), "at": .number(5), "track": .string("mic"), "text": .string("Кто возьмёт?"),
                     "status": .string("answered"), "answer": .string("Я возьму."), "answered_by": .string("Борис")]),
            .object(["text": .string("без id")]),
        ])
        let list = MeetingQuestion.list(reply)
        equal(list.map(\.id), ["q1", "q2"], "битый элемент пропущен")
        equal(list[0].layer, "judge")
        equal(list[1].status, .answered)
        let merged = MeetingQuestion.merge(list, [MeetingQuestion(id: "q1", at: 12, track: "system", text: "Сколько стоит лицензия?",
                                                                  status: .unanswered)])
        equal(merged.map(\.id), ["q2", "q1"], "по времени")
        equal(merged.last?.status, .unanswered, "обновление по id")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mostik-assist-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = #"{"schema":"mostik.questions","version":1,"items":[{"id":"q1","at":3,"track":"system","text":"Когда релиз?","status":"unanswered"}]}"#
        try? file.write(to: dir.appendingPathComponent(MeetingQuestion.fileName), atomically: true, encoding: .utf8)
        equal(MeetingQuestion.load(folder: dir).first?.status, .unanswered)
        equal(MeetingQuestion.load(folder: dir.appendingPathComponent("нет")), [], "нет файла — пусто")
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: M9 — подсказка: разбор ответа, подписи, частота, кому
    do {
        let payload: [String: JSONValue] = [
            "status": .string("found"), "question": .string("Сколько стоит лицензия?"),
            "snippet": .string("Одна лицензия стоит 2100 долларов в месяц."),
            "source": .object(["kind": .string("source"), "title": .string("notes/licenses.md · Бюджет"),
                               "path": .string("/tmp/notes/licenses.md"), "line": .number(3)]),
            "more": .array([.object(["title": .string("Синк по бюджету")])]),
            "glossary": .array([.object(["term": .string("A100"), "path": .string("/tmp/repo/README.md"), "line": .number(7)])]),
        ]
        let hint = MeetingHint(id: "q1", payload: payload)
        equal(hint?.kind, .source)
        equal(hint?.sourceLabel, "licenses.md:3")
        equal(hint?.more, ["Синк по бюджету", "A100 — README.md:7"])
        check(hint?.answer == nil, "без модели — только фрагмент")
        let meeting = MeetingHint(id: "q2", payload: ["status": .string("found"), "question": .string("?"),
                                                      "source": .object(["kind": .string("meeting"), "title": .string("Синк"),
                                                                         "meeting": .string("2026-10-01-100000"), "at": .number(754)])])
        equal(meeting?.sourceLabel, "Синк · 12:34")
        let glossary = MeetingHint(id: "q3", payload: ["status": .string("found"), "question": .string("?"),
                                                       "glossary": .array([.object(["term": .string("PaymentGateway"),
                                                                                    "path": .string("/r/README.md"), "line": .number(3)])])])
        equal(glossary?.kind, .glossary)
        equal(glossary?.sourceLabel, "README.md:3")
        check(MeetingHint(id: "q4", payload: ["status": .string("none")]) == nil, "ничего не нашлось — карточки нет")

        var throttle = HintThrottle()
        check(throttle.allows(at: 100))
        throttle.shown(at: 100)
        check(!throttle.allows(at: 119.9), "не чаще одной за 20 с")
        check(throttle.allows(at: 120))

        // Открытые вопросы — выше отвеченных, порядок внутри группы сохраняется.
        var asked = [MeetingQuestion(id: "a", at: 1, track: "system", text: "1"),
                     MeetingQuestion(id: "b", at: 2, track: "system", text: "2"),
                     MeetingQuestion(id: "c", at: 3, track: "system", text: "3"),
                     MeetingQuestion(id: "d", at: 4, track: "system", text: "4")]
        asked[0].status = .answered; asked[1].status = .unanswered; asked[2].status = .answered; asked[3].status = .pending
        equal(MeetingQuestion.openFirst(asked).map(\.id), ["b", "d", "a", "c"], "сначала открытые, потом отвеченные")

        var settings = MeetingAssistSettings()
        let theirs = MeetingQuestion(id: "q", at: 1, track: "system", text: "Когда?")
        let mine = MeetingQuestion(id: "m", at: 1, track: "mic", text: "Когда?")
        check(!HintPolicy.wants(theirs, settings: settings, recording: true), "выключено по умолчанию")
        settings.hints = true
        check(HintPolicy.wants(theirs, settings: settings, recording: true))
        check(!HintPolicy.wants(mine, settings: settings, recording: true), "на свой вопрос подсказка не нужна")
        check(!HintPolicy.wants(theirs, settings: settings, recording: false), "только во время записи встречи")
    }

    // MARK: W26 — когда снимать
    do {
        equal(FrameDecision.decide(consent: false, textOnly: false, permission: true), .noConsent, "без согласия — никогда")
        equal(FrameDecision.decide(consent: true, textOnly: true, permission: true), .textOnly)
        equal(FrameDecision.decide(consent: true, textOnly: false, permission: false), .noPermission)
        equal(FrameDecision.decide(consent: true, textOnly: false, permission: true), .capture)
        equal(FrameDelta.fileName(at: 754.9), "001234.jpg")
        equal(FrameDelta.fileName(at: 3725), "010205.jpg")
    }

    // MARK: W26 — дельта кадра на синтетических картинках 64×36
    do {
        let cells = 64 * 36
        // «Слайд»: светлый фон и тёмные строки текста; второй слайд — строки в других местах.
        func slide(_ seed: Int) -> [UInt8] {
            (0..<cells).map { i in
                let row = i / 64
                return (row + seed) % 6 == 0 && (i % 64) > 6 && (i % 64) < 50 ? 40 : 235
            }
        }
        var rng = SystemRandomNumberGenerator()
        func noisy(_ base: [UInt8], amount: Int) -> [UInt8] {
            base.map { UInt8(max(0, min(255, Int($0) + Int.random(in: -amount...amount, using: &rng)))) }
        }
        // Окошко видео в углу слайда (10 × 8 ячеек ≈ 3,5 % кадра) — каждый раз новое.
        func withVideo(_ base: [UInt8]) -> [UInt8] {
            var copy = base
            for row in 0..<8 { for col in 54..<64 { copy[row * 64 + col] = UInt8.random(in: 0...255, using: &rng) } }
            return copy
        }
        let a = slide(0), b = slide(3)
        check(FrameDelta.difference(a, a) == 0)
        check(FrameDelta.difference(a, b) >= FrameDelta.changed, "смена слайда — заметная")
        check(FrameDelta.difference(a, noisy(a, amount: 10)) <= FrameDelta.stable, "шум сжатия — не смена")
        check(FrameDelta.difference(a, [1, 2, 3]) == 1, "разный размер — всё другое")

        /// Взгляд и решение разом; `text` — распознанный текст кадра.
        func look(_ delta: inout FrameDelta, _ frame: [UInt8], text: String = "") -> Bool {
            let verdict = delta.observe(frame)
            return delta.accept(verdict, text: text)
        }
        let one = "План на квартал выручка расходы команда сроки", two = "Риски проекта поставщики задержка бюджет резерв"

        var delta = FrameDelta()
        check(!look(&delta, a), "первый взгляд — ещё неизвестно, устоялся ли кадр")
        check(look(&delta, withVideo(a)), "слайд стоит, рядом идёт видео — сохраняем")
        check(!look(&delta, withVideo(noisy(a, amount: 8))), "тот же слайд — не сохраняем снова")
        check(!look(&delta, b), "новый слайд только появился — ждём, что устоится")
        check(look(&delta, withVideo(b)), "новый слайд устоялся — сохраняем")
        equal(delta.count, 2)

        // Видео на весь кадр (лица): меняется на каждом взгляде — ни одного кадра.
        var video = FrameDelta()
        var saved = 0
        for _ in 0..<20 where look(&video, (0..<cells).map { _ in UInt8.random(in: 0...255, using: &rng) }) { saved += 1 }
        equal(saved, 0, "видео лиц не снимается")

        var capped = FrameDelta()
        var total = 0
        for i in 0..<(FrameDelta.maxFrames * 2 + 10) {
            let frame = (i / 2) % 2 == 0 ? a : b  // слайды по очереди, каждый виден дважды подряд
            if look(&capped, frame, text: frame == a ? one : two) { total += 1 }
        }
        equal(total, FrameDelta.maxFrames, "не больше \(FrameDelta.maxFrames) кадров за встречу")

        // Слайды на одном шаблоне: сменилась только пара строк (≈ 5 % кадра).
        func template(_ line: Int) -> [UInt8] {
            (0..<cells).map { i in
                let row = i / 64, col = i % 64
                return row < 4 ? 60 : ((row == line || row == line + 1) && col > 2 ? 90 : 235)
            }
        }
        check(FrameDelta.difference(template(10), template(20)) < 0.15, "прежний порог такую смену пропускал")
        var same = FrameDelta()
        _ = look(&same, template(10), text: one); check(look(&same, template(10), text: one))
        _ = look(&same, template(20), text: two)
        check(look(&same, template(20), text: two), "слайд на том же шаблоне — новый")
        _ = look(&same, template(30), text: two)
        check(!look(&same, template(30), text: two), "картинка чуть сдвинулась, текст тот же — не слайд")

        // Большое видео сбоку (четверть кадра) не мешает ни устояться, ни заметить новый слайд.
        func wideVideo(_ base: [UInt8]) -> [UInt8] {
            base.enumerated().map { $0.offset % 64 >= 48 ? UInt8.random(in: 0...255, using: &rng) : $0.element }
        }
        var beside = FrameDelta()
        for _ in 0..<8 { _ = look(&beside, wideVideo(a), text: one) }
        equal(beside.count, 1, "слайд рядом с крупным видео снят один раз")
        _ = look(&beside, wideVideo(b), text: two)
        check(look(&beside, wideVideo(b), text: two), "и следующий тоже")
        for _ in 0..<20 where look(&beside, wideVideo(b), text: two) { check(false, "видео рядом новых кадров не даёт") }

        // Одни лица: шевелятся по очереди и замирают. Подписи те же — снимки не копятся.
        var faces = FrameDelta()
        var face = [UInt8](repeating: 200, count: cells)
        var shots = 0
        for _ in 0..<200 {
            for block in 0..<8 where Int.random(in: 0..<5, using: &rng) == 0 {
                for i in block * 200..<(block + 1) * 200 { face[i] = UInt8.random(in: 0...255, using: &rng) }
            }
            if look(&faces, face, text: "Иван Петров Анна Ли 12:3\(shots)") { shots += 1 }
        }
        check(shots <= 8, "лица без слайдов не копятся: \(shots) за 10 минут")

        check(!FrameDelta.textChanged(from: one, to: one + " 14:05"), "часы — не смена")
        check(!FrameDelta.textChanged(from: "Иван Петров", to: "Анна Ли"), "сменился говорящий — не слайд")
        check(FrameDelta.textChanged(from: one, to: two)); check(FrameDelta.textChanged(from: "", to: one))

        // Слайды-картинки без текста листают быстро: снят каждый.
        var pictures = FrameDelta()
        var taken = 0
        for tone in [20, 120, 220, 70, 170, 250] as [UInt8] {
            for _ in 0..<3 where look(&pictures, [UInt8](repeating: tone, count: cells)) { taken += 1 }
        }
        equal(taken, 6, "картинки без текста не пропускаются")

        // Размер кадра сменился — не падаем, ждём второго взгляда.
        var resized = FrameDelta()
        _ = look(&resized, a); check(look(&resized, a))
        check(!look(&resized, [UInt8](repeating: 9, count: 100)))
        check(look(&resized, [UInt8](repeating: 9, count: 100)), "другой размер — новый кадр")
        check(!look(&resized, []), "пустой кадр не сохраняем")
    }

    // MARK: W26 — какое окно снимать: чужое окно хуже пропуска
    do {
        typealias App = CallWindow.App
        typealias Window = CallWindow.Window
        let telemost = App(name: "Телемост", kind: .meeting, input: true, output: true)
        let muted = App(name: "Телемост", kind: .meeting, input: false, output: true)
        let telegram = App(name: "Telegram", kind: .messenger, input: true, output: false)
        let chrome = App(name: "Google Chrome", kind: .browser, input: true, output: true)
        equal(CallWindow.app([], current: nil), nil, "звонка нет")
        equal(CallWindow.app([chrome, telegram, telemost], current: nil), telemost, "приложение встреч важнее")
        equal(CallWindow.app([telegram, muted], current: "Телемост"), muted, "без звука и с голосовым в мессенджере — всё тот же звонок")
        equal(CallWindow.app([muted], current: nil), muted, "вошли в звонок с выключенным микрофоном")
        equal(CallWindow.app([App(name: "Google Chrome", kind: .browser, input: false, output: true)], current: nil), nil,
              "музыка в браузере — не звонок")
        equal(CallWindow.app([App(name: "Zoom", kind: .meeting, input: true, output: true), muted], current: "Телемост")?.name, "Zoom",
              "следующий звонок в другом приложении")

        let call = Window(id: 1, app: "Телемост", title: "Встреча", area: 1_000_000, onScreen: false)
        let mini = Window(id: 2, app: "Телемост", title: "", area: 90_000, onScreen: true)
        let chat = Window(id: 3, app: "Telegram", title: "Telegram", area: 2_000_000, onScreen: true)
        equal(CallWindow.pick([chat], app: telemost, remembered: nil), nil, "окна звонка нет — чужое не берём")
        equal(CallWindow.pick([chat, call], app: telemost, remembered: nil), call, "звонок на другом рабочем столе")
        equal(CallWindow.pick([mini, call, chat], app: telemost, remembered: 1), call, "не маленькое окошко, а сам звонок")
        equal(CallWindow.pick([chat], app: telegram, remembered: nil), nil, "только микрофон — это голосовое, а не звонок")
        equal(CallWindow.pick([chat], app: telegram, remembered: 3), nil, "и запомненная — тоже")
        let tgCall = App(name: "Telegram", kind: .messenger, input: true, output: true)
        equal(CallWindow.pick([chat], app: tgCall, remembered: nil), chat, "звонок в самом мессенджере — снимаем его окно")
        check(CallWindow.showsChats(chat, app: tgCall), "и предупреждаем о переписке")
        let group = Window(id: 9, app: "Telegram", title: "Команда", area: 400_000, onScreen: true)
        equal(CallWindow.pick([chat, group], app: tgCall, remembered: 3), group, "окно звонка новее главного")
        equal(CallWindow.pick([call, mini], app: tgCall, remembered: nil), nil, "чужие окна и тут ни при чём")
        equal(CallWindow.app([tgCall, muted], current: nil), muted, "звучит Телемост — мессенджер не снимаем")
        equal(CallWindow.app([tgCall, telemost], current: "Telegram"), tgCall, "звонок в мессенджере уже шёл")
        equal(CallWindow.app([tgCall, chrome], current: nil), chrome, "микрофон и у браузера — мессенджер не снимаем")
        equal(CallWindow.app([tgCall], current: nil), tgCall)
        var hidden = call; hidden.title = ""
        equal(CallWindow.pick([hidden], app: telemost, remembered: nil), nil, "невидимое окно без заголовка — служебное")

        let slack = App(name: "Slack", kind: .messenger, input: true, output: true)
        let huddle = Window(id: 4, app: "Slack", title: "Huddle: #general", area: 500_000, onScreen: true)
        let slackMain = Window(id: 5, app: "Slack", title: "general (Channel) - Acme - Slack", area: 2_000_000, onScreen: true)
        equal(CallWindow.pick([slackMain, huddle], app: slack, remembered: nil), huddle)
        var away = huddle; away.onScreen = false
        let small = Window(id: 8, app: "Slack", title: "Huddle: #general", area: 90_000, onScreen: true)
        equal(CallWindow.pick([slackMain, away, small], app: slack, remembered: 4), away, "не маленькое окошко, а сам хадл")
        var chatAway = chat; chatAway.onScreen = false
        equal(CallWindow.pick([chatAway, group], app: tgCall, remembered: 3), group, "запомненная переписка окно звонка не вытесняет")
        check(!CallWindow.showsChats(huddle, app: slack), "окно хадла — без предупреждения")

        var tab = Window(id: 6, app: "Google Chrome", title: "Meet – abc-defg-hij", area: 1_000_000, onScreen: true)
        equal(CallWindow.pick([tab], app: chrome, remembered: nil), tab, "вкладка звонка открыта")
        tab.title = "Почта"
        equal(CallWindow.pick([tab], app: chrome, remembered: 6), nil, "перешли на другую вкладку — не снимаем")

        // Почему не снимается: во время записи и на странице встречи.
        equal(CallWindow.missing(nil), .noCall)
        equal(CallWindow.missing(chrome), .tab(app: "Google Chrome"))
        equal(CallWindow.missing(telegram), .messenger(app: "Telegram"))
        equal(CallWindow.missing(telemost), .window(app: "Телемост"))
        equal(SlidesMissed(tally: [.noCall: 500], interval: 3), nil, "офлайн-встреча — слайдов не ждали")
        equal(SlidesMissed(tally: [.tab(app: "Safari"): 19], interval: 3), nil, "меньше минуты — не пропажа")
        let note = SlidesMissed(tally: [.noCall: 90, .tab(app: "Safari"): 40, .window(app: "Zoom"): 21], interval: 3)
        equal(note, SlidesMissed(reason: .tab(app: "Safari"), seconds: 120))
        for reason in [CallWindow.Missing.tab(app: "Safari"), .messenger(app: "Telegram"), .chats(app: "Telegram"), .window(app: "Zoom")] {
            let value = SlidesMissed(reason: reason, seconds: 90)
            equal(SlidesMissed(manifest: [SlidesMissed.manifestKey: value.manifestValue]), value, "манифест читается обратно")
        }
        equal(SlidesMissed(manifest: nil), nil); equal(SlidesMissed(manifest: [SlidesMissed.manifestKey: ["reason": "tab"]]), nil)

        check(!CallWindow.isCall("Zoom Workplace", kind: .meeting)); check(CallWindow.isCall("Zoom Meeting", kind: .meeting))
        check(!CallWindow.isCall("Chat | Acme | Microsoft Teams", kind: .meeting))
        check(CallWindow.isCall("Weekly sync | Microsoft Teams", kind: .meeting))
    }
}

/// П10, низкий: кадр, снятый до пометки «чувствительная», не появляется в папке после неё.
func runFrameRaceTests() {
    let fm = FileManager.default
    func meeting() -> URL {
        let dir = fm.temporaryDirectory.appendingPathComponent("mostik-frame-race-\(UUID().uuidString)")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        MeetingFolder.update(dir, ["title": "Синк"])
        return dir
    }
    func frameURL(_ folder: URL) -> URL {
        folder.appendingPathComponent(FrameDelta.folderName, isDirectory: true).appendingPathComponent(FrameDelta.fileName(at: 90))
    }
    func jpeg(_ url: URL) -> Bool {
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return fm.createFile(atPath: url.path, contents: Data([0xFF, 0xD8]))
    }
    // Обычная встреча: кадр и текст на месте.
    do {
        let folder = meeting(); defer { try? fm.removeItem(at: folder) }
        let url = frameURL(folder)
        check(FrameStore.save(to: url, write: jpeg, ocr: { _ in "слайд" }))
        check(fm.fileExists(atPath: url.path)); check(fm.fileExists(atPath: ImageOCR_sidecar(url).path))
    }
    // «Только на этом Mac»: кадр тоже сохраняется — дальше Mac его не пускает движок.
    do {
        let folder = meeting(); defer { try? fm.removeItem(at: folder) }
        MeetingFolder.setSensitive(folder, true)
        let url = frameURL(folder)
        check(FrameStore.save(to: url, write: jpeg, ocr: { _ in "зарплаты" }), "кадр помеченной встречи пишется")
        check(fm.fileExists(atPath: ImageOCR_sidecar(url).path), "и текст кадра рядом")
        equal(FrameDecision.decide(consent: true, textOnly: false, permission: true), .capture,
              "пометка снимок не запрещает — только согласие, «только текст» и разрешение")
    }
    // Запись не удалась — текст не пишем.
    do {
        let folder = meeting(); defer { try? fm.removeItem(at: folder) }
        let url = frameURL(folder)
        check(!FrameStore.save(to: url, write: { _ in false }, ocr: { _ in "слайд" }))
        check(!fm.fileExists(atPath: ImageOCR_sidecar(url).path))
    }
}

private func ImageOCR_sidecar(_ url: URL) -> URL { FrameStore.sidecar(for: url) }

/// Лента слайдов на странице встречи: время из имени кадра, порядок и слайд под звуком.
func runMeetingSlidesTests() {
    for at in [0.0, 59, 90, 755, 3600, 36_000, 360_005] {
        equal(MeetingSlides.seconds(fileName: FrameDelta.fileName(at: at)), at, "имя кадра читается обратно в секунды")
    }
    for name in ["000130.jpg.ocr.txt", "000130.png", "cover.jpg", "0130.jpg", "006100.jpg", "000099.jpg", "-00130.jpg", ".jpg"] {
        equal(MeetingSlides.seconds(fileName: name), nil, "не кадр: \(name)")
    }
    let fm = FileManager.default
    let folder = fm.temporaryDirectory.appendingPathComponent("mostik-slides-\(UUID().uuidString)", isDirectory: true)
    defer { try? fm.removeItem(at: folder) }
    equal(MeetingSlides.load(folder: folder), [], "папки слайдов нет — пусто")
    let frames = folder.appendingPathComponent(FrameDelta.folderName, isDirectory: true)
    try? fm.createDirectory(at: frames, withIntermediateDirectories: true)
    for name in ["010000.jpg", "000130.jpg", "000130.jpg.ocr.txt", "001235.jpg", ".DS_Store"] {
        fm.createFile(atPath: frames.appendingPathComponent(name).path, contents: Data("x".utf8))
    }
    let slides = MeetingSlides.load(folder: folder)
    equal(slides.map(\.at), [90, 755, 3600], "только картинки, по времени")
    equal(MeetingSlides.index(at: 10, in: slides), nil, "до первого слайда")
    equal(MeetingSlides.index(at: 90, in: slides), 0)
    equal(MeetingSlides.index(at: 3599, in: slides), 1, "слайд держится до следующего")
    equal(MeetingSlides.index(at: 9999, in: slides), 2)
    equal(MeetingSlides.files(slides[0]).map(\.lastPathComponent), ["000130.jpg.ocr.txt", "000130.jpg"], "текст уходит с картинкой")
    equal(MeetingSlides.files(slides[1]).count, 1, "текста нет — только картинка")
    equal(MeetingSlides.neighbour(of: slides[0].url, in: slides), slides[1], "после удаления — следующий")
    equal(MeetingSlides.neighbour(of: slides[2].url, in: slides), slides[1], "у последнего — предыдущий")
    equal(MeetingSlides.neighbour(of: slides[0].url, in: [slides[0]]), nil)
}
