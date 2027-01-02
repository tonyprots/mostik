import Foundation
import MostikCore

/// Чужое событие календаря: после одного звонка начинается другой, пока в календаре ещё идёт прошлое
/// событие. Все примеры выдуманные.
func runCalendarCorrectionTests() {
    let base = Date(timeIntervalSince1970: 1_766_400_000)
    func at(_ minutes: Double) -> Date { base.addingTimeInterval(minutes * 60) }
    let planning = CalendarEvent(id: "p", title: "Планирование Гамма", start: at(-40), end: at(20),
                                 attendees: ["Я", "Ада Условная"], link: "https://telemost.yandex.ru/j/11111111111")
    let bare = CalendarEvent(id: "n", title: "Разговор без ссылки", start: at(-40), end: at(20), attendees: ["Я", "Ян Пример"])

    // Защита: код звонка известен и другой того же сервиса — событие не выбирается ни по времени, ни по названию.
    do {
        let other = CalendarMatch.Call(urls: ["https://telemost.yandex.ru/j/22222222222"])
        let report = CalendarMatch.report([planning], at: at(0), call: other)
        check(report.found == nil, "чужой номер Телемоста — событие не этой встречи")
        equal(report.excluded.map(\.id), ["p"], "отброшенное событие — для журнала")
        check(report.logLine?.contains("skipped") == true, "строка журнала по-английски")
        check(report.logLine?.contains("Гамма") == false, "без названия события в журнале")
        let byTitle = CalendarMatch.choose([planning], at: at(0),
                                           call: .init(urls: other.urls, titles: ["Планирование Гамма"]))
        check(byTitle == nil, "и по названию тоже")
        check(CalendarMatch.conflicts(planning, callIDs: CalendarMatch.callIDs(other)))
    }
    // Событие без ссылки — по времени, как раньше.
    do {
        let pick = CalendarMatch.choose([bare], at: at(0), call: .init(urls: ["https://telemost.yandex.ru/j/22222222222"]))
        equal(pick?.event.id, "n"); equal(pick?.method, .time, "без кода в событии — прежнее время")
        let other = CalendarMatch.choose([planning, bare], at: at(0),
                                         call: .init(urls: ["https://telemost.yandex.ru/j/22222222222"]))
        equal(other?.event.id, "n", "чужое отброшено — остаётся событие без ссылки")
    }
    // Код другого сервиса в событии — не конфликт: событие в Телемосте, а звонок в Zoom.
    do {
        let pick = CalendarMatch.choose([planning], at: at(0), call: .init(urls: ["https://zoom.us/j/91234567890"]))
        equal(pick?.event.id, "p"); equal(pick?.method, .time, "другой сервис — событие остаётся")
    }
    // Встречи подряд: на следующую зашли за две минуты до начала — берём её, а не ту, что заканчивается.
    do {
        let first = CalendarEvent(id: "1", title: "Первая", start: at(-28), end: at(2), attendees: ["Я", "Ада Условная"])
        let second = CalendarEvent(id: "2", title: "Вторая", start: at(2), end: at(32), attendees: ["Я", "Ян Пример"])
        let pick = CalendarMatch.choose([first, second], at: at(0), call: .init())
        equal(pick?.event.id, "2", "следующая встреча"); equal(pick?.event.rivals, 0, "подряд — не спор")
        equal(CalendarMatch.choose([first, second], at: at(-10), call: .init())?.event.id, "1", "до конца ещё 12 минут")
        equal(CalendarMatch.choose([first], at: at(0), call: .init())?.event.id, "1", "следующей нет")
    }
    // Две встречи в одно время: выбор по времени неоднозначный, и это видно движку в манифесте.
    do {
        let twin = CalendarEvent(id: "t", title: "Ещё один разговор", start: at(-5), end: at(25), attendees: ["Я", "Зоя Тестова"])
        let pick = CalendarMatch.choose([bare, twin], at: at(0), call: .init())
        equal(pick?.event.rivals, 1)
        equal(pick.flatMap { CalendarRematch.calendarValue($0.event, match: $0.method)["rivals"] as? Int }, 1)
        check(CalendarRematch.calendarValue(bare, match: .time)["rivals"] == nil, "одна — поля нет")
        check(CalendarRematch.calendarValue(bare, match: .callID, replacing: true)["rivals"] is NSNull, "новое событие стирает прежнее число")
    }
    // Личная комната на нескольких событиях: тот же номер — это совпадение, а не конфликт.
    do {
        let room = "https://telemost.yandex.ru/j/11111111111"
        let pick = CalendarMatch.choose([planning], at: at(0), call: .init(urls: [room]))
        equal(pick?.event.id, "p"); equal(pick?.method, .callID)
        check(!CalendarMatch.conflicts(planning, callIDs: CalendarMatch.callIDs(.init(urls: [room]))))
    }
    // Ничего о звонке не известно — конфликтов нет, 95 % встреч идут прежним путём.
    do {
        let pick = CalendarMatch.choose([planning], at: at(0), call: .init())
        equal(pick?.method, .time)
        check(!CalendarMatch.conflicts(planning, callIDs: []))
    }
    // Голое слово вида «one-time-fee» в описании — не код Meet для защиты.
    do {
        let notes = CalendarEvent(id: "f", title: "Бюджет", start: at(-10), end: at(30), attendees: ["Я"],
                                  notes: "обсудить one-time-fee")
        let pick = CalendarMatch.choose([notes], at: at(0), call: .init(titles: ["Meet - xyz-abcd-efg"]))
        equal(pick?.event.id, "f", "слово в описании не выдаёт себя за чужой звонок")
        let meetEvent = CalendarEvent(id: "m", title: "Синк", start: at(-10), end: at(30), attendees: ["Я"],
                                      link: "https://meet.google.com/abc-defg-hij")
        check(CalendarMatch.choose([meetEvent], at: at(0), call: .init(titles: ["Meet - xyz-abcd-efg"])) == nil,
              "другой код Meet в ссылке события — конфликт")
    }

    // Повтор: код Meet появился позже и противоречит событию, выбранному по времени.
    do {
        let sync = CalendarEvent(id: "s", title: "Синк Дельта", start: at(-30), end: at(30), attendees: ["Я", "Зоя Тестова"],
                                 link: "https://meet.google.com/abc-defg-hij")
        let lobby = CalendarMatch.choose([sync], at: at(0), call: .init(titles: ["Meet"]))
        equal(lobby?.method, .time, "в лобби кода ещё нет — по времени")
        let late = CalendarMatch.Call(titles: ["Meet - xyz-abcd-efg"])
        let ids = CalendarMatch.callIDs(late)
        let desired = CalendarRepeat.decide(CalendarMatch.choose([sync], at: at(0), call: late), callIDs: [],
                                            priors: [], currentID: "x", started: at(0))
        let next = CalendarRematch.next(current: .attached(sync, .time), desired: desired, callIDs: ids)
        equal(next, .none, "код противоречит — событие снимается")
        let patch = CalendarRematch.patch(from: .attached(sync, .time), to: next, titleSource: "calendar")
        check(patch?["calendar"] is NSNull, "календарь — null")
        equal((patch?["attendees"] as? [Any])?.count, 0, "участники события уходят")
        equal((patch?["agenda"] as? [Any])?.count, 0, "повестка события уходит")
        check(patch?["title"] is NSNull, "название из календаря — к умолчанию")
        equal(patch?["title_source"] as? String, "default")
        equal(patch?["calendar_detached"] as? Bool, true)
        // Название, введённое человеком или взятое из сводки, не трогаем.
        let manual = CalendarRematch.patch(from: .attached(sync, .time), to: .none, titleSource: "manual")
        check(manual?["title"] == nil && manual?["title_source"] == nil, "ручное название остаётся")
        let summary = CalendarRematch.patch(from: .attached(sync, .title), to: .none, titleSource: "summary")
        check(summary?["title"] == nil, "название из сводки остаётся")
        // Код совпал с другим событием — замена, а не пустота.
        let right = CalendarEvent(id: "r", title: "Нужная", start: at(-5), end: at(25), attendees: ["Я", "Ян Пример"],
                                  link: "https://meet.google.com/xyz-abcd-efg")
        let found = CalendarMatch.choose([sync, right], at: at(0), call: late)
        equal(found?.event.id, "r"); equal(found?.method, .callID)
        let replaced = CalendarRematch.next(current: .attached(sync, .time),
                                            desired: CalendarRepeat.decide(found, callIDs: [], priors: [], currentID: "x", started: at(0)),
                                            callIDs: ids)
        equal(replaced, .attached(right, .callID))
        let swap = CalendarRematch.patch(from: .attached(sync, .time), to: replaced, titleSource: "calendar")
        equal((swap?["calendar"] as? [String: Any])?["event_id"] as? String, "r")
        equal(swap?["title"] as? String, "Нужная")
        // Без противоречия по-прежнему только улучшение: время → время другого события не меняет.
        let calm = CalendarRematch.next(current: .attached(sync, .time), desired: .attached(right, .time), callIDs: [])
        equal(calm, .attached(sync, .time), "без кода звонка выбор по времени не прыгает")
        let upgrade = CalendarRematch.next(current: .attached(sync, .time), desired: .attached(sync, .title), callIDs: [])
        equal(upgrade, .attached(sync, .title))
        equal(CalendarRematch.patch(from: .attached(sync, .time), to: upgrade, titleSource: "calendar")?["calendar"] as? [String: String],
              ["match": "title"], "то же событие — меняется только способ")
        // Найденное по коду и выбранное человеком не снимаются.
        equal(CalendarRematch.next(current: .attached(sync, .manual), desired: .none, callIDs: ids), .attached(sync, .manual))
        equal(CalendarRematch.next(current: .attached(right, .callID), desired: .none, callIDs: ids), .attached(right, .callID))
        check(!CalendarRematch.due(elapsed: 10, lastProbe: nil, current: .manual), "выбрал человек — повторов нет")
        check(CalendarRematch.due(elapsed: 10, lastProbe: nil, current: nil), "после снятия — смотрим дальше")
    }

    // Уже записанная встреча: только по времени + прежняя запись того же события → вопрос.
    do {
        let prior = CalendarRepeat.Prior(id: "2026-12-22-091000", eventID: "p", eventStart: planning.start,
                                         started: at(-35), stopped: true, callIDs: ["telemost:11111111111"])
        let found = (event: planning, method: CalendarMatch.Method.time)
        equal(CalendarRepeat.decide(found, callIDs: [], priors: [prior], currentID: "now", started: at(0)),
              .suggested(planning), "код неизвестен — спрашиваем")
        equal(CalendarRepeat.decide(found, callIDs: ["telemost:33333333333"], priors: [prior], currentID: "now", started: at(0)),
              .suggested(planning), "другой код — спрашиваем")
        equal(CalendarRepeat.decide(found, callIDs: ["telemost:11111111111"], priors: [prior], currentID: "now", started: at(0)),
              .attached(planning, .time), "тот же звонок — как раньше")
        equal(CalendarRepeat.decide(found, callIDs: [], priors: [], currentID: "now", started: at(0)),
              .attached(planning, .time), "первая запись события — как раньше")
        var running = prior; running.stopped = false
        equal(CalendarRepeat.decide(found, callIDs: [], priors: [running], currentID: "now", started: at(0)),
              .attached(planning, .time), "прежняя ещё пишется — не повтор")
        var otherDay = prior; otherDay.eventStart = planning.start.addingTimeInterval(-86_400)
        equal(CalendarRepeat.decide(found, callIDs: [], priors: [otherDay], currentID: "now", started: at(0)),
              .attached(planning, .time), "повторяющееся событие вчера — другая встреча")
        equal(CalendarRepeat.decide((planning, .callID), callIDs: [], priors: [prior], currentID: "now", started: at(0)),
              .attached(planning, .callID), "по коду — всегда ставим")
        // Вопрос: ничего от события не пишется, кроме самого вопроса; «Да» ставит событие как ручное.
        let ask = CalendarRematch.patch(from: .none, to: .suggested(planning), titleSource: "default")
        check(ask?["title"] == nil && ask?["attendees"] == nil && ask?["calendar"] == nil, "вопрос не ставит событие")
        let manifest: [String: Any] = ["title_source": "default", "calendar_suggestion": CalendarRematch.suggestionValue(planning)]
        equal(CalendarRematch.suggestedEvent(manifest)?.id, "p")
        let yes = CalendarRematch.acceptPatch(manifest)
        equal((yes?["calendar"] as? [String: Any])?["match"] as? String, "manual")
        equal(yes?["title"] as? String, "Планирование Гамма")
        equal((yes?["attendees"] as? [[String: Any]])?.first?["name"] as? String, "Я")
        check(yes?["calendar_suggestion"] is NSNull, "вопрос снят")
        // Позже код совпал с прежней записью — тот же звонок, вопрос сменяется событием.
        let confirmed = CalendarRematch.next(current: .suggested(planning),
                                             desired: CalendarRepeat.decide(found, callIDs: ["telemost:11111111111"], priors: [prior],
                                                                            currentID: "now", started: at(0)),
                                             callIDs: [])
        equal(confirmed, .attached(planning, .time))
        check(CalendarRematch.patch(from: .suggested(planning), to: confirmed, titleSource: "default")?["calendar_suggestion"] is NSNull)
    }

    // Код звонка увидели и событие сняли, потом вкладка звонка ушла из фокуса: опрос без кода не возвращает
    // чужое событие по времени — коды копятся (`known`).
    do {
        let foreign = CalendarEvent(id: "a", title: "Чужой синк", start: at(-30), end: at(30), attendees: ["Я", "Зоя Тестова"],
                                    link: "https://meet.google.com/abc-defg-hij")
        let start = CalendarRepeat.select([foreign], at: at(0), call: .init(titles: ["Meet"]), priors: [], currentID: "x",
                                          started: at(0))
        equal(start.state, .attached(foreign, .time), "в лобби кода нет — по времени")
        let withCode = CalendarMatch.Call(titles: ["Meet - xyz-abcd-efg"])
        var known = CalendarMatch.callIDs(withCode)
        let probe = CalendarRepeat.select([foreign], at: at(0), call: withCode, known: known, priors: [], currentID: "x",
                                          started: at(0))
        let detached = CalendarRematch.next(current: start.state, desired: probe.state, callIDs: known)
        equal(detached, .none, "код противоречит — снято")
        let document = CalendarMatch.Call(titles: ["Документ — Google Docs"])
        known.formUnion(CalendarMatch.callIDs(document))
        let later = CalendarRepeat.select([foreign], at: at(0), call: document, known: known, priors: [], currentID: "x",
                                          started: at(0))
        equal(CalendarRematch.next(current: detached, desired: later.state, callIDs: known), .none,
              "опрос без кода — чужое событие не возвращается")
        equal(later.report.excluded.map(\.id), ["a"], "отброшено по накопленному коду")
        // Без известных кодов всё как раньше.
        equal(CalendarRepeat.select([foreign], at: at(0), call: document, priors: [], currentID: "x", started: at(0)).state,
              .attached(foreign, .time))
    }

    // Уже записанное событие выиграло по времени, а рядом есть другое, ещё не записанное: встреча подряд
    // без кода звонка получает своё событие, вопроса нет.
    do {
        let first = CalendarEvent(id: "a", title: "Первая", start: at(-40), end: at(20), attendees: ["Я", "Ада Условная"])
        let second = CalendarEvent(id: "b", title: "Вторая", start: at(1), end: at(46), attendees: ["Я", "Ян Пример"])
        let prior = CalendarRepeat.Prior(id: "2026-12-22-092000", eventID: "a", eventStart: first.start, started: at(-40),
                                         stopped: true)
        let pick = CalendarRepeat.select([first, second], at: at(0), call: .init(), priors: [prior], currentID: "now",
                                         started: at(0))
        equal(pick.state, .attached(second, .time), "следующее, ещё не записанное событие")
        equal(CalendarRepeat.select([first], at: at(0), call: .init(), priors: [prior], currentID: "now", started: at(0)).state,
              .suggested(first), "других нет — вопрос «Это …?»")
        // Вторая начинается через минуту и пересекается с первой: выбор по времени помечен спорным.
        var disputed = first; disputed.rivals = 1
        var both = prior; both.id = "2026-12-22-095900"; both.eventID = "b"; both.eventStart = second.start; both.started = at(-1)
        equal(CalendarRepeat.select([first, second], at: at(0), call: .init(), priors: [prior, both], currentID: "now",
                                    started: at(0)).state,
              .suggested(disputed), "записаны оба — вопрос про выигравшее по времени")
        equal(CalendarRepeat.select([first, second], at: at(0), call: .init(), priors: [], currentID: "now", started: at(0)).state,
              .attached(disputed, .time), "без прежних записей — как раньше, идущее событие")
    }

    // Продолжение записи: решённое в манифесте событие при остановке заново не подбирается.
    do {
        check(!CalendarRepeat.continuationSettled(nil))
        check(!CalendarRepeat.continuationSettled(["title": "Встреча"]), "без события — подбор при остановке, как раньше")
        check(CalendarRepeat.continuationSettled(["calendar": CalendarRematch.calendarValue(planning, match: .time)]))
        check(CalendarRepeat.continuationSettled(["calendar_detached": true]))
        check(CalendarRepeat.continuationSettled(["calendar_suggestion": CalendarRematch.suggestionValue(planning)]))
    }

    // Корпоративный Телемост с дефисом в хосте: код распознаётся, защита от чужого события работает.
    do {
        equal(CalendarMatch.ids(in: "https://telemost.corp-example.ru/j/12345678901"),
              [CalendarMatch.CallID(.telemost, "12345678901")])
        let corp = CalendarEvent(id: "c", title: "Корп", start: at(-30), end: at(30), attendees: ["Я", "Ада Условная"],
                                 link: "https://telemost.corp-example.ru/j/12345678901")
        check(CalendarMatch.choose([corp], at: at(0), call: .init(urls: ["https://telemost.corp-example.ru/j/99999999999"])) == nil,
              "другой номер корпоративного Телемоста — конфликт")
        equal(CalendarMatch.choose([corp], at: at(0), call: .init(urls: ["https://telemost.corp-example.ru/j/12345678901"]))?.method,
              .callID)
    }

    // Прежние записи из архива: читаются только папки за последние часы.
    do {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mostik-repeat-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let started = MeetingFolder.folderDate("2026-12-22-100000")!
        for (name, status) in [("2026-12-22-091000", "complete"), ("2026-12-20-091000", "complete"), ("2026-12-22-100000", "recording")] {
            let folder = root.appendingPathComponent(name, isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            MeetingFolder.update(folder, ["calendar": CalendarRematch.calendarValue(planning, match: .time),
                                          "recording": ["status": status], "call_ids": ["telemost:1"]])
        }
        let priors = CalendarRepeat.priors(root: root, currentID: "2026-12-22-100000", started: started)
        equal(priors.map(\.id), ["2026-12-22-091000"], "позавчерашняя и текущая не читаются")
        equal(priors.first?.callIDs, ["telemost:1"])
        equal(priors.first?.stopped, true)
    }

    // Название, введённое человеком: календарь его не меняет.
    do {
        check(MeetingTitleSource.isManual("manual") && MeetingTitleSource.isManual("user"))
        check(!MeetingTitleSource.calendarMayWrite("manual"), "ручное название календарь не перебивает")
        check(MeetingTitleSource.calendarMayWrite("calendar") && MeetingTitleSource.calendarMayWrite(nil))
        let replace = CalendarRematch.patch(found: planning, method: .callID, sameEvent: false, titleSource: "manual")
        check(replace["title"] == nil && replace["title_source"] == nil, "замена события не трогает ручное название")
        let rename = MeetingTitleSource.renamePatch("  Разбор\nрелиза  ")
        equal(rename?["title"] as? String, "Разбор релиза")
        equal(rename?["title_source"] as? String, "manual")
        check(MeetingTitleSource.renamePatch("   ") == nil, "пустое название не пишем")
    }

    // Слияние с w5-data: правки календаря и названия (`writeCalendarPatch`) идут журналом патчей,
    // manifest.json пишет только движок; чтение сразу видит правки поверх файла.
    do {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("mostik-calendar-outbox-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        MeetingFolder.update(folder, ["calendar": CalendarRematch.calendarValue(planning, match: .time),
                                      "title": planning.title, "title_source": "calendar", "call_ids": ["telemost:1"]])
        MeetingFolder.update(folder, MeetingTitleSource.renamePatch("Разбор релиза")!)
        let source = MeetingFolder.readManifest(folder)?["title_source"] as? String
        MeetingFolder.update(folder, CalendarRematch.detachPatch(titleSource: source))
        check(!FileManager.default.fileExists(atPath: MeetingFolder.manifestURL(folder).path), "приложение само manifest.json не пишет")
        equal(ManifestOutbox.entries(folder).count, 3, "три правки — три строки журнала по порядку")
        let view = MeetingFolder.readManifest(folder)
        equal(view?["title"] as? String, "Разбор релиза", "ручное название пережило снятие события")
        equal(view?["title_source"] as? String, "manual")
        check(view?["calendar"] is NSNull, "событие снято")
        equal(view?["calendar_detached"] as? Bool, true)
        equal(view?["call_ids"] as? [String], ["telemost:1"], "коды звонка остаются")
    }
}
