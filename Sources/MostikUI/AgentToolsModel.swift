import AppKit
import SwiftUI
import MostikCore

/// CLI, MCP, скилл и хук для агентов (G1, G2, G4): состояние для Настроек.
/// Своя модель, чтобы не толкаться в `AppModel` с соседними фичами.
@MainActor
public final class AgentToolsModel: ObservableObject {
    /// План установки в листе подтверждения.
    public struct PendingPlan: Identifiable, Equatable {
        public var id: String { plan.target.rawValue }
        public var plan: AgentInstallPlan
        /// Куда ляжет копия прежнего файла — по пути шага; нет ключа — файла ещё нет.
        public var backups: [String: String]
        /// Пояснения над кнопкой: запись при переходе не переносится, папка Claude Code может быть другой.
        public var notices: [String]
        public init(plan: AgentInstallPlan, backups: [String: String], notices: [String] = []) {
            self.plan = plan; self.backups = backups; self.notices = notices
        }
    }

    /// `bin/mostik` внутри приложения (в отладке — в репозитории).
    @Published public var cliPath: String = ""
    /// `~/.local/bin/mostik` уже ведёт на эту обёртку.
    @Published public var cliLinked = false
    /// Скилл и хук установлены (по агентам).
    @Published public var installed: [AgentTarget: Bool] = [:]
    /// На Mac найден агент: папка `~/.claude` или `~/.codex` (раздел «Агенты» в Настройках).
    @Published public var agentFound = false
    /// Агенту хоть что-то открыто: скилл (любой версии), хук или регистрация MCP. В отличие
    /// от `installed`, сюда попадает и неполная или старая установка — для текста согласия
    /// на запись встречи важно, есть ли у облачного агента доступ вообще.
    @Published public var agentAccess = false
    /// Что открыто по MCP каждому агенту: запись (без `--read-only`) показывается отдельно.
    @Published public var mcpAccess: [AgentTarget: AgentIntegration.MCPAccess] = [:]
    /// Хоть одно подключение (Claude Code, Codex или плагин Claude) видит инструменты предложений:
    /// без `--read-only` или с `--proposals`. Для подсказки у «Агент может предлагать действия».
    @Published public var proposalsReachable = false
    @Published public var pending: PendingPlan?
    @Published public var message: String?
    /// Плагин Claude Code (волна 5): стоит ли, откуда читается, открыта ли запись заметок.
    @Published public var claudePlugin = ClaudePluginStatus()
    /// Осталась прежняя установка для Claude Code (скилл, MCP или хук Mostik) — предложить переход на плагин.
    @Published public var claudeLegacy = false
    /// Команда `claude` найдена: Mostik сам запустит `claude plugin …`; нет — покажет команды для Терминала.
    @Published public var claudeCLIFound = true
    /// Плагин Codex: стоит ли, откуда читается, свежая ли его копия в кэше Codex.
    @Published public var codexPlugin = CodexPluginStatus()
    /// Осталась прежняя установка для Codex (скилл, хук или блок MCP Mostik) — предложить переход на плагин.
    @Published public var codexLegacy = false
    /// Прежняя установка Codex полная и этой версии (запасной путь без команды codex).
    @Published public var codexLegacyCurrent = false
    /// Команда `codex` найдена: Mostik сам запустит `codex plugin …`; нет — прежний способ или команды для Терминала.
    @Published public var codexCLIFound = true
    /// В сборке есть `Mostik.mcpb` для Claude Desktop.
    @Published public var desktopPackageReady = false
    /// Идёт установка плагина или переход: кнопка недоступна.
    @Published public var busy = false

    public init() {}

    public var onRefresh: () -> Void = {}
    public var onPrepare: (AgentTarget) -> Void = { _ in }
    public var onInstall: () -> Void = {}
    public var onOpenDesktop: () -> Void = {}
    /// «Отключить…»: лист со снятием плагина (сейчас — Codex).
    public var onRemove: (AgentTarget) -> Void = { _ in }
}

/// Группа «Агенты: CLI, MCP, скилл» в Настройках.
struct AgentToolsSection: View {
    /// `.connect` — подключение Claude Code и Codex, на виду в «Агентах»;
    /// `.more` — подсказка на старте сессии (по умолчанию выключена) и рабочие часы.
    /// `.developer` — другой агент по MCP и команда mostik.
    enum Part { case connect, more, developer }

    @ObservedObject var model: AppModel
    @ObservedObject var tools: AgentToolsModel
    var part: Part

    init(model: AppModel, part: Part = .connect) {
        self.model = model
        self.tools = model.agentTools
        self.part = part
    }

    private var s: AgentContextSettings { model.settings.agentContext }

    var body: some View {
        switch part {
        // Команду `claude mcp add` пользователь выполняет в Терминале: статус перечитываем при каждом показе.
        case .connect: connect.onAppear { tools.onRefresh() }
        case .more: more
        case .developer: developer.onAppear { tools.onRefresh() }
        }
    }

    private var connect: some View {
        FormGroup(title: L("Подключение", "Connection")) {
            claudeRow
            FormDivider()
            codexRow
            FormDivider()
            // Пакета нет в сборке — ставить нечего, строки нет.
            if tools.desktopPackageReady {
                desktopRow
                FormDivider()
            }
            // После волны 2 настройка правит не только хук, но и ответы MCP о календаре
            // (list_calendar_events, get_brief) — поэтому она здесь, а не под выключателем хука.
            attendeesToggle
            if let message = tools.message {
                FormDivider()
                FormNote(text: message)
            }
        }
        .sheet(item: Binding(get: { tools.pending }, set: { tools.pending = $0 })) { pending in
            AgentInstallSheet(pending: pending, includeAttendees: s.includeAttendees, onInstall: tools.onInstall, onCancel: { tools.pending = nil })
        }
    }

    @ViewBuilder private var more: some View {
        // Включение здесь — явный выбор: `hookExplicit` отличает его от старого умолчания «вкл» (решение автора).
        FormToggle(title: L("Рассказать агенту о ближайшей встрече", "Tell the agent about your next meeting"),
                   hint: s.hookEnabled ? L("Агент отправит это в облако своей модели.", "The agent sends this to its model’s cloud.")
                                       : L("В начале работы агент узнает, какая встреча скоро, и слова из проекта.", "When a session starts, the agent learns what meeting is next and the project’s words."),
                   details: L("Название встречи в ближайший час и словарь текущего проекта — один раз, в начале сессии, только в рабочие часы. Агент отправит это в облако своей модели. Работает, если агент подключён.",
                              "The title of a meeting within the hour and the current project’s glossary — once, at the start of a session, in working hours only. The agent sends this to its model’s cloud. Needs the agent connected."),
                   warning: s.hookEnabled,
                   isOn: Binding(get: { s.hookEnabled }, set: { on in
                       var settings = model.settings
                       settings.agentContext.hookEnabled = on
                       settings.agentContext.hookExplicit = true
                       model.onUpdateSettings(settings)
                   }))
        // Часы общие: по ним приходят и подсказка агенту, и справка, и предложения, — поэтому видны всегда.
        FormDivider()
        hoursRow
        FormDivider()
        toggle(L("И по выходным", "Weekends too"),
               L("Суббота и воскресенье — тоже рабочие дни.", "Saturday and Sunday count as working days."),
               nil, \.weekends)
    }

    /// Для тех, кто подключает агентов руками: чужой клиент MCP и команда mostik.
    @ViewBuilder private var developer: some View {
        FormRow(title: L("Подключить другого агента", "Connect another agent"),
                hint: L("Для агентов с поддержкой MCP: скопируйте настройку и вставьте её в настройки агента. Он сможет только читать.",
                        "For agents that support MCP: copy the configuration into the agent’s settings. It gets read-only access."),
                details: L("Вставьте JSON в настройки MCP клиента и перезапустите его. Проверьте подключение запросом о последней встрече.",
                           "Paste the JSON into your client's MCP settings and restart it. Ask about your last meeting to check the connection.")) {
            Button(L("Скопировать настройку", "Copy Configuration")) {
                let config: [String: Any] = ["mcpServers": ["mostik": ["command": tools.cliPath, "args": AgentIntegration.readOnlyMCPArgs] as [String: Any]]]
                if let data = try? JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys]),
                   let text = String(data: data, encoding: .utf8) { copy(text) }
            }
            .disabled(tools.cliPath.isEmpty)
            .buttonStyle(.mostik(.secondary, compact: true))
        }
        FormDivider()
        cliRow
    }

    /// Claude Code — плагин (волна 5, решения 7 и 8): «Подключить…» ставит его командой claude, при прежней
    /// установке — «Перейти на плагин…»: сначала плагин, потом снятие только записей Mostik.
    private var claudeRow: some View {
        let plugin = tools.claudePlugin
        let done = tools.installed[.claudeCode] ?? false
        let writable = tools.mcpAccess[.claudeCode] == .writable
        let hint: String
        let button: String
        if tools.claudeLegacy {
            hint = done ? L("Подключено дважды: плагином и прежним способом. Перейдите на плагин — Mostik уберёт только свои прежние записи.",
                            "Connected twice: by the plugin and the old way. Switch to the plugin — Mostik removes only its own old entries.")
                        : L("Подключено прежним способом. Плагин обновляется вместе с Mostik; переход уберёт только записи Mostik.",
                            "Connected the old way. The plugin updates with Mostik; switching removes only Mostik’s entries.")
            button = L("Перейти на плагин…", "Switch to plugin…")
        } else if plugin.foreignMarketplace {
            hint = L("В Claude Code есть чужой маркетплейс mostik — Mostik его не трогает.", "Claude Code has someone else’s mostik marketplace — Mostik leaves it alone.")
            button = L("Подключить…", "Connect…")
        } else if plugin.state == .disabled {
            hint = L("Плагин выключен в Claude Code.", "The plugin is turned off in Claude Code.")
            button = L("Включить…", "Turn on…")
        } else if plugin.state == .installed && !done {
            hint = L("Плагин читается из другой копии Mostik — обновите.", "The plugin is read from another copy of Mostik — update it.")
            button = L("Обновить…", "Update…")
        } else if done {
            hint = writable ? L("Подключено с записью: агент может дописывать заметки во встречи.", "Connected with write access: the agent can add notes to meetings.")
                            : L("Подключено плагином: агент видит историю, встречи и словарь.", "Connected by the plugin: the agent sees history, meetings and glossary.")
            button = L("Обновить…", "Update…")
        } else {
            hint = tools.claudeCLIFound ? L("Mostik поставит плагин и покажет до этого, что изменится.", "Mostik installs the plugin and shows what changes first.")
                                        : L("Команда claude не найдена — Mostik покажет команды для Терминала.", "The claude command wasn’t found — Mostik shows commands for Terminal.")
            button = L("Подключить…", "Connect…")
        }
        return FormRow(title: "Claude Code", hint: hint,
                       details: L("Агент получит доступ на чтение к вашим встречам и словарю и команду /mostik. По MCP заметки во встречи он не пишет, пока вы не включите настройку плагина allow_notes; команда mostik в терминале запись не закрывает.",
                                  "The agent gets read access to your meetings and glossary, plus the /mostik command. Over MCP it doesn’t write notes into meetings until you turn on the plugin’s allow_notes option; the mostik terminal command doesn’t block writing.")
                           + " " + AgentIntegration.claudePluginDetails(),
                       status: done && !tools.claudeLegacy ? Palette.accent : Palette.inkTertiary) {
            HStack(spacing: DS.Space.xs) {
                Button(tools.busy ? L("Подождите…", "Working…") : button) { tools.onPrepare(.claudeCode) }
                    .disabled(tools.busy)
                    .buttonStyle(.mostik(.secondary, compact: true))
                // Как у Codex: чужой маркетплейс mostik — и плагин чужой, его не снимаем.
                if plugin.state != .none && !plugin.foreignMarketplace {
                    Button(L("Отключить…", "Remove…")) { tools.onRemove(.claudeCode) }
                        .disabled(tools.busy)
                        .buttonStyle(.mostik(.quiet, compact: true))
                }
            }
            if writable {
                // Запись — явный выбор (настройка плагина или прежняя регистрация без --read-only): молча не закрываем.
                if plugin.allowNotes {
                    FormNote(text: L("Запись включена настройкой плагина allow_notes. Чтобы оставить только чтение, выполните в Терминале:",
                                     "Writing is on via the plugin’s allow_notes option. To keep it read-only, run in Terminal:"))
                    codeLine(AgentIntegration.pluginNotesOffCommand()).padding(.bottom, DS.Space.s)
                } else if tools.claudeLegacy {
                    // Команда «remove && add --read-only» завела бы прежнюю регистрацию заново — а переход её снимает.
                    FormNote(text: L("Запись открыта прежней регистрацией MCP. Переход на плагин её снимет, плагин встанет только на чтение.",
                                     "Writing is open via the old MCP registration. Switching to the plugin removes it; the plugin installs read-only."))
                } else {
                    FormNote(text: L("Чтобы оставить только чтение, выполните в Терминале:", "To keep it read-only, run in Terminal:"))
                    codeLine(AgentIntegration.claudeMCPReadOnlyFix(cliPath: tools.cliPath)).padding(.bottom, DS.Space.s)
                }
            }
        }
    }

    /// Codex — плагин, как у Claude Code: «Подключить…» ставит его командой codex, при прежней установке —
    /// «Перейти на плагин…». Без команды codex — прежний способ (запасной): файлы в ~/.codex.
    private var codexRow: some View {
        let plugin = tools.codexPlugin
        let done = tools.installed[.codex] ?? false
        let writable = tools.mcpAccess[.codex] == .writable
        let legacyOnly = tools.codexLegacy && plugin.state == .none
        let hint: String
        let button: String
        if tools.codexLegacy && (tools.codexCLIFound || plugin.state != .none) {
            hint = plugin.state != .none
                ? L("Подключено дважды: плагином и прежним способом. Перейдите на плагин — Mostik уберёт только свои прежние записи.",
                    "Connected twice: by the plugin and the old way. Switch to the plugin — Mostik removes only its own old entries.")
                : L("Подключено прежним способом. Плагин обновляется вместе с Mostik; переход уберёт только записи Mostik.",
                    "Connected the old way. The plugin updates with Mostik; switching removes only Mostik’s entries.")
            button = L("Перейти на плагин…", "Switch to plugin…")
        } else if legacyOnly {
            hint = tools.codexLegacyCurrent
                ? L("Подключено прежним способом: команда codex не найдена, плагин поставить нечем.",
                    "Connected the old way: the codex command wasn’t found, so the plugin can’t be installed.")
                : L("Подключено прежним способом, скилл от прошлой версии — обновите.", "Connected the old way with a skill from an earlier version — update it.")
            button = L("Обновить…", "Update…")
        } else if plugin.foreignMarketplace {
            hint = L("В Codex есть чужой маркетплейс mostik — Mostik его не трогает.", "Codex has someone else’s mostik marketplace — Mostik leaves it alone.")
            button = L("Подключить…", "Connect…")
        } else if plugin.state == .disabled {
            hint = L("Плагин выключен в Codex.", "The plugin is turned off in Codex.")
            button = L("Включить…", "Turn on…")
        } else if plugin.state == .installed && !done {
            hint = plugin.readsFrom(marketplace: AgentIntegration.codexPluginMarketplacePath(cliPath: tools.cliPath))
                ? L("Копия плагина в Codex от прошлой версии Mostik — обновите.", "Codex’s copy of the plugin is from an earlier Mostik — update it.")
                : L("Плагин читается из другой копии Mostik — обновите.", "The plugin is read from another copy of Mostik — update it.")
            button = L("Обновить…", "Update…")
        } else if done {
            hint = writable ? L("Подключено с записью: агент может дописывать заметки во встречи.", "Connected with write access: the agent can add notes to meetings.")
                            : L("Подключено плагином: агент видит историю, встречи и словарь.", "Connected by the plugin: the agent sees history, meetings and glossary.")
            button = L("Обновить…", "Update…")
        } else {
            hint = tools.codexCLIFound ? L("Mostik поставит плагин и покажет до этого, что изменится.", "Mostik installs the plugin and shows what changes first.")
                                       : L("Команда codex не найдена — Mostik подключит прежним способом и покажет файлы.", "The codex command wasn’t found — Mostik connects the old way and shows the files.")
            button = L("Подключить…", "Connect…")
        }
        let connected = (done && !tools.codexLegacy) || (legacyOnly && tools.codexLegacyCurrent && !tools.codexCLIFound)
        return FormRow(title: "Codex", hint: hint,
                       details: L("Агент получит доступ на чтение к вашим встречам и словарю и команду mostik. По MCP плагина заметки во встречи он не пишет; команда mostik в терминале запись не закрывает.",
                                  "The agent gets read access to your meetings and glossary, plus the mostik command. Over the plugin’s MCP it doesn’t write notes into meetings; the mostik terminal command doesn’t block writing.")
                           + " " + AgentIntegration.codexPluginDetails(),
                       status: connected ? Palette.accent : Palette.inkTertiary) {
            HStack(spacing: DS.Space.xs) {
                Button(tools.busy ? L("Подождите…", "Working…") : button) { tools.onPrepare(.codex) }
                    .disabled(tools.busy)
                    .buttonStyle(.mostik(.secondary, compact: true))
                // Чужой маркетплейс mostik — плагин mostik@mostik тоже чужой, его не снимаем.
                if plugin.state != .none && !plugin.foreignMarketplace {
                    Button(L("Отключить…", "Remove…")) { tools.onRemove(.codex) }
                        .disabled(tools.busy)
                        .buttonStyle(.mostik(.quiet, compact: true))
                }
            }
            if writable {
                if tools.codexLegacy && (tools.codexCLIFound || plugin.state != .none) {
                    FormNote(text: L("Запись открыта прежним блоком MCP. Переход на плагин его снимет, плагин встанет только на чтение.",
                                     "Writing is open via the old MCP block. Switching to the plugin removes it; the plugin installs read-only."))
                } else {
                    // Прежние версии регистрировали MCP с записью; молча не переписываем — вдруг это выбор.
                    FormNote(text: L("Чтобы оставить только чтение, добавьте \"--read-only\" в args раздела [mcp_servers.mostik] в ~/.codex/config.toml.",
                                     "To keep it read-only, add \"--read-only\" to args in the [mcp_servers.mostik] section of ~/.codex/config.toml."))
                }
            }
        }
    }

    /// Claude Desktop — пакет .mcpb (волна 5, решение 9): открыть в Claude Desktop, установку подтверждает пользователь.
    private var desktopRow: some View {
        FormRow(title: "Claude Desktop",
                hint: L("Встречи только на чтение; прочитанное уйдёт в облако Anthropic.", "Meetings, read-only; what Claude reads goes to Anthropic’s cloud."),
                details: AgentIntegration.claudeDesktopDetails()) {
            Button(L("Установить…", "Install…")) { tools.onOpenDesktop() }
                .buttonStyle(.mostik(.secondary, compact: true))
        }
    }

    /// Имена участников из календаря — агентам: подсказка на старте сессии и ответы MCP о календаре.
    private var attendeesToggle: some View {
        toggle(L("Показывать агентам имена участников встреч", "Show agents who attends your meetings"),
               s.includeAttendees ? L("Имена уйдут агенту и дальше в облако его модели.", "Names go to the agent and on to its model’s cloud.")
                                  : L("Выключено: о предстоящей встрече агент видит название и число участников.", "Off: for an upcoming meeting the agent sees the title and the number of attendees."),
               AgentIntegration.attendeesSettingDetails(),
               \.includeAttendees, warning: s.includeAttendees)
    }

    private var cliRow: some View {
        let command = AgentIntegration.symlinkCommand(cliPath: tools.cliPath)
        return VStack(alignment: .leading, spacing: 0) {
            FormRow(title: tools.cliLinked ? L("Команда mostik в терминале", "The mostik command in a terminal")
                                           : L("Команда mostik для терминала", "A mostik command for the terminal"),
                    hint: tools.cliLinked ? L("Готово: агенты читают историю и встречи.", "Ready: agents read your history and meetings.")
                                          : L("Выполните строку в терминале — Mostik сам не пишет.", "Run the line in a terminal; Mostik won’t do it itself."),
                    details: L("История, встречи, словарь и поиск в JSON для агентов: mostik spec покажет всё. Чтобы команда была в терминале, выполните в нём строку ниже — Mostik сам в систему не пишет.",
                               "History, meetings, glossary and search as JSON for agents: mostik spec lists everything. To get the command in a terminal, run the line below there — Mostik doesn’t write to the system itself."),
                    status: tools.cliLinked ? Palette.accent : Palette.inkTertiary) {
                Button(L("Скопировать", "Copy")) { copy(command) }
                    .buttonStyle(.mostik(.secondary, compact: true))
            }
            if !tools.cliLinked {
                codeLine(command).padding(.bottom, DS.Space.s)
            }
        }
    }

    private var hoursRow: some View {
        FormRow(title: L("Рабочие часы", "Working hours"),
                hint: L("Только в эти часы — подсказка агенту и уведомления о справке и предложениях.",
                        "The agent hint and notifications about briefs and suggestions come only in these hours.")) {
            HStack(spacing: DS.Space.xs) {
                StepperField(value: bind(\.workStart), range: 0...23) { L("с \($0):00", "from \($0):00") }
                StepperField(value: bind(\.workEnd), range: 1...24) { L("до \($0):00", "to \($0):00") }
            }
        }
    }

    private func codeLine(_ text: String) -> some View {
        Text(text)
            .font(TType.code)
            .foregroundStyle(Palette.inkSecondary)
            .textSelection(.enabled)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(DS.Space.s)
            .background(Palette.canvas, in: RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous))
    }

    private func toggle(_ title: String, _ hint: String, _ details: String?, _ keyPath: WritableKeyPath<AgentContextSettings, Bool>,
                        warning: Bool = false) -> some View {
        FormToggle(title: title, hint: hint, details: details, warning: warning, isOn: bind(keyPath))
    }

    private func bind<T>(_ keyPath: WritableKeyPath<AgentContextSettings, T>) -> Binding<T> {
        Binding(get: { s[keyPath: keyPath] }, set: { value in
            var settings = model.settings
            settings.agentContext[keyPath: keyPath] = value
            model.onUpdateSettings(settings)
        })
    }
}

/// Подтверждение установки: каждый файл, что именно в нём появится, куда ляжет копия прежнего.
struct AgentInstallSheet: View {
    let pending: AgentToolsModel.PendingPlan
    /// Хук передаёт участников встречи (`AgentContextSettings.includeAttendees`).
    var includeAttendees = false
    var onInstall: () -> Void
    var onCancel: () -> Void

    /// Переход: в плане есть снятие прежней установки (скилл в копию, хук, регистрация MCP).
    private var migrating: Bool {
        pending.plan.steps.contains { [.moveToBackup, .removeHook, .removeTomlBlock].contains($0.kind) || $0.arguments.starts(with: ["mcp", "remove"]) }
    }

    /// Прежний способ Codex: файлы пишет само приложение.
    private var writesFiles: Bool {
        pending.plan.steps.contains { [.writeFile, .mergeHook, .appendToml].contains($0.kind) }
    }

    /// «Отключить…»: только снятие плагина и маркетплейса.
    private var removing: Bool { pending.plan.removesPlugin }

    private var title: String {
        if pending.plan.target == .claudeCode {
            if removing { return L("Отключить плагин Mostik от Claude Code", "Remove the Mostik plugin from Claude Code") }
            return migrating ? L("Переход на плагин Claude Code", "Switching to the Claude Code plugin")
                             : L("Плагин Mostik для Claude Code", "The Mostik plugin for Claude Code")
        }
        if writesFiles { return L("Mostik для Codex", "Mostik for Codex") }
        if removing { return L("Отключить плагин Mostik от Codex", "Remove the Mostik plugin from Codex") }
        return migrating ? L("Переход на плагин Codex", "Switching to the Codex plugin")
                         : L("Плагин Mostik для Codex", "The Mostik plugin for Codex")
    }

    private var confirm: String {
        if writesFiles { return L("Записать", "Write") }
        if removing { return L("Отключить", "Remove") }
        return migrating ? L("Перейти", "Switch") : L("Подключить", "Connect")
    }

    /// Без ScrollView: шаги с короткими фрагментами помещаются, и лист виден целиком (переход — до шести шагов).
    private var stepList: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            ForEach(Array(pending.plan.steps.enumerated()), id: \.element.id) { index, step in
                item(index + 1, step)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            Text(title).font(TType.headline).foregroundStyle(Palette.ink)
            stepList
            ForEach(pending.notices, id: \.self) { notice in
                Text(notice)
                    .font(TType.callout).foregroundStyle(Palette.ink)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if removing {
                Text(pending.plan.target == .claudeCode
                     ? L("Claude Code уберёт плагин Mostik. Прежняя установка, если она есть, и чужие плагины не меняются.",
                         "Claude Code removes the Mostik plugin. An old setup, if any, and other plugins stay as they are.")
                     : L("Codex уберёт плагин и его копию. Прежняя установка, если она есть, и чужие плагины не меняются.",
                         "Codex removes the plugin and its copy. An old setup, if any, and other plugins stay as they are."))
                    .font(TType.callout).foregroundStyle(Palette.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                // Приватность (п. 3): прямо — что уходит агенту и что агент отправляет в облако.
                Text(AgentIntegration.privacyNotice(includeAttendees: includeAttendees))
                    .font(TType.callout).foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(DS.Space.s)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.canvas, in: RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous))
                Text(L("Другие записи в этих файлах, чужие хуки, серверы и плагины не меняются. Ближайшая встреча на старте сессии не передаётся — это включается в Настройках → Агенты, «Ближайшая встреча — агенту на старте».",
                       "Nothing else in these files changes, nor other hooks, servers or plugins. Your next meeting isn’t shared at session start; turn it on in Settings → Agents, “Your next meeting, to the agent at start”."))
                    .font(TType.callout).foregroundStyle(Palette.inkTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: DS.Space.xs) {
                Spacer()
                Button(L("Отмена", "Cancel"), action: onCancel)
                    .buttonStyle(.mostik(.quiet))
                    .keyboardShortcut(.cancelAction)
                Button(confirm, action: onInstall)
                    .buttonStyle(.mostikPrimary)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(DS.Space.l)
        .frame(width: 560)
        .background(Palette.surface)
    }

    private func item(_ number: Int, _ step: AgentInstallStep) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            Text("\(number)").font(TType.figure(12, .semibold)).foregroundStyle(Palette.inkTertiary).frame(width: 14)
            VStack(alignment: .leading, spacing: DS.Space.xxs) {
                Text(step.summary).font(TType.bodyStrong).foregroundStyle(Palette.ink)
                if step.kind == .manual {
                    Text(L("Выполните сами в Терминале — приложение эту команду не запускает:",
                           "Run it yourself in Terminal — the app doesn’t run this command:"))
                        .font(TType.callout).foregroundStyle(Palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if step.kind == .runCommand {
                    Text(L("Mostik выполнит команду:", "Mostik runs the command:"))
                        .font(TType.callout).foregroundStyle(Palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(tilde(step.path)).font(TType.code).foregroundStyle(Palette.inkSecondary)
                        .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                    Text(note(step)).font(TType.callout).foregroundStyle(Palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(alignment: .top, spacing: DS.Space.xs) {
                    Text(step.preview)
                        .font(TType.code)
                        .foregroundStyle(Palette.inkSecondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(DS.Space.s)
                        .background(Palette.canvas, in: RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous))
                    if step.kind == .manual {
                        Button(L("Скопировать", "Copy")) { copy(step.preview) }
                            .buttonStyle(.mostik(.secondary, compact: true))
                    }
                }
            }
        }
    }

    private func note(_ step: AgentInstallStep) -> String {
        let backup = pending.backups[step.path]
        switch step.kind {
        case .writeFile:
            return backup.map { L("Файл заменится, копия прежнего: ", "The file is replaced; old copy: ") + tilde($0) }
                ?? L("Новый файл.", "A new file.")
        case .mergeHook:
            return backup.map { L("Добавится запись ниже, прежняя запись Mostik заменится. Копия файла: ",
                                  "The entry below is added, an older Mostik entry is replaced. Copy of the file: ") + tilde($0) }
                ?? L("Файла нет — он будет создан с записью ниже.", "No file yet — it will be created with the entry below.")
        case .appendToml:
            return backup.map { L("Блок допишется в конец, если раздела mostik ещё нет. Копия файла: ",
                                  "The block is appended unless a mostik section exists. Copy of the file: ") + tilde($0) }
                ?? L("Файла нет — он будет создан с блоком ниже.", "No file yet — it will be created with the block below.")
        case .moveToBackup:
            return L("Папка не удаляется, а переносится в копию вне skills/ — так агент не увидит второй скилл:",
                     "The folder isn’t deleted but moved to a backup outside skills/, so the agent doesn’t see a second skill:")
        case .removeHook:
            return L("Уберётся только запись Mostik в разделе SessionStart, остальной текст файла останется как есть. Копия файла: ",
                     "Only Mostik’s entry in the SessionStart section is removed; the rest of the file stays as is. Copy of the file: ")
                + tilde(pending.backups[step.path] ?? "")
        case .removeTomlBlock:
            return L("Уберётся только блок [mcp_servers.mostik], который записал Mostik, с его меткой; чужие серверы, комментарии и записи Codex останутся. Копия файла: ",
                     "Only the [mcp_servers.mostik] block Mostik wrote, with its marker, is removed; other servers, comments and Codex’s entries stay. Copy of the file: ")
                + tilde(pending.backups[step.path] ?? "")
        case .manual, .runCommand:
            return ""
        }
    }

    private func tilde(_ path: String) -> String { NSString(string: path).abbreviatingWithTildeInPath }
}

@MainActor
private func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}
