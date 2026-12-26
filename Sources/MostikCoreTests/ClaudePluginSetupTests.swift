import Foundation
import MostikCore

/// Волна 5, решения 7–9: плагин Claude Code как основной путь, переход с прежней установки, пакет .mcpb.
/// Все конфиги синтетические; чужие хуки, серверы и проекты в них выдуманы.
func runClaudePluginSetupTests() {
    let cli = "/Applications/Mostik App.app/Contents/Resources/bin/mostik"
    let market = "/Applications/Mostik App.app/Contents/Resources/integrations/claude-plugin"
    let config = URL(fileURLWithPath: "/Users/demo/.claude")
    let now = Date(timeIntervalSince1970: 1_797_000_000)
    func data(_ text: String) -> Data { Data(text.utf8) }
    /// Текст после снятия хука; `nil` — нечего снимать или ошибка.
    func cut(_ text: String) -> String? {
        guard let out = try? AgentIntegration.removeOwnHooks(from: data(text)) else { return nil }
        return String(data: out, encoding: .utf8)
    }

    // MARK: папки Claude Code
    do {
        let home = URL(fileURLWithPath: "/Users/demo")
        equal(AgentIntegration.claudeConfigDir(home: home, environment: [:]).path, "/Users/demo/.claude")
        equal(AgentIntegration.claudeConfigDir(home: home, environment: ["CLAUDE_CONFIG_DIR": "/cfg"]).path, "/cfg")
        equal(AgentIntegration.claudeStateFile(home: home, environment: [:]).path, "/Users/demo/.claude.json")
        equal(AgentIntegration.claudeStateFile(home: home, environment: ["CLAUDE_CONFIG_DIR": "/cfg"]).path, "/cfg/.claude.json")
        equal(AgentIntegration.pluginID, "mostik@mostik")
    }

    // MARK: состояние плагина по файлам Claude Code
    do {
        equal(AgentIntegration.claudePluginStatus(settings: nil, installed: nil, marketplaces: nil), ClaudePluginStatus(), "ничего нет")
        let installed = data(#"{"version": 2, "plugins": {"mostik@mostik": [{"scope": "user", "installPath": "/x"}], "other@else": []}}"#)
        let known = data(#"{"mostik": {"source": {"source": "directory", "path": "\#(market)"}, "installLocation": "\#(market)"}}"#)
        var status = AgentIntegration.claudePluginStatus(settings: data(#"{"enabledPlugins": {"mostik@mostik": true}}"#),
                                                         installed: installed, marketplaces: known)
        equal(status.state, .installed)
        equal(status.marketplacePath, market)
        check(status.isCurrent(marketplace: market), "читается из этого приложения")
        check(status.isCurrent(marketplace: market + "/"), "путь сравнивается без хвостового слэша")
        check(!status.isCurrent(marketplace: "/Users/demo/Downloads/Mostik.app/Contents/Resources/integrations/claude-plugin"),
              "другая копия приложения — обновить маркетплейс")
        check(!status.allowNotes, "запись по умолчанию закрыта")

        status = AgentIntegration.claudePluginStatus(
            settings: data(#"{"enabledPlugins": {"mostik@mostik": false}, "pluginConfigs": {"mostik@mostik": {"options": {"allow_notes": true}}}}"#),
            installed: installed, marketplaces: known)
        equal(status.state, .disabled, "выключен в Claude Code")
        check(status.allowNotes, "allow_notes из pluginConfigs")
        check(!status.isCurrent(marketplace: market), "выключенный — не «подключено»")

        status = AgentIntegration.claudePluginStatus(settings: nil, installed: nil,
                                                     marketplaces: data(#"{"mostik": {"source": {"source": "github", "repo": "someone/mostik"}}}"#))
        check(status.foreignMarketplace, "чужой маркетплейс с тем же именем")
        equal(status.state, .none)

        // Маркетплейс из settings.json, если known_marketplaces.json ещё не записан.
        status = AgentIntegration.claudePluginStatus(
            settings: data(#"{"extraKnownMarketplaces": {"mostik": {"source": {"source": "directory", "path": "/m"}}}, "pluginConfigs": {"mostik@mostik": {"options": {"allow_notes": "true"}}}}"#),
            installed: nil, marketplaces: nil)
        equal(status.marketplacePath, "/m")
        check(status.allowNotes, "строка true — тоже да")
        equal(AgentIntegration.claudePluginStatus(settings: data("not json"), installed: data("[]"), marketplaces: data("{")), ClaudePluginStatus(),
              "битые файлы — как будто плагина нет")

        // Плагин поставлен только в одном проекте (`--scope local`): для остальных проектов его нет.
        let localOnly = data(#"{"version": 2, "plugins": {"mostik@mostik": [{"scope": "local", "projectPath": "/Users/demo/code/a", "installPath": "/x"}]}}"#)
        status = AgentIntegration.claudePluginStatus(settings: data("{}"), installed: localOnly, marketplaces: known)
        equal(status.state, .none, "local-установка — не «подключено»")
        check(!status.isCurrent(marketplace: market))
        var withLegacy = ClaudeLegacyInstall()
        withLegacy.mcpUser = true
        let localPlan = AgentIntegration.claudePluginPlan(configDir: config, cliPath: cli, claudePath: "/bin/claude", status: status,
                                                          legacy: withLegacy, now: now)
        equal(localPlan.steps.map(\.arguments), [["plugin", "install", "mostik@mostik", "--scope", "user"], ["mcp", "remove", "--scope", "user", "mostik"]],
              "сначала установка на уровне пользователя, потом снятие прежнего")
        let projectAndUser = data(#"{"plugins": {"mostik@mostik": [{"scope": "project", "projectPath": "/p"}, {"scope": "user"}]}}"#)
        equal(AgentIntegration.claudePluginStatus(settings: nil, installed: projectAndUser, marketplaces: known).state, .installed)
    }

    // MARK: прежняя установка
    do {
        let skill = "---\nname: mostik\ndescription: Meeting brief…\n---\n\n# Mostik\n"
        check(AgentIntegration.isOwnSkill(skill))
        check(!AgentIntegration.isOwnSkill("---\nname: mostik-fork\n---\n"), "чужой скилл с похожим именем")
        check(!AgentIntegration.isOwnSkill("# Mostik\nname: mostik\n"), "без frontmatter")
        check(!AgentIntegration.isOwnSkill(nil))

        check(AgentIntegration.isOwnMCPEntry(["command": cli, "args": ["mcp", "--read-only"]]))
        check(AgentIntegration.isOwnMCPEntry(["command": "/Users/demo/.local/bin/mostik", "args": ["mcp"]]), "через симлинк в PATH")
        check(!AgentIntegration.isOwnMCPEntry(["command": "npx", "args": ["mostik-server"]]), "чужой сервер с именем mostik")
        check(!AgentIntegration.isOwnMCPEntry(["command": cli, "args": ["meetings"]]))

        let state = data("""
        {"mcpServers": {"mostik": {"type": "stdio", "command": "\(cli)", "args": ["mcp", "--read-only"]}, "github": {"command": "gh"}},
         "projects": {"/Users/demo/code/b": {"mcpServers": {"mostik": {"command": "\(cli)", "args": ["mcp"]}}},
                      "/Users/demo/code/a": {"mcpServers": {"mostik": {"command": "uvx", "args": ["someone-elses-mostik"]}}},
                      "/Users/demo/code/c": {"mcpServers": {}}}}
        """)
        let settings = try? AgentIntegration.mergeHook(into: data(#"{"model": "opus"}"#), cliPath: cli)
        let legacy = AgentIntegration.claudeLegacy(configDir: config, skillText: skill, stateJSON: state, settings: settings)
        equal(legacy.skillFolder, "/Users/demo/.claude/skills/mostik")
        check(legacy.mcpUser, "регистрация пользователя")
        equal(legacy.mcpProjects, ["/Users/demo/code/b"], "только проект с нашим сервером")
        check(legacy.foreignMCP, "чужой mostik замечен и не попал в снятие")
        check(legacy.writable, "в проекте регистрация без --read-only")
        equal(legacy.hookFile, "/Users/demo/.claude/settings.json")
        check(!legacy.isEmpty)
        check(AgentIntegration.claudeLegacy(configDir: config, skillText: nil, stateJSON: data(#"{"mcpServers": {}}"#), settings: data("{}")).isEmpty,
              "ничего прежнего")
    }

    // MARK: хук из settings.json — вырезается только наш, остальной текст байт в байт
    do {
        let ours = """
              {
                "matcher": "startup",
                "hooks": [
                  {
                    "command": "'\(cli)' hook session-start",
                    "timeout": 5,
                    "type": "command"
                  }
                ]
              }
        """
        let head = """
        {
          "model" : "opus",
          "env": {"PATH_EXTRA": "\\/opt\\/tools", "RATIO": 1.50, "EMOJI": "\\u00e9"},
          "hooks": {
            "SessionStart": [
              { "matcher": "startup", "hooks": [ {"type":"command","command":"/usr/local/bin/other-tool start","timeout":10} ] }
        """
        let tail = """

            ],
            "Stop": [{"hooks":[{"type":"command","command":"say done"}]}]
          },
          "permissions": {"allow": ["Bash(ls:*)"]}
        }

        """
        let fixture = head + ",\n" + ours + tail
        equal(cut(fixture), head + tail,
              "наш хук и его запятая вырезаны, чужое байт в байт (экранирование, 1.50, порядок ключей)")
        do {
            let again = try AgentIntegration.removeOwnHooks(from: data(head + tail))
            check(again == nil, "повторно — нечего убирать")
        } catch { check(false, "повторно — без ошибки") }

        // Наша группа первой: запятая уходит вместе с ней.
        let first = "{\"hooks\": {\"SessionStart\": [\n" + ours + ",\n    {\"hooks\": [{\"command\": \"other\"}]}\n]}}"
        equal(cut(first),
              "{\"hooks\": {\"SessionStart\": [\n      {\"hooks\": [{\"command\": \"other\"}]}\n]}}",
              "отступ первого элемента остаётся за следующим")

        // Общая группа: наш хук рядом с чужим — уходит только наш, группа остаётся.
        let shared = #"{"hooks": {"SessionStart": [{"matcher": "startup", "hooks": [{"command": "echo hi"}, {"command": "/x/bin/mostik hook session-start"}, {"command": "echo bye"}]}]}}"#
        equal(cut(shared),
              #"{"hooks": {"SessionStart": [{"matcher": "startup", "hooks": [{"command": "echo hi"}, {"command": "echo bye"}]}]}}"#)

        // Только наш — остаётся пустой список, ключи вокруг целы.
        let only = #"{"a": 1, "hooks": {"SessionStart": [ {"hooks": [{"command": "/x/bin/mostik hook session-start"}]} ], "Stop": []}}"#
        equal(cut(only),
              #"{"a": 1, "hooks": {"SessionStart": [], "Stop": []}}"#)

        // Наш хук в двух группах сразу.
        let twice = #"{"hooks": {"SessionStart": [{"hooks": [{"command": "/a/mostik hook session-start"}]}, {"hooks": [{"command": "keep"}]}, {"hooks": [{"command": "/b/mostik hook session-start"}]}]}}"#
        equal(cut(twice),
              #"{"hooks": {"SessionStart": [{"hooks": [{"command": "keep"}]}]}}"#)

        // Установка, затем снятие: смысл файла возвращается к исходному.
        let original = data(#"{"hooks": {"SessionStart": [{"hooks": [{"command": "keep"}]}]}, "theme": "light"}"#)
        if let merged = try? AgentIntegration.mergeHook(into: original, cliPath: cli),
           let removed = try? AgentIntegration.removeOwnHooks(from: merged),
           let a = try? JSONSerialization.jsonObject(with: removed) as? NSDictionary,
           let b = try? JSONSerialization.jsonObject(with: original) as? NSDictionary {
            check(a.isEqual(b), "merge → remove возвращает исходный смысл")
        } else {
            check(false, "merge → remove")
        }

        var threw = false
        do { _ = try AgentIntegration.removeOwnHooks(from: data("[1, 2]")) } catch { threw = true }
        check(threw, "не объект JSON — не трогаем")
        threw = false
        do { _ = try AgentIntegration.removeOwnHooks(from: data(#"{"hooks": [] }"#)) } catch { threw = true }
        check(!threw, "hooks не объект и нашего хука нет — просто nil")
    }

    // MARK: план «Подключить…» / «Перейти на плагин»
    do {
        let claude = "/Users/demo/.local/bin/claude"
        let none = ClaudePluginStatus()
        let current = ClaudePluginStatus(state: .installed, marketplacePath: market)
        var legacy = ClaudeLegacyInstall()

        var plan = AgentIntegration.claudePluginPlan(configDir: config, cliPath: cli, claudePath: claude, status: none, legacy: legacy, now: now)
        equal(plan.steps.map(\.kind), [.runCommand, .runCommand], "свежая установка — две команды claude")
        equal(plan.steps.map(\.arguments), [["plugin", "marketplace", "add", market], ["plugin", "install", "mostik@mostik", "--scope", "user"]])
        equal(plan.steps[0].preview, "claude plugin marketplace add '\(market)'")
        check(AgentIntegration.claudePluginPlan(configDir: config, cliPath: cli, claudePath: claude, status: current, legacy: legacy, now: now).steps.isEmpty,
              "уже стоит из этого приложения — делать нечего")
        // Плагин стоит, осталась только прежняя регистрация MCP: план из одних `mcp remove` — это переход, не «Отключить…».
        var mcpOnly = ClaudeLegacyInstall()
        mcpOnly.mcpUser = true
        let leftover = AgentIntegration.claudePluginPlan(configDir: config, cliPath: cli, claudePath: claude, status: current, legacy: mcpOnly, now: now)
        equal(leftover.steps.map(\.arguments), [["mcp", "remove", "--scope", "user", "mostik"]])
        check(!leftover.removesPlugin, "переход Claude из одних mcp remove не помечен как снятие плагина")

        // «Отключить…» — как у Codex: только плагин и маркетплейс Mostik, чужое не трогаем.
        let remove = AgentIntegration.claudePluginRemovePlan(claudePath: claude, status: current)
        equal(remove.steps.map(\.arguments), [["plugin", "uninstall", "mostik@mostik", "--scope", "user"], ["plugin", "marketplace", "remove", "mostik"]])
        check(remove.removesPlugin && remove.target == .claudeCode, "план «Отключить…» помечен как снятие")
        check(AgentIntegration.claudePluginRemovePlan(claudePath: nil, status: current).steps.allSatisfy { $0.kind == .manual }, "без claude — команды для Терминала")
        check(AgentIntegration.claudePluginRemovePlan(claudePath: claude, status: none).steps.isEmpty, "не стоит — снимать нечего")
        check(AgentIntegration.claudePluginRemovePlan(claudePath: claude, status: ClaudePluginStatus(state: .installed, foreignMarketplace: true)).steps.isEmpty,
              "чужой плагин не снимаем")

        legacy.skillFolder = "/Users/demo/.claude/skills/mostik"
        legacy.mcpUser = true
        legacy.mcpProjects = ["/Users/demo/code/b"]
        legacy.hookFile = "/Users/demo/.claude/settings.json"
        legacy.writable = true
        plan = AgentIntegration.claudePluginPlan(configDir: config, cliPath: cli, claudePath: claude, status: none, legacy: legacy, now: now)
        equal(plan.steps.map(\.kind), [.runCommand, .runCommand, .moveToBackup, .runCommand, .runCommand, .removeHook],
              "сначала плагин, потом снятие прежнего")
        equal(plan.steps[1].arguments, ["plugin", "install", "mostik@mostik", "--scope", "user"],
              "запись из прежней регистрации не переносится: плагин только на чтение")
        check(!plan.steps.contains { $0.arguments.contains("--config") }, "allow_notes при переходе не ставится")
        let saved = UIText.isRussian
        for ru in [true, false] {
            UIText.isRussian = ru
            let notice = AgentIntegration.migrationNotesNotice(legacy: legacy, status: none) ?? ""
            check(notice.contains(ru ? "только на чтение" : "read-only") && notice.contains(AgentIntegration.pluginNotesCommand(on: true)),
                  "пояснение о записи с командой: \(notice)")
        }
        UIText.isRussian = saved
        check(AgentIntegration.pluginNotesCommand(on: true).hasPrefix(#"echo '{"allow_notes":"true"}' | claude plugin configure"#))
        check(AgentIntegration.migrationNotesNotice(legacy: legacy, status: ClaudePluginStatus(state: .installed, allowNotes: true)) == nil,
              "запись у плагина уже включена — пояснять нечего")
        var readOnlyLegacy = legacy
        readOnlyLegacy.writable = false
        check(AgentIntegration.migrationNotesNotice(legacy: readOnlyLegacy, status: none) == nil)
        let backup = plan.steps[2].content ?? ""
        check(backup.hasPrefix("/Users/demo/.claude/mostik-backups/skills-mostik-") && !backup.contains("/skills/"),
              "копия скилла вне skills/, иначе Claude Code увидит второй скилл: \(backup)")
        equal(plan.steps[3].arguments, ["mcp", "remove", "--scope", "user", "mostik"])
        equal(plan.steps[4].arguments, ["mcp", "remove", "--scope", "local", "mostik"])
        equal(plan.steps[4].path, "/Users/demo/code/b", "проектная регистрация снимается из папки проекта")
        equal(plan.steps[4].preview, "cd '/Users/demo/code/b' && claude mcp remove --scope local mostik")
        equal(plan.steps[5].path, "/Users/demo/.claude/settings.json")

        // Плагин уже стоит (повторное нажатие после сбоя на середине): только оставшееся снятие.
        plan = AgentIntegration.claudePluginPlan(configDir: config, cliPath: cli, claudePath: claude,
                                                 status: ClaudePluginStatus(state: .installed, marketplacePath: market, allowNotes: true),
                                                 legacy: legacy, now: now)
        equal(plan.steps.map(\.kind), [.moveToBackup, .runCommand, .runCommand, .removeHook])

        // Без CLI: команды становятся ручными, а прежнее не снимается, пока плагина нет.
        plan = AgentIntegration.claudePluginPlan(configDir: config, cliPath: cli, claudePath: nil, status: none, legacy: legacy, now: now)
        equal(plan.steps.map(\.kind), [.manual, .manual])
        plan = AgentIntegration.claudePluginPlan(configDir: config, cliPath: cli, claudePath: nil, status: current, legacy: legacy, now: now)
        equal(plan.steps.map(\.kind), [.moveToBackup, .manual, .manual, .removeHook], "файлы снимает приложение, MCP — команда для Терминала")

        // Выключен — включить; другая копия приложения — перенаправить маркетплейс; чужой маркетплейс — ничего.
        plan = AgentIntegration.claudePluginPlan(configDir: config, cliPath: cli, claudePath: claude,
                                                 status: ClaudePluginStatus(state: .disabled, marketplacePath: market), legacy: .init(), now: now)
        equal(plan.steps.map(\.arguments), [["plugin", "enable", "mostik@mostik"]])
        plan = AgentIntegration.claudePluginPlan(configDir: config, cliPath: cli, claudePath: claude,
                                                 status: ClaudePluginStatus(state: .installed, marketplacePath: "/old/Mostik.app/Contents/Resources/integrations/claude-plugin"),
                                                 legacy: .init(), now: now)
        equal(plan.steps.map(\.arguments), [["plugin", "marketplace", "add", market]])
        check(AgentIntegration.claudePluginPlan(configDir: config, cliPath: cli, claudePath: claude,
                                                status: ClaudePluginStatus(foreignMarketplace: true), legacy: legacy, now: now).steps.isEmpty,
              "чужой маркетплейс mostik не перенаправляем")
    }

    // MARK: запуск claude
    do {
        let home = URL(fileURLWithPath: "/Users/demo")
        let candidates = AgentIntegration.claudeCLICandidates(home: home, environment: ["PATH": "/usr/bin:/Users/demo/.local/bin"])
        equal(candidates.first, "/usr/bin/claude")
        check(candidates.contains("/Users/demo/.local/bin/claude") && candidates.contains("/opt/homebrew/bin/claude"))
        equal(candidates.count, Set(candidates).count, "без повторов")
        let env = AgentIntegration.claudeCommandEnvironment(base: ["PATH": "/usr/bin", "HOME": "/Users/demo"], claudePath: "/Users/demo/.local/bin/claude")
        equal(env["PATH"], "/usr/bin:/Users/demo/.local/bin:/opt/homebrew/bin:/usr/local/bin:/bin")
        equal(env["HOME"], "/Users/demo")
        equal(AgentIntegration.claudeCommandLine(["plugin", "install", "mostik@mostik", "--config", "allow_notes=true"]),
              "claude plugin install mostik@mostik --config allow_notes=true")
        equal(AgentIntegration.claudeCommandLine(["mcp", "remove", "it's"], in: "/a b"), "cd '/a b' && claude mcp remove 'it'\\''s'")
        check(AgentIntegration.pluginNotesOffCommand().hasSuffix("claude plugin configure mostik@mostik --values-stdin"))

        // CLAUDE_CONFIG_DIR не видна, а в ~/.claude пусто — предупредить; видна или следы есть — молчать.
        check(AgentIntegration.claudeConfigDirWarning(environment: [:], homeClaudeJSONExists: false, defaultDirHasSettings: false) != nil)
        check(AgentIntegration.claudeConfigDirWarning(environment: [:], homeClaudeJSONExists: true, defaultDirHasSettings: false) == nil)
        check(AgentIntegration.claudeConfigDirWarning(environment: [:], homeClaudeJSONExists: false, defaultDirHasSettings: true) == nil)
        check(AgentIntegration.claudeConfigDirWarning(environment: ["CLAUDE_CONFIG_DIR": "/cfg"], homeClaudeJSONExists: false,
                                                      defaultDirHasSettings: false) == nil)
    }

    // MARK: Claude Desktop
    do {
        equal(AgentIntegration.claudeDesktopPackagePath(cliPath: cli),
              "/Applications/Mostik App.app/Contents/Resources/integrations/claude-desktop/Mostik.mcpb")
        let saved = UIText.isRussian
        for ru in [true, false] {
            UIText.isRussian = ru
            let text = AgentIntegration.claudeDesktopDetails()
            for part in ru ? ["только на чтение", "облако Anthropic", "не подписан"] : ["read-only", "Anthropic’s cloud", "isn’t signed"] {
                check(text.contains(part), "Claude Desktop: «\(part)»")
            }
        }
        UIText.isRussian = saved
    }
}

/// Выполнение плана на временной папке: команды `claude` — заглушка, файлы — настоящие.
func runAgentPluginRunnerTests() {
    let fm = FileManager.default
    let cli = "/Applications/Mostik.app/Contents/Resources/bin/mostik"
    let now = Date(timeIntervalSince1970: 1_797_000_000)
    let root = fm.temporaryDirectory.appendingPathComponent("mostik-plugin-runner-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    let config = root.appendingPathComponent("claude")
    let project = root.appendingPathComponent("project")
    let foreignSettings = """
    {
      "theme": "light",
      "hooks": {
        "SessionStart": [
          {"matcher": "startup", "hooks": [{"type": "command", "command": "/usr/local/bin/other start"}]}
        ]
      }
    }
    """

    func prepare(settingsLink: Bool = false) {
        try? fm.removeItem(at: root)
        try? fm.createDirectory(at: config.appendingPathComponent("skills/mostik"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: config.appendingPathComponent("skills/other"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: project, withIntermediateDirectories: true)
        try? Data("---\nname: mostik\n---\n".utf8).write(to: config.appendingPathComponent("skills/mostik/SKILL.md"))
        try? Data("---\nname: other\n---\n".utf8).write(to: config.appendingPathComponent("skills/other/SKILL.md"))
        let merged = (try? AgentIntegration.mergeHook(into: Data(foreignSettings.utf8), cliPath: cli)) ?? Data()
        if settingsLink {
            let dotfiles = root.appendingPathComponent("dotfiles")
            try? fm.createDirectory(at: dotfiles, withIntermediateDirectories: true)
            try? merged.write(to: dotfiles.appendingPathComponent("settings.json"))
            try? fm.createSymbolicLink(at: config.appendingPathComponent("settings.json"),
                                       withDestinationURL: dotfiles.appendingPathComponent("settings.json"))
        } else {
            try? merged.write(to: config.appendingPathComponent("settings.json"))
        }
    }

    func legacy() -> ClaudeLegacyInstall {
        var l = ClaudeLegacyInstall()
        l.skillFolder = config.appendingPathComponent("skills/mostik").path
        l.mcpUser = true
        l.mcpProjects = [project.path, root.appendingPathComponent("gone").path]
        l.hookFile = config.appendingPathComponent("settings.json").path
        return l
    }

    func plan(_ status: ClaudePluginStatus = .init()) -> AgentInstallPlan {
        AgentIntegration.claudePluginPlan(configDir: config, cliPath: cli, claudePath: "/bin/claude", status: status,
                                          legacy: legacy(), now: now)
    }

    // Всё проходит: плагин поставлен, скилл в копии, MCP снят, хук убран, чужое на месте.
    do {
        prepare()
        var calls: [(String, String)] = []
        let outcome = AgentPluginRunner.run(plan(), now: now) { args, dir in
            calls.append((args.joined(separator: " "), dir)); return (0, "ok")
        }
        equal(calls.map(\.0), ["plugin marketplace add /Applications/Mostik.app/Contents/Resources/integrations/claude-plugin",
                               "plugin install mostik@mostik --scope user",
                               "mcp remove --scope user mostik", "mcp remove --scope local mostik"])
        equal(calls.last?.1, project.path, "local — из папки проекта")
        check(!outcome.stopped)
        equal(outcome.failures.count, 1, "исчезнувший проект — отмечен, остальное сделано")
        check(!fm.fileExists(atPath: config.appendingPathComponent("skills/mostik").path), "скилл убран из skills/")
        check(fm.fileExists(atPath: config.appendingPathComponent("skills/other/SKILL.md").path), "чужой скилл на месте")
        let backups = (try? fm.contentsOfDirectory(atPath: config.appendingPathComponent("mostik-backups").path)) ?? []
        equal(backups.count, 1, "копия скилла")
        check(fm.fileExists(atPath: config.appendingPathComponent("mostik-backups/\(backups.first ?? "")/SKILL.md").path))
        let settings = (try? Data(contentsOf: config.appendingPathComponent("settings.json"))) ?? Data()
        check(!AgentIntegration.hasHook(settings), "наш хук снят")
        let parsed = (try? JSONSerialization.jsonObject(with: settings)) as? NSDictionary
        let expected = (try? JSONSerialization.jsonObject(with: Data(foreignSettings.utf8))) as? NSDictionary
        check(parsed != nil && parsed == expected, "чужой хук и ключи — как до установки Mostik")
        let backup = AgentIntegration.backupPath(for: config.appendingPathComponent("settings.json").path, now: now)
        check(AgentIntegration.hasHook(try? Data(contentsOf: URL(fileURLWithPath: backup))), "копия settings.json — до правки")
        check(outcome.backups.contains(backup))

        // Повтор: прежнего нет, плагин стоит — команд нет, файлы не трогаются.
        let status = ClaudePluginStatus(state: .installed,
                                        marketplacePath: AgentIntegration.pluginMarketplacePath(cliPath: cli))
        let detected = AgentIntegration.claudeLegacy(configDir: config, skillText: try? String(contentsOf: config.appendingPathComponent("skills/mostik/SKILL.md"), encoding: .utf8),
                                                     stateJSON: nil, settings: settings)
        check(detected.isEmpty, "после перехода прежнего не найдено")
        let again = AgentIntegration.claudePluginPlan(configDir: config, cliPath: cli, claudePath: "/bin/claude", status: status,
                                                      legacy: detected, now: now)
        check(again.steps.isEmpty, "повторный переход — пустой план")
    }

    // Копия settings.json — под именем из листа, даже если «Перейти» нажали позже.
    do {
        prepare()
        let settingsPath = config.appendingPathComponent("settings.json").path
        let shown = AgentIntegration.backupPath(for: settingsPath, now: now)
        let outcome = AgentPluginRunner.run(plan(), now: now.addingTimeInterval(10), backups: [settingsPath: shown]) { _, _ in (0, "") }
        check(outcome.backups.contains(shown), "копия по пути из листа")
        check(fm.fileExists(atPath: shown))
        check(!fm.fileExists(atPath: AgentIntegration.backupPath(for: settingsPath, now: now.addingTimeInterval(10))), "второй копии нет")
    }

    // Установка плагина не прошла — прежнее не тронуто.
    do {
        prepare()
        let before = try? Data(contentsOf: config.appendingPathComponent("settings.json"))
        var calls = 0
        let outcome = AgentPluginRunner.run(plan(), now: now) { args, _ in
            calls += 1
            return args.starts(with: ["plugin", "install"]) ? (1, "line one\nError: marketplace not found\n") : (0, "")
        }
        check(outcome.stopped)
        equal(calls, 2)
        check(outcome.failures.first?.hasSuffix("line one Error: marketplace not found") ?? false, "причина из вывода claude")
        check(fm.fileExists(atPath: config.appendingPathComponent("skills/mostik/SKILL.md").path), "скилл на месте")
        equal(try? Data(contentsOf: config.appendingPathComponent("settings.json")), before, "settings.json не тронут")
    }

    // settings.json — ссылка в dotfiles: правится файл, ссылка остаётся ссылкой; сбой снятия MCP не мешает остальному.
    do {
        prepare(settingsLink: true)
        let outcome = AgentPluginRunner.run(plan(ClaudePluginStatus(state: .installed,
                                                                     marketplacePath: AgentIntegration.pluginMarketplacePath(cliPath: cli))),
                                             now: now) { args, _ in
            args.first == "mcp" ? (1, "No MCP server named mostik") : (0, "")
        }
        check(!outcome.stopped)
        equal(outcome.failures.count, 3, "две команды MCP и исчезнувший проект")
        let link = config.appendingPathComponent("settings.json").path
        check((try? fm.destinationOfSymbolicLink(atPath: link)) != nil, "ссылка осталась ссылкой")
        check(!AgentIntegration.hasHook(try? Data(contentsOf: root.appendingPathComponent("dotfiles/settings.json"))), "хук снят в настоящем файле")
        check(!fm.fileExists(atPath: config.appendingPathComponent("skills/mostik").path))
    }
}
