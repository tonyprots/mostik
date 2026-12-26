import Foundation

/// Состояние плагина Mostik в Claude Code: по файлам самого Claude Code, без запуска `claude`.
/// `installed_plugins.json` — что поставлено, `settings.json` — включён ли (`enabledPlugins`) и настройка
/// `allow_notes` (`pluginConfigs`), `known_marketplaces.json` — откуда читается маркетплейс `mostik`.
public struct ClaudePluginStatus: Equatable, Sendable {
    public enum State: String, Sendable { case none, installed, disabled }
    public var state: State = .none
    /// Папка маркетплейса `mostik`, если он добавлен из папки.
    public var marketplacePath: String?
    /// Маркетплейс с именем `mostik` есть, но не из папки (чужой, из GitHub или по URL): его не трогаем.
    public var foreignMarketplace = false
    /// Настройка плагина `allow_notes`: MCP плагина пишет заметки. По умолчанию — нет.
    public var allowNotes = false

    public init(state: State = .none, marketplacePath: String? = nil, foreignMarketplace: Bool = false, allowNotes: Bool = false) {
        self.state = state; self.marketplacePath = marketplacePath
        self.foreignMarketplace = foreignMarketplace; self.allowNotes = allowNotes
    }

    /// Плагин стоит и читается из папки этого приложения (а не из старого места или другой сборки).
    public func isCurrent(marketplace expected: String) -> Bool {
        state == .installed && marketplacePath.map(Self.standard) == Self.standard(expected)
    }

    static func standard(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }
}

/// Прежняя установка для Claude Code (до волны 5): папка скилла, MCP в `.claude.json` и хук в `settings.json`.
/// Только записи Mostik: чужой сервер с именем `mostik` не считается и не трогается.
public struct ClaudeLegacyInstall: Equatable, Sendable {
    /// `<папка Claude>/skills/mostik`, если в ней наш `SKILL.md`.
    public var skillFolder: String?
    /// Регистрация MCP на уровне пользователя.
    public var mcpUser = false
    /// Папки проектов с регистрацией на уровне проекта (`claude mcp remove --scope local` из этой папки).
    public var mcpProjects: [String] = []
    /// Сервер `mostik`, который запускает не наш CLI: остаётся как есть.
    public var foreignMCP = false
    /// `settings.json` с нашим хуком SessionStart.
    public var hookFile: String?
    /// Хоть одна наша регистрация MCP без `--read-only` — запись заметок была выбрана явно.
    public var writable = false

    public init() {}

    public var isEmpty: Bool { skillFolder == nil && !mcpUser && mcpProjects.isEmpty && hookFile == nil }
}

/// Волна 5, решения 7 и 8: плагин — основной путь подключения Claude Code, переход с прежней установки
/// одной кнопкой. Команды `claude` запускает приложение (`AgentToolsController`); здесь — чистые функции.
public extension AgentIntegration {
    /// `mostik@mostik`: так плагин называется в `enabledPlugins` и `installed_plugins.json`.
    static var pluginID: String { "\(pluginName)@\(pluginMarketplace)" }
    /// Настройка плагина (`userConfig` в plugin.json): запись заметок по MCP. По умолчанию выключена.
    static let pluginNotesOption = "allow_notes"

    /// Папка настроек Claude Code: `CLAUDE_CONFIG_DIR` или `~/.claude`.
    static func claudeConfigDir(home: URL, environment: [String: String]) -> URL {
        if let dir = environment["CLAUDE_CONFIG_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: NSString(string: dir).expandingTildeInPath)
        }
        return home.appendingPathComponent(".claude")
    }

    /// `.claude.json` (регистрации MCP), который правит `claude mcp` при этом окружении.
    static func claudeStateFile(home: URL, environment: [String: String]) -> URL {
        claudeConfigFiles(home: home, environment: environment)[0]
    }

    // MARK: состояние плагина

    static func claudePluginStatus(settings: Data?, installed: Data?, marketplaces: Data?) -> ClaudePluginStatus {
        func object(_ data: Data?) -> [String: Any] {
            data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        }
        let settings = object(settings)
        var status = ClaudePluginStatus()
        // Считается только установка на уровне пользователя: `--scope local`/`project` пишет запись с `projectPath`,
        // а `enabledPlugins` — в настройки того проекта. Такой плагин в остальных проектах не виден.
        let entries = ((object(installed)["plugins"] as? [String: Any])?[pluginID] as? [Any] ?? []).filter { entry in
            let scope = (entry as? [String: Any])?["scope"] as? String
            return scope == nil || scope == "user"
        }
        let enabled = (settings["enabledPlugins"] as? [String: Any])?[pluginID]
        if !entries.isEmpty || isTrue(enabled) {
            status.state = enabled.map { isTrue($0) } == false ? .disabled : .installed
        }
        let known = object(marketplaces)[pluginMarketplace] as? [String: Any]
            ?? (settings["extraKnownMarketplaces"] as? [String: Any])?[pluginMarketplace] as? [String: Any]
        if let known {
            let source = known["source"] as? [String: Any] ?? [:]
            if source["source"] as? String == "directory", let path = source["path"] as? String {
                status.marketplacePath = path
            } else {
                status.foreignMarketplace = true
            }
        }
        let options = ((settings["pluginConfigs"] as? [String: Any])?[pluginID] as? [String: Any])?["options"] as? [String: Any]
        status.allowNotes = isTrue(options?[pluginNotesOption])
        return status
    }

    private static func isTrue(_ value: Any?) -> Bool {
        if let flag = value as? Bool { return flag }
        if let text = value as? String { return text.lowercased() == "true" }
        return false
    }

    // MARK: прежняя установка

    /// Наша ли регистрация MCP: команда — CLI `mostik` (в приложении или в PATH), первый аргумент — `mcp`.
    static func isOwnMCPEntry(_ entry: [String: Any]) -> Bool {
        guard let command = entry["command"] as? String,
              URL(fileURLWithPath: command).lastPathComponent == "mostik" else { return false }
        return (entry["args"] as? [Any])?.first as? String == "mcp"
    }

    /// Наш ли скилл: `SKILL.md` с `name: mostik` во frontmatter.
    static func isOwnSkill(_ text: String?) -> Bool {
        guard let text, text.hasPrefix("---") else { return false }
        let head = text.split(separator: "\n", omittingEmptySubsequences: false).prefix(12)
        return head.contains { $0.trimmingCharacters(in: .whitespaces) == "name: \(skillName)" }
    }

    static func claudeLegacy(configDir: URL, skillText: String?, stateJSON: Data?, settings: Data?) -> ClaudeLegacyInstall {
        var out = ClaudeLegacyInstall()
        if isOwnSkill(skillText) {
            out.skillFolder = configDir.appendingPathComponent("skills/\(skillName)").path
        }
        if let stateJSON, let root = (try? JSONSerialization.jsonObject(with: stateJSON)) as? [String: Any] {
            func entry(_ object: Any?) -> [String: Any]? {
                ((object as? [String: Any])?["mcpServers"] as? [String: Any])?[mcpName] as? [String: Any]
            }
            func note(_ server: [String: Any]) {
                let readOnly = ((server["args"] as? [Any]) ?? []).contains { ($0 as? String) == "--read-only" }
                out.writable = out.writable || !readOnly
            }
            if let server = entry(root) {
                if isOwnMCPEntry(server) { out.mcpUser = true; note(server) } else { out.foreignMCP = true }
            }
            for (project, value) in (root["projects"] as? [String: Any]) ?? [:] {
                guard let server = entry(value) else { continue }
                if isOwnMCPEntry(server) { out.mcpProjects.append(project); note(server) } else { out.foreignMCP = true }
            }
            out.mcpProjects.sort()
        }
        if hasHook(settings) {
            out.hookFile = configDir.appendingPathComponent("settings.json").path
        }
        return out
    }

    /// Убрать из `settings.json` только наши хуки SessionStart (`isOwnHook`); группа без хуков уходит целиком.
    /// Остальной текст файла не переписывается: вырезаются байты наших записей с их запятыми. Если вырезать
    /// не вышло (необычная разметка), файл пишется заново, как при установке хука. `nil` — нашего хука нет.
    static func removeOwnHooks(from data: Data) throws -> Data? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw MergeError.notJSONObject }
        guard hasHook(data) else { return nil }
        if root["hooks"] != nil, !(root["hooks"] is [String: Any]) { throw MergeError.hooksNotObject }
        let expected = withoutOwnHooks(root)
        if let cut = cutOwnHooks(data),
           let parsed = (try? JSONSerialization.jsonObject(with: cut)) as? [String: Any],
           NSDictionary(dictionary: parsed).isEqual(to: expected) {
            return cut
        }
        return try JSONSerialization.data(withJSONObject: expected, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// То же удаление на уровне объектов — эталон для проверки вырезания и запасной путь.
    private static func withoutOwnHooks(_ root: [String: Any]) -> [String: Any] {
        var root = root
        guard var hooks = root["hooks"] as? [String: Any], let entries = hooks["SessionStart"] as? [Any] else { return root }
        hooks["SessionStart"] = entries.compactMap { entry -> Any? in
            guard var group = entry as? [String: Any], let list = group["hooks"] as? [Any] else { return entry }
            let kept = list.filter { !isOwnHook($0) }
            if kept.count == list.count { return entry }
            if kept.isEmpty { return nil }
            group["hooks"] = kept
            return group
        }
        root["hooks"] = hooks
        return root
    }

    private static func cutOwnHooks(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        guard let root = JSONSpan.parse(bytes), let start = root.member("hooks")?.member("SessionStart"),
              let groups = start.elements else { return nil }
        func decoded(_ span: JSONSpan) -> Any? {
            try? JSONSerialization.jsonObject(with: Data(bytes[span.range]), options: .fragmentsAllowed)
        }
        var cuts: [Range<Int>] = []
        var droppedGroups = Set<Int>()
        for (index, group) in groups.enumerated() {
            guard let list = group.member("hooks"), let items = list.elements else { continue }
            let own = Set(items.indices.filter { isOwnHook(decoded(items[$0]) as Any) })
            if own.isEmpty { continue }
            if own.count == items.count { droppedGroups.insert(index) } else {
                cuts += JSONSpan.deletions(in: list, removing: own)
            }
        }
        cuts += JSONSpan.deletions(in: start, removing: droppedGroups)
        var out = bytes
        for cut in cuts.sorted(by: { $0.lowerBound > $1.lowerBound }) { out.removeSubrange(cut) }
        return Data(out)
    }

    // MARK: команды claude

    /// Где искать `claude`: приложение из Finder видит короткий PATH, поэтому — и привычные места установки.
    static func claudeCLICandidates(home: URL, environment: [String: String]) -> [String] {
        let dirs = (environment["PATH"] ?? "").split(separator: ":").map(String.init) + [
            home.appendingPathComponent(".local/bin").path,
            home.appendingPathComponent(".claude/local").path,
            "/opt/homebrew/bin", "/usr/local/bin",
            home.appendingPathComponent(".npm-global/bin").path,
            home.appendingPathComponent(".bun/bin").path,
            home.appendingPathComponent(".volta/bin").path,
        ]
        var seen = Set<String>()
        return dirs.filter { !$0.isEmpty && seen.insert($0).inserted }.map { $0 + "/claude" }
    }

    /// Окружение для запуска `claude`: папка самого CLI и Homebrew — в PATH (CLI на node ищет `node` там).
    static func claudeCommandEnvironment(base: [String: String], claudePath: String) -> [String: String] {
        var env = base
        let extra = [URL(fileURLWithPath: claudePath).deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        var seen = Set<String>()
        env["PATH"] = ((base["PATH"] ?? "").split(separator: ":").map(String.init) + extra)
            .filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ":")
        return env
    }

    static func pluginMarketplaceAddArguments(cliPath: String) -> [String] {
        ["plugin", "marketplace", "add", pluginMarketplacePath(cliPath: cliPath)]
    }

    /// Плагин ставится только на чтение: `allow_notes` не передаётся и при переходе с прежней регистрации
    /// с записью: прежние версии приложения сами регистрировали MCP без `--read-only`, это не выбор пользователя.
    static func pluginInstallArguments() -> [String] {
        ["plugin", "install", pluginID, "--scope", "user"]
    }

    static func mcpRemoveArguments(scope: String) -> [String] { ["mcp", "remove", "--scope", scope, mcpName] }

    /// Строка для показа и для Терминала: `claude` и аргументы в кавычках, где нужно.
    static func claudeCommandLine(_ arguments: [String], in directory: String = "") -> String {
        commandLine(program: "claude", arguments, in: directory)
    }

    /// Команда агента (`claude`, `codex`) с аргументами в кавычках, где нужно; `directory` — `cd` перед ней.
    static func commandLine(program: String, _ arguments: [String], in directory: String = "") -> String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_=@./")
        let words = arguments.map { $0.unicodeScalars.allSatisfy(safe.contains) && !$0.isEmpty ? $0 : shellQuote($0) }
        let line = ([program] + words).joined(separator: " ")
        return directory.isEmpty ? line : "cd \(shellQuote(directory)) && \(line)"
    }

    /// Куда перенести прежнюю папку скилла: вне `skills/`, иначе Claude Code нашёл бы копию как второй скилл.
    static func skillBackupPath(configDir: URL, now: Date) -> String {
        configDir.appendingPathComponent("mostik-backups/skills-\(skillName)-\(backupStamp(now))").path
    }

    static func backupStamp(_ now: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter.string(from: now)
    }

    /// План «Подключить…» / «Перейти на плагин» для Claude Code.
    ///
    /// Сначала ставится плагин, потом снимается прежняя установка: если `claude` не справился, ничего
    /// прежнего не тронуто и агент не остался без Mostik. Каждый шаг повторяем: при повторном нажатии
    /// шаги для уже сделанного не попадают в план. `claudePath == nil` — CLI не найден: команды
    /// становятся ручными, а прежняя установка не снимается, пока плагина нет.
    static func claudePluginPlan(configDir: URL, cliPath: String, claudePath: String?, status: ClaudePluginStatus,
                                 legacy: ClaudeLegacyInstall, now: Date) -> AgentInstallPlan {
        var steps: [AgentInstallStep] = []
        func command(_ arguments: [String], _ summary: String, in directory: String = "") {
            let line = claudeCommandLine(arguments, in: directory)
            steps.append(AgentInstallStep(kind: claudePath == nil ? .manual : .runCommand, path: directory,
                                          summary: summary, preview: line, arguments: arguments))
        }
        // Маркетплейс `mostik` не из папки — чужой: не перенаправляем его на себя и ничего не ставим.
        guard !status.foreignMarketplace else { return AgentInstallPlan(target: .claudeCode, steps: []) }
        let market = pluginMarketplacePath(cliPath: cliPath)
        if status.marketplacePath.map(ClaudePluginStatus.standard) != ClaudePluginStatus.standard(market) {
            command(pluginMarketplaceAddArguments(cliPath: cliPath),
                    UIText.pick("Маркетплейс Mostik из папки приложения", "The Mostik marketplace from the app folder"))
        }
        if status.state == .none {
            command(pluginInstallArguments(),
                    UIText.pick("Плагин mostik: скилл /mostik, MCP встреч и хук на старте сессии",
                                "The mostik plugin: the /mostik skill, the meetings MCP and the session-start hook"))
        } else if status.state == .disabled {
            command(["plugin", "enable", pluginID], UIText.pick("Включить плагин mostik", "Enable the mostik plugin"))
        }
        // Без CLI плагин не поставить — и прежнюю установку не снимаем, пока его нет.
        guard claudePath != nil || status.state != .none else { return AgentInstallPlan(target: .claudeCode, steps: steps) }
        if let folder = legacy.skillFolder {
            steps.append(AgentInstallStep(kind: .moveToBackup, path: folder,
                                          summary: UIText.pick("Прежний скилл /mostik — в копию", "The old /mostik skill, moved to a backup"),
                                          preview: "\(folder)\n→ \(skillBackupPath(configDir: configDir, now: now))",
                                          content: skillBackupPath(configDir: configDir, now: now)))
        }
        if legacy.mcpUser {
            command(mcpRemoveArguments(scope: "user"),
                    UIText.pick("Прежняя регистрация MCP mostik (уровень пользователя)", "The old mostik MCP registration (user level)"))
        }
        for project in legacy.mcpProjects {
            command(mcpRemoveArguments(scope: "local"),
                    UIText.pick("Прежняя регистрация MCP mostik в проекте", "The old mostik MCP registration in a project"),
                    in: project)
        }
        if let file = legacy.hookFile {
            steps.append(AgentInstallStep(kind: .removeHook, path: file,
                                          summary: UIText.pick("Прежний хук Mostik из settings.json", "The old Mostik hook in settings.json"),
                                          preview: "hooks → SessionStart → \"…/bin/mostik \(hookMarker)\""))
        }
        return AgentInstallPlan(target: .claudeCode, steps: steps)
    }

    /// План «Отключить…»: снять плагин и маркетплейс Mostik командами `claude`. Прежнюю установку не трогает.
    /// Маркетплейс `mostik` чужой — плагин `mostik@mostik` тоже не наш: план пустой.
    static func claudePluginRemovePlan(claudePath: String?, status: ClaudePluginStatus) -> AgentInstallPlan {
        guard !status.foreignMarketplace else { return AgentInstallPlan(target: .claudeCode, steps: [], removesPlugin: true) }
        var steps: [AgentInstallStep] = []
        func command(_ arguments: [String], _ summary: String) {
            steps.append(AgentInstallStep(kind: claudePath == nil ? .manual : .runCommand, path: "",
                                          summary: summary, preview: claudeCommandLine(arguments), arguments: arguments))
        }
        if status.state != .none {
            command(["plugin", "uninstall", pluginID, "--scope", "user"], UIText.pick("Убрать плагин mostik", "Remove the mostik plugin"))
        }
        if status.marketplacePath != nil {
            command(["plugin", "marketplace", "remove", pluginMarketplace],
                    UIText.pick("Убрать маркетплейс Mostik", "Remove the Mostik marketplace"))
        }
        return AgentInstallPlan(target: .claudeCode, steps: steps, removesPlugin: true)
    }

    /// Команда, чтобы выключить запись заметок у плагина (настройка `allow_notes`).
    static func pluginNotesOffCommand() -> String { pluginNotesCommand(on: false) }

    /// Команда, чтобы включить или выключить запись заметок у плагина.
    static func pluginNotesCommand(on: Bool) -> String {
        "echo '{\"\(pluginNotesOption)\":\"\(on)\"}' | claude plugin configure \(pluginID) --values-stdin"
    }

    /// Пояснение в листе перехода: прежняя регистрация открывала запись, плагин встанет только на чтение.
    /// `nil` — прежняя регистрация только читала или запись у плагина уже включена.
    static func migrationNotesNotice(legacy: ClaudeLegacyInstall, status: ClaudePluginStatus) -> String? {
        guard legacy.writable, !status.allowNotes else { return nil }
        return UIText.pick("Прежняя регистрация MCP разрешала запись заметок. Плагин встанет только на чтение. Если запись нужна, после перехода выполните в Терминале: ",
                           "The old MCP registration allowed writing notes. The plugin installs read-only. If you need writing, run this in Terminal after switching: ")
            + pluginNotesCommand(on: true)
    }

    /// Mostik не видит `CLAUDE_CONFIG_DIR` (приложение из Finder не получает переменные оболочки), а в `~/.claude`
    /// нет следов Claude Code: возможно, он настроен на другую папку, и плагин встанет не туда.
    static func claudeConfigDirWarning(environment: [String: String], homeClaudeJSONExists: Bool,
                                       defaultDirHasSettings: Bool) -> String? {
        if let dir = environment["CLAUDE_CONFIG_DIR"], !dir.isEmpty { return nil }
        guard !homeClaudeJSONExists && !defaultDirHasSettings else { return nil }
        return UIText.pick("В ~/.claude нет настроек Claude Code. Если он у вас работает с CLAUDE_CONFIG_DIR, Mostik эту переменную не видит и поставит плагин в ~/.claude — тогда выполните команды ниже в Терминале сами.",
                           "~/.claude has no Claude Code settings. If you run it with CLAUDE_CONFIG_DIR, Mostik can’t see that variable and installs the plugin into ~/.claude — then run the commands below in Terminal yourself.")
    }
}
