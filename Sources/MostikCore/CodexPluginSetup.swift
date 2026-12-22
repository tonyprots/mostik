import Foundation

/// Состояние плагина Mostik в Codex: по `config.toml` и кэшу плагинов Codex, без запуска `codex`.
/// `[marketplaces.mostik]` — откуда читается маркетплейс, `[plugins."mostik@mostik"]` — поставлен ли и включён,
/// `plugins/cache/mostik/mostik/<версия>` — копия плагина, которую Codex на самом деле загружает.
public struct CodexPluginStatus: Equatable, Sendable {
    public enum State: String, Sendable { case none, installed, disabled }
    public var state: State = .none
    /// Папка маркетплейса `mostik`, если он добавлен из локальной папки.
    public var marketplacePath: String?
    /// Маркетплейс `mostik` есть, но не локальный (Git, npm): его не трогаем.
    public var foreignMarketplace = false
    /// Копия плагина в кэше Codex отличается от плагина в этом приложении (или её нет):
    /// Codex читает копию, поэтому после обновления Mostik её надо переложить (`codex plugin add`).
    public var stale = false

    public init(state: State = .none, marketplacePath: String? = nil, foreignMarketplace: Bool = false, stale: Bool = false) {
        self.state = state; self.marketplacePath = marketplacePath
        self.foreignMarketplace = foreignMarketplace; self.stale = stale
    }

    /// Маркетплейс добавлен из папки этого приложения.
    public func readsFrom(marketplace expected: String) -> Bool {
        marketplacePath.map(ClaudePluginStatus.standard) == ClaudePluginStatus.standard(expected)
    }

    /// Плагин стоит, включён, читается из этого приложения и его копия в кэше свежая.
    public func isCurrent(marketplace expected: String) -> Bool {
        state == .installed && readsFrom(marketplace: expected) && !stale
    }
}

/// Прежняя установка для Codex (до плагина): папка скилла, хук в `hooks.json`, блок MCP в `config.toml`.
/// Только записи Mostik: чужой сервер с именем `mostik` не считается и не трогается.
public struct CodexLegacyInstall: Equatable, Sendable {
    /// `<CODEX_HOME>/skills/mostik`, если в ней наш `SKILL.md`.
    public var skillFolder: String?
    /// `hooks.json` с нашим хуком SessionStart.
    public var hookFile: String?
    /// `config.toml` с нашим разделом `[mcp_servers.mostik]`.
    public var mcpFile: String?
    /// Раздел `[mcp_servers.mostik]` есть, но он не наш (другая команда, нет метки): остаётся как есть.
    public var foreignMCP = false
    /// Наш раздел без `--read-only` — запись заметок была открыта.
    public var writable = false

    public init() {}

    public var isEmpty: Bool { skillFolder == nil && hookFile == nil && mcpFile == nil }
}

/// Плагин Codex — основной путь подключения Codex (как плагин Claude Code, волна 5). В ресурсах приложения —
/// локальный маркетплейс `integrations/codex-plugin/` с плагином `mostik`: скилл, MCP только на чтение
/// и хук на старте сессии. Codex копирует плагин в свой кэш, поэтому MCP и хук запускают `bin/mostik-app`
/// плагина, а он находит Mostik.app в «Программах»; копию после обновления приложения освежает `codex plugin add`.
public extension AgentIntegration {
    static let codexPluginFolder = "integrations/codex-plugin"
    /// Метка, которой приложение помечало свой блок MCP в `config.toml` (`appendCodexMCP`).
    static let codexMCPMarker = "# Mostik: MCP-сервер встреч и словаря (добавлено приложением Mostik)"

    /// `<ресурсы>/bin/mostik` → `<ресурсы>/integrations/codex-plugin`.
    static func codexPluginMarketplacePath(cliPath: String) -> String {
        URL(fileURLWithPath: cliPath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(codexPluginFolder).path
    }

    /// Папка плагина в маркетплейсе приложения.
    static func codexPluginSourcePath(cliPath: String) -> String {
        codexPluginMarketplacePath(cliPath: cliPath) + "/" + pluginName
    }

    /// Папка настроек Codex: `CODEX_HOME` или `~/.codex`.
    static func codexHome(home: URL, environment: [String: String]) -> URL {
        if let dir = environment["CODEX_HOME"], !dir.isEmpty {
            return URL(fileURLWithPath: NSString(string: dir).expandingTildeInPath)
        }
        return home.appendingPathComponent(".codex")
    }

    /// Где Codex держит копию плагина: `<CODEX_HOME>/plugins/cache/mostik/mostik/` (внутри — папка версии, у локального — `local`).
    static func codexPluginCacheDir(codexHome: URL) -> URL {
        codexHome.appendingPathComponent("plugins/cache/\(pluginMarketplace)/\(pluginName)")
    }

    // MARK: состояние

    /// `config` — текст `config.toml`; `cacheMatches` — копия плагина в кэше совпадает с плагином приложения
    /// (`nil` — копии нет).
    static func codexPluginStatus(config: String?, cacheMatches: Bool?) -> CodexPluginStatus {
        var status = CodexPluginStatus()
        let text = config ?? ""
        let market = ["marketplaces", pluginMarketplace]
        if TOMLLines.hasTable(text, market) {
            let type = TOMLLines.value(text, table: market, key: "source_type") as? String
            if type == "local", let path = TOMLLines.value(text, table: market, key: "source") as? String {
                status.marketplacePath = path
            } else {
                status.foreignMarketplace = true
            }
        }
        let plugin = ["plugins", pluginID]
        if TOMLLines.hasTable(text, plugin) {
            let enabled = TOMLLines.value(text, table: plugin, key: "enabled") as? Bool
            status.state = enabled == false ? .disabled : .installed
        }
        status.stale = status.state != .none && cacheMatches != true
        return status
    }

    /// Совпадает ли копия плагина в кэше Codex с плагином приложения: те же файлы, те же байты, тот же бит запуска.
    /// В `cacheDir` ищется любая папка версии; `nil` — копии нет.
    static func codexPluginCacheMatches(bundled: URL, cacheDir: URL, fileManager fm: FileManager = .default) -> Bool? {
        guard let versions = try? fm.contentsOfDirectory(atPath: cacheDir.path), !versions.isEmpty else { return nil }
        let want = pluginTree(bundled, fm)
        guard !want.isEmpty else { return false }
        return versions.sorted().contains { pluginTree(cacheDir.appendingPathComponent($0), fm) == want }
    }

    /// Файлы папки: относительный путь → содержимое и признак «исполняемый». `.DS_Store` не считается.
    private static func pluginTree(_ root: URL, _ fm: FileManager) -> [String: Data] {
        var out: [String: Data] = [:]
        let base = root.standardizedFileURL.resolvingSymlinksInPath().path
        guard let walker = fm.enumerator(atPath: base) else { return out }
        while let relative = walker.nextObject() as? String {
            let path = base + "/" + relative
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue,
                  !relative.hasSuffix(".DS_Store"), let data = fm.contents(atPath: path) else { continue }
            out[relative] = data + Data(fm.isExecutableFile(atPath: path) ? [1] : [0])
        }
        return out
    }

    /// Прежняя установка Codex. `skillText` — `<CODEX_HOME>/skills/mostik/SKILL.md`, `hooks` — `hooks.json`,
    /// `config` — `config.toml`.
    static func codexLegacy(codexHome: URL, skillText: String?, hooks: Data?, config: String?) -> CodexLegacyInstall {
        var out = CodexLegacyInstall()
        if isOwnSkill(skillText) {
            out.skillFolder = codexHome.appendingPathComponent("skills/\(skillName)").path
        }
        if hasHook(hooks) {
            out.hookFile = codexHome.appendingPathComponent("hooks.json").path
        }
        if let config, let block = codexMCPBlock(in: config) {
            if block.own {
                out.mcpFile = codexHome.appendingPathComponent("config.toml").path
                out.writable = !block.readOnly
            } else {
                out.foreignMCP = true
            }
        }
        return out
    }

    // MARK: блок MCP в config.toml

    struct CodexMCPBlock {
        /// Строки раздела (с подтаблицами `[mcp_servers.mostik.*]`) и наша метка над ним.
        var lines: Range<Int>
        var own: Bool
        var readOnly: Bool
    }

    /// Раздел `[mcp_servers.mostik]` в `config.toml`: где он, наш ли (метка приложения над ним или команда —
    /// CLI `mostik` с первым аргументом `mcp`) и есть ли `--read-only`. Хвостовые пустые строки и комментарии
    /// перед следующим заголовком к разделу не относятся: это обычно подпись следующего раздела.
    static func codexMCPBlock(in toml: String) -> CodexMCPBlock? {
        let lines = TOMLLines.lines(toml)
        let name = ["mcp_servers", mcpName]
        guard let start = lines.firstIndex(where: { if case .header(let path, false) = $0.kind { return path == name } else { return false } }) else {
            return nil
        }
        // Конец раздела: следующий заголовок, кроме подтаблиц этого сервера.
        var end = lines.count
        for index in (start + 1)..<lines.count {
            guard case .header(let path, _) = lines[index].kind else { continue }
            if path.count > name.count && Array(path.prefix(name.count)) == name { continue }
            end = index
            break
        }
        // Хвост из пустых строк и комментариев — не наш.
        var last = end
        while last > start + 1, lines[last - 1].kind == .blank || lines[last - 1].kind == .comment { last -= 1 }
        var first = start
        let marked = start > 0 && lines[start - 1].text.trimmingCharacters(in: .whitespaces) == codexMCPMarker
        if marked { first = start - 1 }

        // Значения только из самого раздела (не из подтаблиц): command и первый элемент args.
        var sectionEnd = last
        for index in (start + 1)..<last {
            if case .header = lines[index].kind { sectionEnd = index; break }
        }
        let body = lines[(start + 1)..<sectionEnd]
        let bodyText = body.map(\.text).joined(separator: "\n")
        let command = TOMLLines.value("[s]\n" + bodyText, table: ["s"], key: "command") as? String
        var readOnly = false
        var firstArg: String?
        var inArgs = false
        for line in body {
            let trimmed = line.text.trimmingCharacters(in: .whitespaces)
            if case .keyValue(let key) = line.kind { inArgs = key == ["args"] }
            else if case .continuation = line.kind {} else { inArgs = false }
            guard inArgs, !trimmed.hasPrefix("#") else { continue }
            var rest = Substring(trimmed)
            if case .keyValue = line.kind, let eq = rest.firstIndex(of: "=") { rest = rest[rest.index(after: eq)...] }
            while let quote = rest.firstIndex(where: { $0 == "\"" || $0 == "'" }) {
                guard let (value, after) = TOMLLines.string(rest[quote...]) else { break }
                if firstArg == nil { firstArg = value }
                if value == "--read-only" { readOnly = true }
                rest = after
            }
        }
        let ownCommand = (command.map { URL(fileURLWithPath: $0).lastPathComponent == "mostik" } ?? false) && firstArg == "mcp"
        return CodexMCPBlock(lines: first..<last, own: marked || ownCommand, readOnly: readOnly)
    }

    /// Убрать из `config.toml` только блок MCP, который записал Mostik: метку, заголовок `[mcp_servers.mostik]`,
    /// его ключи и подтаблицы. Чужие серверы, комментарии, переводы строк (в том числе CRLF) не меняются;
    /// на стыке остаётся не больше одной пустой строки. `nil` — нашего блока нет (или раздел чужой).
    static func removeCodexMCP(from toml: String) -> String? {
        guard let block = codexMCPBlock(in: toml), block.own else { return nil }
        var lines = TOMLLines.lines(toml)
        // Пустая строка, которую приложение ставило перед меткой, уходит вместе с блоком, если после
        // блока тоже пустая строка или конец файла — иначе пустые строки копились бы.
        var range = block.lines
        let before = range.lowerBound > 0 && lines[range.lowerBound - 1].kind == .blank
        let after = range.upperBound >= lines.count || lines[range.upperBound].kind == .blank
        if before && after { range = (range.lowerBound - 1)..<range.upperBound }
        lines.removeSubrange(range)
        return lines.map { $0.text + $0.ending }.joined()
    }

    // MARK: команды codex

    /// Где искать `codex`: PATH, привычные места установки и CLI внутри приложения ChatGPT (Codex для Mac).
    static func codexCLICandidates(home: URL, environment: [String: String]) -> [String] {
        let dirs = (environment["PATH"] ?? "").split(separator: ":").map(String.init) + [
            home.appendingPathComponent(".local/bin").path,
            "/opt/homebrew/bin", "/usr/local/bin",
            home.appendingPathComponent(".npm-global/bin").path,
            home.appendingPathComponent(".bun/bin").path,
            home.appendingPathComponent(".volta/bin").path,
            home.appendingPathComponent(".cargo/bin").path,
        ]
        var seen = Set<String>()
        return dirs.filter { !$0.isEmpty && seen.insert($0).inserted }.map { $0 + "/codex" }
            + ["/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"]
    }

    /// Строка для показа и для Терминала: `codex` и аргументы в кавычках, где нужно.
    static func codexCommandLine(_ arguments: [String]) -> String {
        commandLine(program: "codex", arguments)
    }

    static func codexPluginBackupPath(codexHome: URL, now: Date) -> String {
        codexHome.appendingPathComponent("mostik-backups/skills-\(skillName)-\(backupStamp(now))").path
    }

    /// План «Подключить…» / «Перейти на плагин» / «Обновить…» для Codex — устроен как `claudePluginPlan`:
    /// сначала плагин, потом снятие прежнего; каждый шаг повторяем; без `codex` команды ручные, а прежняя
    /// установка не снимается, пока плагина нет.
    static func codexPluginPlan(codexHome: URL, cliPath: String, codexPath: String?, status: CodexPluginStatus,
                                legacy: CodexLegacyInstall, now: Date) -> AgentInstallPlan {
        var steps: [AgentInstallStep] = []
        func command(_ arguments: [String], _ summary: String) {
            steps.append(AgentInstallStep(kind: codexPath == nil ? .manual : .runCommand, path: "",
                                          summary: summary, preview: codexCommandLine(arguments), arguments: arguments))
        }
        guard !status.foreignMarketplace else { return AgentInstallPlan(target: .codex, steps: []) }
        let market = codexPluginMarketplacePath(cliPath: cliPath)
        let moved = !status.readsFrom(marketplace: market)
        if moved {
            // Маркетплейс с тем же именем из другой копии приложения: Codex не переписывает источник, сначала снимаем.
            if status.marketplacePath != nil {
                command(["plugin", "marketplace", "remove", pluginMarketplace],
                        UIText.pick("Маркетплейс Mostik из прежней копии приложения", "The Mostik marketplace from an old copy of the app"))
            }
            command(["plugin", "marketplace", "add", market],
                    UIText.pick("Маркетплейс Mostik из папки приложения", "The Mostik marketplace from the app folder"))
        }
        if status.state != .installed || status.stale || moved {
            command(["plugin", "add", pluginID],
                    status.state == .none
                        ? UIText.pick("Плагин mostik: скилл mostik, MCP встреч и хук на старте сессии",
                                      "The mostik plugin: the mostik skill, the meetings MCP and the session-start hook")
                        : UIText.pick("Плагин mostik — свежая копия из этого приложения",
                                      "The mostik plugin, a fresh copy from this app"))
        }
        guard codexPath != nil || status.state != .none else { return AgentInstallPlan(target: .codex, steps: steps) }
        if let folder = legacy.skillFolder {
            let backup = codexPluginBackupPath(codexHome: codexHome, now: now)
            steps.append(AgentInstallStep(kind: .moveToBackup, path: folder,
                                          summary: UIText.pick("Прежний скилл mostik — в копию", "The old mostik skill, moved to a backup"),
                                          preview: "\(folder)\n→ \(backup)", content: backup))
        }
        if let file = legacy.hookFile {
            steps.append(AgentInstallStep(kind: .removeHook, path: file,
                                          summary: UIText.pick("Прежний хук Mostik из hooks.json", "The old Mostik hook in hooks.json"),
                                          preview: "hooks → SessionStart → \"…/bin/mostik \(hookMarker)\""))
        }
        if let file = legacy.mcpFile {
            steps.append(AgentInstallStep(kind: .removeTomlBlock, path: file,
                                          summary: UIText.pick("Прежний блок MCP mostik из config.toml", "The old mostik MCP block in config.toml"),
                                          preview: "[mcp_servers.\(mcpName)]"))
        }
        return AgentInstallPlan(target: .codex, steps: steps)
    }

    /// План «Отключить…»: снять плагин и маркетплейс Mostik командами `codex`. Прежнюю установку не трогает.
    /// Маркетплейс `mostik` чужой — плагин `mostik@mostik` тоже не наш: план пустой.
    static func codexPluginRemovePlan(codexPath: String?, status: CodexPluginStatus) -> AgentInstallPlan {
        guard !status.foreignMarketplace else { return AgentInstallPlan(target: .codex, steps: [], removesPlugin: true) }
        var steps: [AgentInstallStep] = []
        func command(_ arguments: [String], _ summary: String) {
            steps.append(AgentInstallStep(kind: codexPath == nil ? .manual : .runCommand, path: "",
                                          summary: summary, preview: codexCommandLine(arguments), arguments: arguments))
        }
        if status.state != .none {
            command(["plugin", "remove", pluginID], UIText.pick("Убрать плагин mostik", "Remove the mostik plugin"))
        }
        if status.marketplacePath != nil {
            command(["plugin", "marketplace", "remove", pluginMarketplace],
                    UIText.pick("Убрать маркетплейс Mostik", "Remove the Mostik marketplace"))
        }
        return AgentInstallPlan(target: .codex, steps: steps, removesPlugin: true)
    }

    /// Пояснение в листе перехода: прежний блок MCP открывал запись заметок, плагин встанет только на чтение.
    static func codexMigrationNotesNotice(legacy: CodexLegacyInstall) -> String? {
        guard legacy.writable else { return nil }
        return UIText.pick("Прежний блок MCP разрешал запись заметок. MCP плагина только читает; заметку по-прежнему можно добавить командой mostik meetings note.",
                           "The old MCP block allowed writing notes. The plugin’s MCP is read-only; you can still add a note with the mostik meetings note command.")
    }

    /// Codex из Finder не видит `CODEX_HOME`: если в `~/.codex` нет `config.toml`, Codex может жить в другой папке.
    static func codexHomeWarning(environment: [String: String], defaultConfigExists: Bool) -> String? {
        if let dir = environment["CODEX_HOME"], !dir.isEmpty { return nil }
        guard !defaultConfigExists else { return nil }
        return UIText.pick("В ~/.codex нет config.toml. Если Codex у вас работает с CODEX_HOME, Mostik эту переменную не видит и поставит плагин в ~/.codex — тогда выполните команды ниже в Терминале сами.",
                           "~/.codex has no config.toml. If you run Codex with CODEX_HOME, Mostik can’t see that variable and installs the plugin into ~/.codex — then run the commands below in Terminal yourself.")
    }

    /// Плагин находит Mostik.app только в /Applications и ~/Applications: из другого места MCP и хук не запустятся.
    static func codexAppLocationWarning(bundlePath: String, home: URL) -> String? {
        // Отладочная сборка без .app: плагин найдёт установленный Mostik.app, если он есть, — не пугаем.
        guard bundlePath.hasSuffix(".app") else { return nil }
        let app = URL(fileURLWithPath: bundlePath).standardizedFileURL
        let parent = app.deletingLastPathComponent().path
        let ok = ["/Applications", home.appendingPathComponent("Applications").standardizedFileURL.path]
        if app.lastPathComponent == "Mostik.app" && ok.contains(parent) { return nil }
        return UIText.pick("Плагин Codex ищет Mostik.app в «Программах» (/Applications или ~/Applications). Это приложение запущено из другого места — перенесите его туда, иначе MCP плагина не запустится.",
                           "The Codex plugin looks for Mostik.app in Applications (/Applications or ~/Applications). This app runs from elsewhere — move it there, or the plugin’s MCP won’t start.")
    }

    /// Пояснение к строке Codex: что ставит плагин и как устроен переход с прежней установки.
    static func codexPluginDetails() -> String {
        UIText.pick(
            "Mostik ставит плагин командой codex: скилл mostik, MCP-сервер встреч только на чтение и хук на старте сессии. Codex держит копию плагина у себя, и Mostik освежает её после своего обновления. Если Codex уже подключён прежним способом, кнопка «Перейти на плагин…» сначала поставит плагин, а потом уберёт только записи Mostik: папку ~/.codex/skills/mostik перенесёт в копию, уберёт хук Mostik из ~/.codex/hooks.json и блок [mcp_servers.mostik] из ~/.codex/config.toml, сохранив копии файлов. Чужие серверы, хуки и комментарии не меняются. Хук плагина Codex запустит после того, как вы доверите его в /hooks.",
            "Mostik installs the plugin with the codex command: the mostik skill, the read-only meetings MCP server and the session-start hook. Codex keeps its own copy of the plugin, and Mostik refreshes it after an update. If Codex is connected the old way, Switch to plugin… first installs the plugin, then removes only Mostik’s entries: it moves the ~/.codex/skills/mostik folder to a backup, removes the Mostik hook from ~/.codex/hooks.json and the [mcp_servers.mostik] block from ~/.codex/config.toml, keeping copies of the files. Other servers, hooks and comments stay as they are. Codex runs the plugin’s hook once you trust it in /hooks.")
    }
}
