import SwiftUI
import MostikCore

// Поле «Спросить», лента предложений и их настройки (решения Антона 2026-12-21).
// Логика выбора модели и разбор записей — MostikCore/AgentUX.swift; выполнение — Mostik/ProposalsController.

/// Состояние ленты предложений: своя модель, чтобы не толкаться в `AppModel`.
@MainActor
public final class ProposalsModel: ObservableObject {
    /// Ждущие предложения из `proposals/queue.json` (через движок).
    @Published public var items: [AgentProposal] = []
    /// Предложения, по которым решение уже отправлено.
    @Published public var busy: Set<String> = []
    /// Ошибка выполнения принятого — у строки.
    @Published public var failures: [String: String] = [:]
    @Published public var showInbox = false

    public init() {}

    /// `true` — «Принять», `false` — «Отклонить».
    public var onDecide: (AgentProposal, Bool) -> Void = { _, _ in }
    public var onRefresh: () -> Void = {}

    public var visible: [AgentProposal] { ProposalInbox.visible(items) }
}

// MARK: - Поле «Спросить»

/// Видимое поле вопроса: по всему архиву (список встреч) или по одной встрече (её окно).
/// Ввод открывает лист с ответом и источниками; ⌘K по-прежнему открывает тот же лист.
struct AskField: View {
    @ObservedObject var model: AppModel
    let scope: MeetingLookupScope
    @State private var text = ""
    @FocusState private var focused: Bool

    private var archive: Bool { scope == .archive }

    var body: some View {
        HStack(spacing: DS.Space.xs) {
            Image(systemName: "text.bubble")
                .foregroundStyle(Palette.inkTertiary)
                .accessibilityHidden(true)
            TextField(archive ? L("Спросить про встречи…", "Ask about your meetings…")
                              : L("Спросить об этой встрече…", "Ask about this meeting…"), text: $text)
                .textFieldStyle(.plain)
                .font(TType.body)
                .focused($focused)
                .onSubmit(submit)
                .accessibilityLabel(archive ? L("Вопрос по всем встречам", "Question about all meetings")
                                            : L("Вопрос об этой встрече", "Question about this meeting"))
            if !text.trimmingCharacters(in: .whitespaces).isEmpty {
                Button(L("Спросить", "Ask"), action: submit)
                    .buttonStyle(.mostik(.secondary, compact: true))
            }
        }
        .padding(.horizontal, DS.Space.s)
        .frame(minHeight: 32)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
            .strokeBorder(focused ? Palette.accent : Palette.edgeStrong, lineWidth: 1))
        .help(archive ? L("Ответ со ссылками на реплики встреч", "An answer with links to meeting passages")
                      : L("Ответ по этой встрече со ссылками на реплики", "An answer about this meeting with links to passages"))
    }

    private func submit() {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, query.count <= 2000 else { return }
        model.lookupDraft = query
        model.lookupScope = scope
        text = ""
    }
}

// MARK: - Лента предложений

/// Полоса над списком встреч: «Предложения: N» открывает ленту. Пусто — полосы нет.
struct ProposalsStrip: View {
    @ObservedObject var model: AppModel
    @ObservedObject var proposals: ProposalsModel

    init(model: AppModel) {
        self.model = model
        self.proposals = model.proposals
    }

    var body: some View {
        if let badge = ProposalInbox.badge(proposals.items) {
            Button { proposals.showInbox = true } label: {
                HStack(spacing: DS.Space.xs) {
                    Image(systemName: "tray.full").accessibilityHidden(true)
                    Text(badge).font(TType.bodyStrong)
                    Spacer(minLength: 0)
                    Text(L("Открыть", "Open")).font(TType.callout).foregroundStyle(Palette.inkSecondary)
                }
                .padding(.horizontal, DS.Space.s)
                .frame(minHeight: 32)
                .background(Palette.accentSoft, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("Найденные задачи, термины, имена и предложения агента — решаете вы",
                    "Found tasks, terms, names and agent proposals — you decide"))
            .sheet(isPresented: $proposals.showInbox) { ProposalsInboxSheet(model: model) }
        }
    }
}

/// Лист со всей лентой.
struct ProposalsInboxSheet: View {
    @ObservedObject var model: AppModel
    @ObservedObject var proposals: ProposalsModel

    init(model: AppModel) {
        self.model = model
        self.proposals = model.proposals
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack {
                Text(L("Предложения", "Suggestions")).font(TType.headline)
                Spacer()
                Button(L("Закрыть", "Close")) { proposals.showInbox = false }.keyboardShortcut(.cancelAction)
            }
            Text(L("Mostik находит задачи, термины и имена после встречи; агент может предлагать действия, если вы это разрешили. Ничего не выполняется без вашего «Принять».",
                   "Mostik finds tasks, terms and names after a meeting; an agent can suggest actions if you allowed it. Nothing runs until you press Accept."))
                .font(TType.callout).foregroundStyle(Palette.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            MostikScroll {
                LazyVStack(alignment: .leading, spacing: DS.Space.s) {
                    if proposals.visible.isEmpty {
                        Text(L("Всё разобрано.", "All done.")).font(TType.body).foregroundStyle(Palette.inkSecondary)
                    }
                    ForEach(proposals.visible) { item in
                        ProposalRow(model: model, item: item)
                    }
                }
            }
        }
        .padding(DS.Space.l)
        .frame(width: 600, height: 480)
        .onAppear { proposals.onRefresh() }
    }
}

/// Предложения одной встречи — в её окне, над сводкой.
struct MeetingProposals: View {
    @ObservedObject var model: AppModel
    @ObservedObject var proposals: ProposalsModel
    let meeting: String

    init(model: AppModel, meeting: String) {
        self.model = model
        self.proposals = model.proposals
        self.meeting = meeting
    }

    var body: some View {
        let items = ProposalInbox.forMeeting(proposals.items, meeting)
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                GroupLabel(text: L("Предложения по встрече", "Suggestions for this meeting"), trailing: "\(items.count)")
                ForEach(items) { item in ProposalRow(model: model, item: item, compact: true) }
            }
        }
    }
}

/// Одна запись: что предлагается, откуда, и две кнопки. Текст агента — только текст.
struct ProposalRow: View {
    @ObservedObject var model: AppModel
    @ObservedObject var proposals: ProposalsModel
    let item: AgentProposal
    var compact = false

    init(model: AppModel, item: AgentProposal, compact: Bool = false) {
        self.model = model
        self.proposals = model.proposals
        self.item = item
        self.compact = compact
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xxs) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
                Text(item.origin())
                    .font(TType.captionStrong)
                    .foregroundStyle(item.source == .agent ? Palette.accent : Palette.inkTertiary)
                Text(item.title()).font(TType.bodyStrong).lineLimit(compact ? 2 : 3)
            }
            let detail = item.detail()
            if !detail.isEmpty {
                Text(detail).font(TType.callout).foregroundStyle(Palette.inkSecondary).lineLimit(compact ? 2 : 6)
            }
            if let reason = item.reason {
                // Причина от агента — данные третьих лиц: в кавычках, без ссылок и действий.
                Text(L("Почему, со слов агента: «\(reason)»", "Why, in the agent’s words: “\(reason)”"))
                    .font(TType.callout).foregroundStyle(Palette.inkSecondary).lineLimit(3)
                    .textSelection(.enabled)
            }
            if let failure = proposals.failures[item.id] {
                Text(failure).font(TType.callout).foregroundStyle(Palette.inkSecondary)
            }
            HStack(spacing: DS.Space.xs) {
                Button(item.acceptLabel()) { proposals.onDecide(item, true) }
                    .buttonStyle(.mostik(.secondary, compact: true))
                Button(item.rejectLabel()) { proposals.onDecide(item, false) }
                    .buttonStyle(.mostik(.quiet, compact: true))
                if item.kind != .brief, !compact, let meeting = item.openMeeting,
                   model.meetings.contains(where: { $0.id == meeting }) {
                    Button(L("К встрече", "Go to meeting")) { open(meeting) }
                        .buttonStyle(.mostik(.quiet, compact: true))
                }
            }
            .disabled(proposals.busy.contains(item.id))
        }
        .padding(DS.Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous).strokeBorder(Palette.edge))
    }

    private func open(_ meeting: String) {
        proposals.showInbox = false
        model.selectedTab = .meetings
        model.meetingFocus = MeetingFocus(meeting: meeting, at: 0)
    }
}

// MARK: - Настройки

/// Переключатели подсказок, облачного ответа и предложений агента.
/// `.meetings` — в «Встречи → Подготовка и подсказки»; `.agents` — в «Агентах».
struct AssistantSettingsSection: View {
    enum Part { case meetings, agents }

    @ObservedObject var model: AppModel
    /// Своя модель подключений: без неё подсказка о видимости предложений не обновлялась бы.
    @ObservedObject var tools: AgentToolsModel
    var part: Part

    init(model: AppModel, part: Part) {
        self.model = model
        self.tools = model.agentTools
        self.part = part
    }

    private var s: AgentContextSettings { model.settings.agentContext }

    var body: some View {
        switch part {
        case .meetings: meetings
        case .agents: agents
        }
    }

    @ViewBuilder private var meetings: some View {
        FormToggle(title: L("Подсказки Mostik", "Mostik suggestions"),
                   hint: s.hints ? L("Справка перед встречей и предложения после неё — над списком встреч.",
                                     "A brief before a meeting and suggestions after it, above the meeting list.")
                                 : L("Выключено: ни справок перед встречей, ни предложений.", "Off: no briefs, no suggestions."),
                   details: L("Перед встречей календаря — тихая справка: прошлые встречи с этими людьми и открытые обещания. После расшифровки — найденные задачи, новые термины для словаря и имена говорящих, каждое с кнопками «Принять» и «Отклонить». Всё считается на этом Mac. Уведомления — только в рабочие часы, по выходным — если разрешено в «Агентах».",
                              "Before a calendar meeting, a quiet brief: past meetings with these people and open promises. After transcription, found tasks, new glossary terms and speaker names, each with Accept and Reject. Everything is computed on this Mac. Notifications only in working hours, on weekends only if allowed under Agents."),
                   isOn: bind(\.hints))
        FormDivider()
        let cloudReady = MeetingCloudPolicy.cloudAllowed(model.settings)
        FormToggle(title: L("Облачный ИИ для вопросов", "Cloud AI for questions"),
                   hint: !cloudReady ? L("Нужно облачное согласие для встреч — выберите облачный ИИ выше.",
                                         "Needs the cloud meeting consent — choose a cloud AI above.")
                         : s.askCloud ? L("Вопрос и найденные реплики уйдут облачному ИИ встреч.",
                                          "Your question and matching passages go to your cloud meeting AI.")
                                      : L("Выключено: отвечает модель на этом Mac или только поиск.",
                                          "Off: the model on this Mac answers, or search only."),
                   details: L("Поле «Спросить» по умолчанию отвечает локальной моделью, а без неё показывает найденные реплики. Включите, чтобы отвечал облачный ИИ встреч: тогда вопрос и до 8 реплик уходят ему. Встречи «Только на этом Mac» не уходят никогда.",
                              "By default the Ask field answers with the local model, or shows matching passages without it. Turn on to let your cloud meeting AI answer: your question and up to 8 passages go to it. This-Mac-only meetings never do."),
                   warning: s.askCloud && cloudReady,
                   isOn: bind(\.askCloud), enabled: cloudReady)
    }

    private var agents: some View {
        FormGroup(title: L("Предложения агента", "Agent proposals")) {
            FormToggle(title: L("Агент может предлагать действия", "The agent may suggest actions"),
                       hint: proposalsHint,
                       details: L("Агент по MCP сможет предложить закрыть задачу, добавить термин в словарь, назвать говорящего, начать или остановить запись. Сам он ничего не выполняет: всё ждёт вашего «Принять» в ленте над списком встреч. Подключение из Mostik и плагин Claude уже это умеют, а данные встреч агент по-прежнему только читает. Агент увидит новые инструменты в новой сессии.",
                                  "Over MCP the agent can suggest closing a task, adding a glossary term, naming a speaker, or starting or stopping a recording. It runs nothing itself: everything waits for your Accept above the meeting list. Connections made from Mostik and the Claude plugin support this, and the agent still only reads your meetings. The agent sees the new tools in a new session."),
                       warning: s.proposals,
                       isOn: bind(\.proposals))
            if s.proposals, !tools.proposalsReachable, !tools.cliPath.isEmpty {
                FormDivider()
                // Прежние подключения (`--read-only` без `--proposals`) инструментов предложений не видят.
                FormNote(text: L("Чтобы Claude Code видел предложения, выполните в Терминале: \(AgentIntegration.claudeMCPReadOnlyFix(cliPath: tools.cliPath)). Для Codex добавьте \"--proposals\" в args раздела [mcp_servers.mostik] в ~/.codex/config.toml.",
                                 "For Claude Code to see proposals, run in Terminal: \(AgentIntegration.claudeMCPReadOnlyFix(cliPath: tools.cliPath)). For Codex, add \"--proposals\" to args in the [mcp_servers.mostik] section of ~/.codex/config.toml."))
            }
        }
        .onAppear { tools.onRefresh() }
    }

    /// Подсказка — по тому, что на самом деле подключено, а не только по переключателю (ревью).
    private var proposalsHint: String {
        guard s.proposals else {
            return L("Выключено: агент только читает и пишет заметки.", "Off: the agent only reads and adds notes.")
        }
        if tools.proposalsReachable {
            return L("Предложения ждут вашего решения в ленте над списком встреч.",
                     "Proposals wait for your decision above the meeting list.")
        }
        return L("Подключённые агенты пока не видят предложений — обновите подключение.",
                 "Your connected agents can’t see proposals yet — update the connection.")
    }

    private func bind(_ keyPath: WritableKeyPath<AgentContextSettings, Bool>) -> Binding<Bool> {
        Binding(get: { s[keyPath: keyPath] }, set: { value in
            var settings = model.settings
            settings.agentContext[keyPath: keyPath] = value
            model.onUpdateSettings(settings)
        })
    }
}
