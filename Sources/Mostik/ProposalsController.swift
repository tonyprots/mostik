import Combine
import Foundation
import MostikCore
import MostikKit
import MostikUI

/// Лента предложений (G3+) и тихие подсказки (решения Антона 2026-12-21).
///
/// Читает очередь движка (`proposals`), когда меняется `proposals/queue.json` — его пишут и движок,
/// и отдельный процесс MCP. «Принять» — в три шага: движок под замком проверяет срок и берёт запись
/// (`claim`), приложение выполняет её обычным кодом (правка задачи в окне встречи, «Запомнить написание»,
/// переименование говорящего, кнопки записи), потом сообщает решение; не вышло — запись возвращается
/// в ленту с причиной (`release`). Перед встречей календаря кладёт в ленту бриф и показывает тихую плашку, после расшифровки
/// просит движок найти задачи, термины и имена. Окон поверх работы не открывает.
@MainActor
final class ProposalsController {
    private let model: AppModel
    private let engine: () -> EngineClient
    private let queueFile: URL
    private let calendar = CalendarSource.shared
    private var proposals: ProposalsModel { model.proposals }
    private var timer: Timer?
    private var lastStamp: Date?
    private var notifier = ProposalNotifier()
    private var briefed: Set<String> = []
    private var states: [String: AppModel.MeetingState] = [:]
    /// Встречи, расшифрованные в этом запуске: их сводка приходит позже — тогда ищем ещё раз.
    private var fresh: Set<String> = []
    private var cancellables: Set<AnyCancellable> = []
    /// Тихая плашка: заголовок и одна строка (`DeliveryController.notice`).
    var notice: (String, String) -> Void = { _, _ in }

    init(model: AppModel, paths: MostikPaths, engine: @escaping () -> EngineClient) {
        self.model = model
        self.engine = engine
        queueFile = paths.root.appendingPathComponent("proposals/queue.json")
        proposals.onDecide = { [weak self] item, accept in self?.decide(item, accept: accept) }
        proposals.onRefresh = { [weak self] in self?.refresh(force: true) }
        model.$meetings
            .receive(on: DispatchQueue.main)
            .sink { [weak self] meetings in self?.meetingsChanged(meetings) }
            .store(in: &cancellables)
        model.meetingAI.$files
            .receive(on: DispatchQueue.main)
            .sink { [weak self] files in self?.summariesChanged(files) }
            .store(in: &cancellables)
        // Раз в 20 секунд: дешёвая проверка времени файла очереди и окна брифа.
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private var settings: AgentContextSettings { model.settings.agentContext }

    // MARK: расписание

    private func tick() {
        guard model.engineStatus == .ready else { return }
        refresh(force: false)
        briefIfDue(now: Date())
    }

    /// Перечитать очередь, если файл изменился (или по просьбе окна).
    func refresh(force: Bool) {
        let stamp = (try? FileManager.default.attributesOfItem(atPath: queueFile.path))?[.modificationDate] as? Date
        guard force || stamp != lastStamp else { return }
        lastStamp = stamp
        let client = engine()
        Task {
            guard let items = try? await client.proposals() else { return }
            self.apply(items)
        }
    }

    private func apply(_ items: [AgentProposal]) {
        let now = Date()
        // Тихо и только о том, что ждёт человека сейчас: предложение агента или бриф. Первое успешное
        // чтение после запуска молчит — это не новое (флаг в `ProposalNotifier`, а не «очередь пуста»).
        let item = notifier.take(items, now: now)
        proposals.items = items
        proposals.failures = proposals.failures.filter { id, _ in items.contains { $0.id == id } }
        guard let item, item.kind == .brief ? QuietHintPolicy.inHours(settings, now: now)
                                            : QuietHintPolicy.allowed(settings, now: now) else { return }
        if item.kind == .brief {
            // Только название события: содержимое прошлых встреч на плашке попало бы в демонстрацию экрана.
            notice(item.title(), L10n.isRussian ? "Справка — в ленте над списком встреч." : "The brief is above the meeting list.")
        } else {
            notice(L10n.isRussian ? "Агент предлагает" : "An agent suggests", item.title())
        }
    }

    // MARK: бриф перед встречей

    private func briefIfDue(now: Date) {
        // «Справка перед встречей» (`archive.brief`) — одна настройка и на файл, и на ленту.
        guard model.settings.archive.brief, QuietHintPolicy.inHours(settings, now: now),
              model.settings.calendarEnabled, calendar.isReady,
              let due = ArchiveSchedule.briefDue(events: calendar.meetings(around: now, days: 1), now: now,
                                                 lead: TimeInterval(model.settings.archive.briefLeadMinutes * 60),
                                                 shown: briefed) else { return }
        briefed.insert(due.id)
        let client = engine()
        let russian = L10n.isRussian
        Task {
            guard (try? await client.briefProposal(event: due, russian: russian)) == true else { return }
            self.refresh(force: true)
        }
    }

    // MARK: после встречи

    private func meetingsChanged(_ meetings: [AppModel.MeetingItem]) {
        for meeting in meetings {
            let previous = states[meeting.id]
            states[meeting.id] = meeting.state
            guard meeting.state == .done, case .processing? = previous else { continue }
            fresh.insert(meeting.id)
            scan(meeting.id)
        }
    }

    private func summariesChanged(_ files: [String: MeetingAIFile]) {
        for id in fresh where files[id] != nil { scan(id) }
    }

    private func scan(_ id: String) {
        guard settings.hints else { return }
        let client = engine()
        Task {
            try? await client.scanProposals(meeting: id)
            self.refresh(force: true)
        }
    }

    // MARK: решение

    private func decide(_ item: AgentProposal, accept: Bool) {
        guard !proposals.busy.contains(item.id) else { return }
        proposals.busy.insert(item.id)
        proposals.failures[item.id] = nil
        let client = engine()
        let russian = L10n.isRussian
        Task {
            defer { self.proposals.busy.remove(item.id) }
            let decision = accept ? "accepted" : "rejected"
            if accept {
                // Срок — до выполнения: сначала на клиенте (лента могла давно не перечитываться),
                // потом движок под замком помечает `accepting`. Устаревшее не выполняется.
                guard !item.isExpired(now: Date()) else {
                    self.proposals.failures[item.id] = russian ? "Предложение устарело." : "This suggestion has expired."
                    self.refresh(force: true)
                    return
                }
                do {
                    try await client.claimProposal(item.id)
                } catch {
                    self.proposals.failures[item.id] = russian ? "Предложение устарело или уже решено."
                                                               : "This suggestion has expired or was already decided."
                    AppLog.shared.event("proposals", "claim refused: \(item.kind.rawValue)")
                    self.refresh(force: true)
                    return
                }
                do {
                    try await self.run(item)
                } catch {
                    // Не вышло (запись уже идёт, движок перезапускался): запись снова ждёт в ленте с причиной,
                    // её можно принять ещё раз или отклонить. «Принято» не отправляется.
                    let message = (error as? ProposalFailure)?.message
                        ?? (russian ? "Не получилось — попробуйте ещё раз." : "That didn’t work — try again.")
                    self.proposals.failures[item.id] = message
                    AppLog.shared.event("proposals", "accept failed: \(item.kind.rawValue)")
                    try? await client.releaseProposal(item.id, detail: message)
                    self.refresh(force: true)
                    return
                }
            }
            do {
                try await client.decideProposal(item.id, decision: decision)
                AppLog.shared.event("proposals", "\(decision): \(item.kind.rawValue) from \(item.source.rawValue)")
            } catch {
                self.proposals.failures[item.id] = russian ? "Не удалось сохранить решение." : "Couldn't save the decision."
            }
            self.refresh(force: true)
        }
    }

    private struct ProposalFailure: Error { let message: String }

    /// Принятое — обычным кодом приложения, тем же, что у кнопок в окнах.
    private func run(_ item: AgentProposal) async throws {
        let russian = L10n.isRussian
        switch item.kind {
        case .closeAction:
            // Отметку для брифов и агентов ставит движок (`task_state`); окно встречи — та же правка, что у галочки.
            // Галочки окна — задачи `notes.json`. Если они есть, а этой задачи среди них нет, принимать
            // нельзя: движок отметил бы «сделано», а в окне галочка осталась бы пустой. Нет задач
            // в сводке (только action_items из meeting.md) — в окне и отмечать нечего, хватает отметки движка.
            guard let meeting = item.string("meeting"), let key = item.string("key"),
                  let folder = model.meetings.first(where: { $0.id == meeting })?.folder else {
                throw ProposalFailure(message: russian ? "Встреча недоступна." : "The meeting isn’t available.")
            }
            if let data = try? Data(contentsOf: folder.appendingPathComponent("notes.json")), TaskKey.hasTasks(in: data) {
                guard let (mode, index) = TaskKey.locate(in: data, key: key) else {
                    throw ProposalFailure(message: russian ? "Задачи нет в сводке встречи — отметьте её в окне встречи."
                                                           : "The task isn’t in the meeting summary — tick it in the meeting window.")
                }
                model.meetingAI.onEditTask(meeting, .mode(mode), index, .done(true))
            }
        case .actionFound:
            break  // «Верно» — задача остаётся открытой; «Не задача» снимает её движок
        case .glossaryTerm:
            guard let canonical = item.string("canonical") else {
                throw ProposalFailure(message: russian ? "Пустой термин." : "Empty term.")
            }
            try await model.onRememberPractice(item.string("heard") ?? "", canonical)
        case .speakerName:
            guard let meeting = item.string("meeting"), let label = item.string("label"), let name = item.string("name"),
                  model.meetings.contains(where: { $0.id == meeting && $0.state == .done }) else {
                throw ProposalFailure(message: russian ? "Встреча недоступна." : "The meeting isn’t available.")
            }
            model.meetingSpeakers.onRename(meeting, label, name)
        case .recording:
            let recording = model.meetings.contains { $0.state == .recording }
            if item.string("action") == "start" {
                guard !recording else {
                    throw ProposalFailure(message: russian ? "Запись уже идёт." : "Already recording.")
                }
                model.onStartMeeting()
            } else {
                guard recording else {
                    throw ProposalFailure(message: russian ? "Сейчас ничего не записывается." : "Nothing is recording.")
                }
                model.onStopMeeting()
            }
        case .brief:
            if let meeting = item.openMeeting, model.meetings.contains(where: { $0.id == meeting }) {
                proposals.showInbox = false
                model.selectedTab = .meetings
                model.meetingFocus = MeetingFocus(meeting: meeting, at: 0)
            }
        }
    }
}
