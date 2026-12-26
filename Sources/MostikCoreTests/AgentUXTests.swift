import Foundation
import MostikCore

/// Поле «Спросить», лента предложений и тихие подсказки (G3+, решения Антона 2026-12-21).
func runAgentUXTests() {
    // Вопрос: облако — только по двум отметкам, иначе локальная модель, иначе поиск.
    var settings = MostikSettings()
    equal(AskPolicy.route(settings, localModel: false), .searchOnly, "без модели — только поиск")
    equal(AskPolicy.route(settings, localModel: true), .local, "локальная модель — по умолчанию")
    settings.meetingBackend = .claude
    settings.grantMeetingAI()
    check(MeetingCloudPolicy.cloudAllowed(settings), "облачное согласие встреч дано")
    equal(AskPolicy.route(settings, localModel: true), .local, "согласие на сводку не включает облачный ответ")
    settings.agentContext.askCloud = true
    equal(AskPolicy.route(settings, localModel: false), .cloud(.claude), "обе отметки — облако")
    equal(AskPolicy.route(settings, localModel: true, sensitive: true), .local, "встреча «Только на этом Mac» — локально")
    equal(AskPolicy.route(settings, localModel: false, sensitive: true), .searchOnly, "и без модели — только поиск")
    var revoked = settings
    revoked.meetingAICloudConsent = false
    equal(AskPolicy.route(revoked, localModel: false), .searchOnly, "без облачного согласия askCloud не действует")
    var local = settings
    local.meetingBackend = .mlx
    equal(AskPolicy.route(local, localModel: true), .local, "выбрана локальная модель встреч — облака нет")
    equal(AskPolicy.fields(.cloud(.claude))["cloud_ask"], .bool(true), "облачный маршрут помечен для движка")
    equal(AskPolicy.fields(.cloud(.claude))["consent"], .bool(true))
    equal(AskPolicy.fields(.local)["backend"], .string("mlx"))
    check(AskPolicy.fields(.local)["cloud_ask"] == nil && AskPolicy.fields(.searchOnly)["consent"] == nil,
          "локальный и поиск — без облачных отметок")
    check(AskPolicy.caption(.cloud(.claude)).contains("Только на этом Mac"), "подпись облака честно говорит, что уходит")

    // Настройки: умолчания и старый файл без новых ключей.
    let defaults = AgentContextSettings()
    check(!defaults.proposals, "предложения агента по умолчанию выключены")
    check(defaults.hints && !defaults.askCloud, "подсказки включены, облачный ответ выключен")
    if let old = try? JSONDecoder().decode(AgentContextSettings.self, from: Data(#"{"workStart":10}"#.utf8)) {
        check(!old.proposals && old.hints && !old.askCloud && old.workStart == 10, "старый файл — новые умолчания")
    } else { check(false, "старый agentContext не читается") }
    if let data = try? JSONEncoder().encode(settings.agentContext),
       let back = try? JSONDecoder().decode(AgentContextSettings.self, from: data) {
        check(back.askCloud, "askCloud сохраняется")
    }

    // Подсказки: выключатель, рабочие часы, выходные.
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Moscow")!
    func at(_ day: Int, _ hour: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }
    var hints = AgentContextSettings()
    check(QuietHintPolicy.allowed(hints, now: at(21, 10), calendar: calendar), "понедельник, 10:00 — можно")
    check(!QuietHintPolicy.allowed(hints, now: at(21, 20), calendar: calendar), "после рабочих часов — нет")
    check(!QuietHintPolicy.allowed(hints, now: at(20, 12), calendar: calendar), "воскресенье — нет")
    hints.weekends = true
    check(QuietHintPolicy.allowed(hints, now: at(20, 12), calendar: calendar), "выходные разрешены")
    hints.hints = false
    check(!QuietHintPolicy.allowed(hints, now: at(21, 10), calendar: calendar), "общий выключатель")
    check(QuietHintPolicy.inHours(hints, now: at(21, 10), calendar: calendar), "справке нужны только рабочие часы")
    check(!QuietHintPolicy.inHours(hints, now: at(21, 20), calendar: calendar), "и вне рабочих часов её нет")

    // Записи ленты: разбор, подписи, порядок.
    let json: JSONValue = .array([
        .object(["id": .string("a1"), "kind": .string("glossary_term"), "source": .string("agent"),
                 "status": .string("pending"), "created": .string("2026-12-21T10:00:00+03:00"),
                 "reason": .string("в коде так"), "author": .string("claude-code"),
                 "payload": .object(["canonical": .string("GigaAM"), "heard": .string("гига ам")])]),
        .object(["id": .string("m1"), "kind": .string("action_found"), "source": .string("mostik"),
                 "status": .string("pending"), "created": .string("2026-12-21T11:00:00+03:00"),
                 "meeting": .string("2026-12-21-1000"),
                 "payload": .object(["task": .string("Подготовить смету"), "assignee": .string("Иван"),
                                     "meeting_title": .string("Синк")])]),
        .object(["id": .string("r1"), "kind": .string("recording"), "source": .string("agent"),
                 "status": .string("pending"), "payload": .object(["action": .string("start")])]),
        .object(["id": .string("x"), "kind": .string("drop_table"), "source": .string("agent")]),
        .object(["id": .string("d1"), "kind": .string("speaker_name"), "source": .string("mostik"),
                 "status": .string("rejected"), "payload": .object([:])]),
    ])
    let items = AgentProposal.list(json)
    let noon = AgentProposal.parseDate("2026-12-21T12:00:00+03:00")!
    equal(items.map(\.id), ["a1", "m1", "r1", "d1"], "неизвестный вид отброшен")
    equal(ProposalInbox.visible(items, now: noon).map(\.id), ["r1", "a1", "m1"], "запись первой, решённые скрыты")
    equal(ProposalInbox.badge(items, now: noon), "Предложения: 3")
    equal(ProposalInbox.forMeeting(items, "2026-12-21-1000", now: noon).map(\.id), ["m1"])
    equal(ProposalInbox.fresh(items, known: ["a1"], now: noon).map(\.id), ["r1", "m1"])

    // Срок — на клиенте тоже (ревью): движок отмечает expired только при записи файла, а лента
    // могла не перечитываться. Устаревшая «начни запись» не показывается и не принимается.
    let start = AgentProposal(id: "rs", kind: .recording, source: .agent, created: noon, payload: ["action": .string("start")])
    check(!start.isExpired(now: noon.addingTimeInterval(9 * 60)), "запись: 9 минут — ещё живо")
    check(start.isExpired(now: noon.addingTimeInterval(11 * 60)), "запись: 11 минут — устарело")
    equal(ProposalInbox.visible([start], now: noon.addingTimeInterval(11 * 60)).count, 0, "устаревшее скрыто")
    check(items[0].isExpired(now: noon.addingTimeInterval(8 * 86_400)), "предложение агента живёт неделю")
    check(!items[1].isExpired(now: noon.addingTimeInterval(30 * 86_400)), "своё предложение Мостика не устаревает")
    var accepting = start
    accepting.status = "accepting"
    equal(ProposalInbox.visible([accepting], now: noon).map(\.id), ["rs"], "выполняется — ещё в ленте")

    // Тихое уведомление: молчит только первое чтение, даже если тогда очередь была пуста (ревью).
    var notifier = ProposalNotifier()
    check(notifier.take([], now: noon) == nil, "первое чтение молчит")
    equal(notifier.take([start], now: noon)?.id, "rs", "первая запись после пустой ленты — с уведомлением")
    check(notifier.take([start], now: noon) == nil, "о той же записи — один раз")
    var warm = ProposalNotifier()
    check(warm.take(items, now: noon) == nil, "записи до запуска — не новость")
    equal(warm.take(items + [start], now: noon)?.id, "rs")
    check(warm.take(items + [AgentProposal(id: "m9", kind: .actionFound, source: .mostik)], now: noon) == nil,
          "найденная задача Мостика — без уведомления, только в ленте")
    let term = items[0]
    equal(term.title(), "В словарь: «гига ам» → GigaAM")
    equal(term.origin(), "Агент claude-code")
    equal(term.reason, "в коде так")
    equal(items[1].acceptLabel(), "Верно"); equal(items[1].rejectLabel(), "Не задача")
    check(items[1].detail().contains("Исполнитель: Иван") && items[1].detail().contains("Встреча «Синк»"))
    equal(items[2].acceptLabel(), "Начать")
    equal(items[1].openMeeting, "2026-12-21-1000")
    check(ProposalInbox.badge([]) == nil, "пусто — без полосы")
    let brief = AgentProposal(id: "b", kind: .brief, source: .mostik, payload: [
        "event": .object(["title": .string("Синк")]),
        "points": .array([.object(["text": .string("В прошлый раз: смета")])]),
        "related": .array([.string("2026-12-14-1000")])])
    equal(brief.title(), "Скоро встреча: Синк"); equal(brief.openMeeting, "2026-12-14-1000")
    equal(brief.acceptLabel(), "Открыть"); equal(brief.rejectLabel(), "Скрыть")

    // Ключ задачи — как у движка (sha1 нормализованного текста; проверено python3 task_state.task_key).
    equal(TaskKey.key("Подготовить  миграцию базы"), TaskKey.key("подготовить миграцию базы"))
    // Ревью: заглавная «Ё» у движка становится «ё» и остаётся — ключи «Ёлка» и «елка» разные.
    equal(TaskKey.key("Ёлка"), "1a32ce6748ee", "как task_state.task_key('Ёлка')")
    equal(TaskKey.key("елка"), "79d3be32c1a5"); equal(TaskKey.key("ёлка"), "79d3be32c1a5")
    equal(TaskKey.key("Ёлку  заказать"), "39f0c76a4727")
    equal(TaskKey.key("Подготовить миграцию базы"), "f7fd6d4b59c6")
    let notes = #"{"last_mode":"brief","modes":{"detailed":{"tasks":[{"text":"Подготовить миграцию базы"}]},"brief":{"tasks":[{"text":""},{"text":"Другое"},{"text":"Подготовить миграцию базы"}]}}}"#
    if let (mode, index) = TaskKey.locate(in: Data(notes.utf8), key: TaskKey.key("Подготовить миграцию базы")) {
        equal(mode, .brief, "сначала последний вид"); equal(index, 1, "номер среди непустых задач")
    } else { check(false, "задача по ключу не найдена") }
    check(TaskKey.locate(in: Data(notes.utf8), key: "000000000000") == nil)
    if let (_, index) = TaskKey.locate(in: Data(#"{"modes":{"brief":{"tasks":[{"text":"Ёлку заказать"}]}}}"#.utf8),
                                       key: "39f0c76a4727") {
        equal(index, 0, "задача с «Ё» находится по ключу движка")
    } else { check(false, "задача с «Ё» не найдена") }
    check(TaskKey.hasTasks(in: Data(notes.utf8)), "в сводке есть задачи")
    check(!TaskKey.hasTasks(in: Data(#"{"modes":{"brief":{"tasks":[]}}}"#.utf8)), "пустая сводка — галочек нет")
}
