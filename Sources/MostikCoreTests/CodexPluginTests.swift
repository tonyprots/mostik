import Foundation
import MostikCore

/// Плагин Codex (волна 5): файлы плагина в `integrations/codex-plugin`, состояние по `config.toml` и кэшу Codex,
/// переход с прежней установки и снятие своего блока MCP из `config.toml`. Все конфиги синтетические;
/// чужие серверы и комментарии в них выдуманы.
func runCodexPluginTests() {
    let cli = "/Applications/Mostik.app/Contents/Resources/bin/mostik"
    let market = "/Applications/Mostik.app/Contents/Resources/integrations/codex-plugin"
    let codexHome = URL(fileURLWithPath: "/Users/demo/.codex")
    let now = Date(timeIntervalSince1970: 1_797_000_000)

    // MARK: пути
    do {
        let home = URL(fileURLWithPath: "/Users/demo")
        equal(AgentIntegration.codexHome(home: home, environment: [:]).path, "/Users/demo/.codex")
        equal(AgentIntegration.codexHome(home: home, environment: ["CODEX_HOME": "/cfg/codex"]).path, "/cfg/codex")
        equal(AgentIntegration.codexPluginMarketplacePath(cliPath: cli), market)
        equal(AgentIntegration.codexPluginCacheDir(codexHome: codexHome).path, "/Users/demo/.codex/plugins/cache/mostik/mostik")
        let candidates = AgentIntegration.codexCLICandidates(home: home, environment: ["PATH": "/usr/bin:/opt/homebrew/bin"])
        equal(candidates.first, "/usr/bin/codex")
        equal(candidates.filter { $0 == "/opt/homebrew/bin/codex" }.count, 1, "без повторов")
        check(candidates.contains("/Users/demo/.local/bin/codex"))
        check(candidates.last?.hasPrefix("/Applications/ChatGPT.app/") ?? false, "CLI из приложения ChatGPT — последним")
        equal(AgentIntegration.codexCommandLine(["plugin", "marketplace", "add", "/A b/x"]), "codex plugin marketplace add '/A b/x'")
        equal(AgentIntegration.codexAppLocationWarning(bundlePath: "/Applications/Mostik.app", home: home), nil)
        equal(AgentIntegration.codexAppLocationWarning(bundlePath: "/Users/demo/Applications/Mostik.app", home: home), nil)
        check(AgentIntegration.codexAppLocationWarning(bundlePath: "/Users/demo/Downloads/Mostik.app", home: home) != nil, "из Загрузок плагин приложение не найдёт")
        check(AgentIntegration.codexAppLocationWarning(bundlePath: "/Applications/Mostik 2.app", home: home) != nil, "другое имя — не найдёт")
        equal(AgentIntegration.codexAppLocationWarning(bundlePath: "/Users/demo/dev/dictation-app/.build/debug", home: home), nil, "отладочная сборка")
        equal(AgentIntegration.codexHomeWarning(environment: [:], defaultConfigExists: true), nil)
        equal(AgentIntegration.codexHomeWarning(environment: ["CODEX_HOME": "/x"], defaultConfigExists: false), nil)
        check(AgentIntegration.codexHomeWarning(environment: [:], defaultConfigExists: false)?.contains("CODEX_HOME") ?? false)
    }

    // MARK: разбор TOML по строкам
    do {
        let text = "a = 1\r\n# note\r\n\r\n[ mcp_servers . \"mostik\" ] # c\r\nargs = [\r\n  [\"x\"],\r\n]\r\ns = \"\"\"\r\n[not.a.header]\r\n\"\"\"\r\n[[arr]]\r\nlast = 'v'"
        let lines = TOMLLines.lines(text)
        equal(lines.map { $0.text + $0.ending }.joined(), text, "строки склеиваются байт в байт")
        equal(lines.map(\.kind), [
            .keyValue(key: ["a"]), .comment, .blank, .header(path: ["mcp_servers", "mostik"], array: false),
            .keyValue(key: ["args"]), .continuation, .continuation, .keyValue(key: ["s"]), .continuation, .continuation,
            .header(path: ["arr"], array: true), .keyValue(key: ["last"]),
        ])
        equal(lines[0].ending, "\r\n")
        equal(lines.last?.ending, "")
        equal(TOMLLines.value("[t]\nk = \"a\\\"b\\u0041\" # x\nb = false\n", table: ["t"], key: "k") as? String, "a\"bA")
        equal(TOMLLines.value("[t]\nb = false\n", table: ["t"], key: "b") as? Bool, false)
        equal(TOMLLines.value("[plugins.\"mostik@mostik\"]\nenabled = true\n", table: ["plugins", "mostik@mostik"], key: "enabled") as? Bool, true)
        check(TOMLLines.value("[t]\nk = 'v'\n[u]\nk = 'w'\n", table: ["u"], key: "k") as? String == "w", "ключ из своей таблицы")
        check(!TOMLLines.hasTable("x = \"\"\"\n[t]\n\"\"\"\n", ["t"]), "заголовок внутри многострочной строки — не заголовок")
    }

    // MARK: снятие блока MCP из config.toml
    let foreign = """
    model = "gpt-5"
    # Мои серверы
    [mcp_servers.github]
    command = "github-mcp"
    args = ["serve"]

    """
    do {
        // Блок, который дописывало приложение, — в конце файла: файл возвращается как был, в обоих вариантах.
        for writable in [false, true] {
            guard let appended = AgentIntegration.appendCodexMCP(to: foreign, cliPath: cli) else { check(false); continue }
            let text = writable ? appended.replacingOccurrences(of: ", \"--read-only\"", with: "") : appended
            equal(AgentIntegration.codexMCPAccess(text), writable ? .writable : .readOnly)
            equal(AgentIntegration.removeCodexMCP(from: text), foreign, "блок в конце, writable=\(writable)")
            let legacy = AgentIntegration.codexLegacy(codexHome: codexHome, skillText: nil, hooks: nil, config: text)
            equal(legacy.mcpFile, "/Users/demo/.codex/config.toml")
            equal(legacy.writable, writable)
            check(!legacy.foreignMCP)
        }
        // Круг «дописать → снять» на разных исходных файлах: всегда исходный файл.
        for original in ["", "a = 1\n", "a = 1", "[x]\nk = 2\n\n\n", "# только комментарий\n"] {
            guard let appended = AgentIntegration.appendCodexMCP(to: original, cliPath: cli),
                  let removed = AgentIntegration.removeCodexMCP(from: appended) else { check(false, "круг для \(original.debugDescription)"); continue }
            let expected = original.isEmpty || original.hasSuffix("\n") ? original : original + "\n"
            equal(removed, expected, "круг для \(original.debugDescription)")
        }
    }
    do {
        // Блок посередине: подпись следующего сервера и он сам на месте; подтаблица нашего сервера уходит.
        let text = """
        [mcp_servers.github]
        command = "github-mcp"

        # Mostik: MCP-сервер встреч и словаря (добавлено приложением Mostik)
        [mcp_servers.mostik]
        command = "/Applications/Mostik.app/Contents/Resources/bin/mostik"
        args = [
          "mcp",
          # закрыто на запись
          "--read-only",
        ]
        [mcp_servers.mostik.env]
        X = "1"

        # Сервер заметок — не трогать
        [mcp_servers.mostik_notes]
        command = "notes"

        """
        let expected = """
        [mcp_servers.github]
        command = "github-mcp"

        # Сервер заметок — не трогать
        [mcp_servers.mostik_notes]
        command = "notes"

        """
        equal(AgentIntegration.codexMCPAccess(text), .readOnly, "флаг в многострочном массиве")
        equal(AgentIntegration.removeCodexMCP(from: text), expected, "блок посередине")
    }
    do {
        // CRLF и кавычки в заголовке; без метки, но команда — наш CLI.
        let text = "a = 1\r\n\r\n[mcp_servers.\"mostik\"]\r\ncommand = '/opt/Mostik.app/Contents/Resources/bin/mostik'\r\nargs = [\"mcp\"]\r\n\r\n[other]\r\nb = 2\r\n"
        equal(AgentIntegration.removeCodexMCP(from: text), "a = 1\r\n\r\n[other]\r\nb = 2\r\n", "CRLF сохраняется")
        let legacy = AgentIntegration.codexLegacy(codexHome: codexHome, skillText: nil, hooks: nil, config: text)
        check(legacy.writable, "без --read-only")
    }
    do {
        // Чужой сервер с именем mostik: не трогаем и называем.
        let text = "[mcp_servers.mostik]\ncommand = \"npx\"\nargs = [\"mostik-server\"]\n"
        equal(AgentIntegration.removeCodexMCP(from: text), nil, "чужой mostik не снимается")
        let legacy = AgentIntegration.codexLegacy(codexHome: codexHome, skillText: nil, hooks: nil, config: text)
        check(legacy.foreignMCP && legacy.mcpFile == nil)
        equal(AgentIntegration.removeCodexMCP(from: foreign), nil, "нашего блока нет")
        // Только наш блок в файле — файл пустеет.
        let only = AgentIntegration.appendCodexMCP(to: nil, cliPath: cli) ?? ""
        equal(AgentIntegration.removeCodexMCP(from: only), "")
        // Последняя строка без перевода строки.
        let tail = "x = 1\n\n" + AgentIntegration.codexMCPMarker + "\n[mcp_servers.mostik]\ncommand = \"/a/bin/mostik\"\nargs = [\"mcp\", \"--read-only\"]"
        equal(AgentIntegration.removeCodexMCP(from: tail), "x = 1\n")
    }

    // MARK: состояние плагина по config.toml и кэшу
    do {
        equal(AgentIntegration.codexPluginStatus(config: nil, cacheMatches: nil), CodexPluginStatus())
        let config = """
        [marketplaces.mostik]
        source_type = "local"
        source = "\(market)"

        [plugins."mostik@mostik"]
        enabled = true
        """
        var status = AgentIntegration.codexPluginStatus(config: config, cacheMatches: true)
        equal(status.state, .installed)
        equal(status.marketplacePath, market)
        check(status.isCurrent(marketplace: market))
        check(!status.isCurrent(marketplace: "/Users/demo/Downloads/Mostik.app/Contents/Resources/integrations/codex-plugin"), "другая копия приложения")
        status = AgentIntegration.codexPluginStatus(config: config, cacheMatches: false)
        check(status.stale && !status.isCurrent(marketplace: market), "копия в кэше устарела")
        check(AgentIntegration.codexPluginStatus(config: config, cacheMatches: nil).stale, "копии нет — устарела")
        status = AgentIntegration.codexPluginStatus(config: config.replacingOccurrences(of: "enabled = true", with: "enabled = false"), cacheMatches: true)
        equal(status.state, .disabled)
        status = AgentIntegration.codexPluginStatus(config: "[marketplaces.mostik]\nsource_type = \"git\"\nsource = \"https://example.com/m.git\"\n", cacheMatches: nil)
        check(status.foreignMarketplace && status.marketplacePath == nil, "маркетплейс mostik из Git — чужой")
        check(!status.stale, "не поставлен — не «устарел»")
    }

    // MARK: копия в кэше Codex против плагина приложения
    do {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("mostik-codex-cache-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let bundled = root.appendingPathComponent("bundle/mostik")
        let cache = root.appendingPathComponent("cache")
        func write(_ base: URL, _ path: String, _ text: String, exec: Bool = false) {
            let url = base.appendingPathComponent(path)
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: url)
            if exec { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
        }
        for base in [bundled, cache.appendingPathComponent("local")] {
            write(base, ".codex-plugin/plugin.json", "{}")
            write(base, "skills/mostik/SKILL.md", "v1")
            write(base, "bin/mostik-app", "#!/bin/sh\n", exec: true)
        }
        equal(AgentIntegration.codexPluginCacheMatches(bundled: bundled, cacheDir: root.appendingPathComponent("none")), nil, "копии нет")
        equal(AgentIntegration.codexPluginCacheMatches(bundled: bundled, cacheDir: cache), true)
        write(bundled, ".DS_Store", "junk")
        equal(AgentIntegration.codexPluginCacheMatches(bundled: bundled, cacheDir: cache), true, ".DS_Store не считается")
        write(bundled, "skills/mostik/SKILL.md", "v2")
        equal(AgentIntegration.codexPluginCacheMatches(bundled: bundled, cacheDir: cache), false, "скилл обновился с приложением")
        write(cache.appendingPathComponent("local"), "skills/mostik/SKILL.md", "v2")
        try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: cache.appendingPathComponent("local/bin/mostik-app").path)
        equal(AgentIntegration.codexPluginCacheMatches(bundled: bundled, cacheDir: cache), false, "потерян бит запуска")
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cache.appendingPathComponent("local/bin/mostik-app").path)
        write(cache.appendingPathComponent("local"), "extra.txt", "x")
        equal(AgentIntegration.codexPluginCacheMatches(bundled: bundled, cacheDir: cache), false, "лишний файл")
    }

    // MARK: прежняя установка
    do {
        let hooks = try? AgentIntegration.mergeHook(into: Data(#"{"hooks": {"Stop": []}}"#.utf8), cliPath: cli)
        let legacy = AgentIntegration.codexLegacy(codexHome: codexHome, skillText: "---\nname: mostik\n---\n", hooks: hooks,
                                                  config: AgentIntegration.appendCodexMCP(to: nil, cliPath: cli))
        equal(legacy.skillFolder, "/Users/demo/.codex/skills/mostik")
        equal(legacy.hookFile, "/Users/demo/.codex/hooks.json")
        equal(legacy.mcpFile, "/Users/demo/.codex/config.toml")
        check(!legacy.writable)
        check(AgentIntegration.codexLegacy(codexHome: codexHome, skillText: "---\nname: other\n---\n", hooks: nil, config: nil).isEmpty,
              "чужой скилл — не наш")
    }

    // MARK: план
    do {
        var legacy = CodexLegacyInstall()
        legacy.skillFolder = "/Users/demo/.codex/skills/mostik"
        legacy.hookFile = "/Users/demo/.codex/hooks.json"
        legacy.mcpFile = "/Users/demo/.codex/config.toml"
        func plan(_ status: CodexPluginStatus = .init(), _ legacy: CodexLegacyInstall = .init(), codex: String? = "/bin/codex") -> AgentInstallPlan {
            AgentIntegration.codexPluginPlan(codexHome: codexHome, cliPath: cli, codexPath: codex, status: status, legacy: legacy, now: now)
        }
        equal(plan().target, .codex)
        equal(plan().steps.map(\.arguments), [["plugin", "marketplace", "add", market], ["plugin", "add", "mostik@mostik"]])
        check(plan().steps.allSatisfy { $0.kind == .runCommand })
        let migrate = plan(.init(), legacy)
        equal(migrate.steps.map(\.kind), [.runCommand, .runCommand, .moveToBackup, .removeHook, .removeTomlBlock], "сначала плагин, потом прежнее")
        equal(migrate.steps[2].content, "/Users/demo/.codex/mostik-backups/skills-mostik-" + AgentIntegration.backupStamp(now), "копия скилла вне skills/")
        // Без codex: команды ручные, прежнее не снимается.
        let manual = plan(.init(), legacy, codex: nil)
        equal(manual.steps.map(\.kind), [.manual, .manual])
        equal(manual.steps.map(\.preview), ["codex plugin marketplace add \(market)", "codex plugin add mostik@mostik"])
        // Плагин стоит и свежий — делать нечего; устарел — только свежая копия; приложение переехало — маркетплейс заново.
        let current = CodexPluginStatus(state: .installed, marketplacePath: market)
        check(plan(current).steps.isEmpty)
        var stale = current; stale.stale = true
        equal(plan(stale).steps.map(\.arguments), [["plugin", "add", "mostik@mostik"]])
        let moved = CodexPluginStatus(state: .installed, marketplacePath: "/Users/demo/Downloads/Mostik.app/Contents/Resources/integrations/codex-plugin")
        equal(plan(moved).steps.map(\.arguments), [["plugin", "marketplace", "remove", "mostik"], ["plugin", "marketplace", "add", market],
                                                   ["plugin", "add", "mostik@mostik"]])
        equal(plan(.init(state: .disabled, marketplacePath: market)).steps.map(\.arguments), [["plugin", "add", "mostik@mostik"]], "выключенный включается заново")
        // Плагин стоит, codex пропал — прежнее снимается (оно не требует codex).
        equal(plan(current, legacy, codex: nil).steps.map(\.kind), [.moveToBackup, .removeHook, .removeTomlBlock])
        check(plan(.init(foreignMarketplace: true), legacy).steps.isEmpty, "чужой маркетплейс mostik — ничего не делаем")

        let remove = AgentIntegration.codexPluginRemovePlan(codexPath: "/bin/codex", status: current)
        equal(remove.steps.map(\.arguments), [["plugin", "remove", "mostik@mostik"], ["plugin", "marketplace", "remove", "mostik"]])
        check(AgentIntegration.codexPluginRemovePlan(codexPath: nil, status: current).steps.allSatisfy { $0.kind == .manual })
        check(AgentIntegration.codexPluginRemovePlan(codexPath: "/bin/codex", status: .init()).steps.isEmpty)
        check(remove.removesPlugin, "план «Отключить…» помечен как снятие")
        check(!plan(.init(), legacy).removesPlugin && !plan(current, legacy, codex: nil).removesPlugin, "установка и переход — не снятие")
        // Чужой маркетплейс mostik: плагин mostik@mostik тоже чужой — не снимаем ни его, ни маркетплейс.
        let foreign = CodexPluginStatus(state: .installed, marketplacePath: nil, foreignMarketplace: true)
        check(AgentIntegration.codexPluginRemovePlan(codexPath: "/bin/codex", status: foreign).steps.isEmpty, "чужой плагин не снимаем")

        var writable = legacy; writable.writable = true
        check(AgentIntegration.codexMigrationNotesNotice(legacy: writable) != nil)
        equal(AgentIntegration.codexMigrationNotesNotice(legacy: legacy), nil)
    }

    // MARK: подписи на двух языках
    do {
        let saved = UIText.isRussian
        for ru in [true, false] {
            UIText.isRussian = ru
            let details = AgentIntegration.codexPluginDetails()
            for part in ["~/.codex/skills/mostik", "~/.codex/hooks.json", "[mcp_servers.mostik]", "/hooks",
                         ru ? "Перейти на плагин" : "Switch to plugin"] {
                check(details.contains(part), "пояснение называет «\(part)»")
            }
            let summaries = AgentIntegration.codexPluginPlan(codexHome: codexHome, cliPath: cli, codexPath: "/bin/codex", status: .init(),
                                                             legacy: .init(), now: now).steps.map(\.summary)
            check(summaries.allSatisfy { ($0.range(of: "\\p{Cyrillic}", options: .regularExpression) != nil) == ru }, "язык шагов")
        }
        UIText.isRussian = saved
    }

    runCodexPluginFilesTests()
    runCodexPluginRunnerTests()
}

/// Файлы плагина в репозитории: маркетплейс, манифест, MCP, хук и скилл.
private func runCodexPluginFilesTests() {
    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let market = root.appendingPathComponent(AgentIntegration.codexPluginFolder)
    let plugin = market.appendingPathComponent(AgentIntegration.pluginName)
    func json(_ url: URL) -> [String: Any] {
        (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }
    equal(AgentIntegration.codexPluginSourcePath(cliPath: root.appendingPathComponent("bin/mostik").path), plugin.path)

    let catalog = json(market.appendingPathComponent(".agents/plugins/marketplace.json"))
    equal(catalog["name"] as? String, AgentIntegration.pluginMarketplace, "имя маркетплейса")
    let entries = catalog["plugins"] as? [[String: Any]] ?? []
    equal(entries.map { $0["name"] as? String }, [AgentIntegration.pluginName], "один плагин")
    let source = entries.first?["source"] as? [String: Any]
    equal(source?["source"] as? String, "local")
    equal(source?["path"] as? String, "./\(AgentIntegration.pluginName)")
    equal((entries.first?["policy"] as? [String: Any])?["installation"] as? String, "AVAILABLE")

    let manifest = json(plugin.appendingPathComponent(".codex-plugin/plugin.json"))
    equal(manifest["name"] as? String, AgentIntegration.pluginName)
    // Без версии Codex кладёт копию в папку `local`: путь копии не меняется от выпуска к выпуску.
    check(manifest["version"] == nil, "версии нет — папка кэша local")
    for key in ["skills", "mcpServers", "hooks"] {
        let path = manifest[key] as? String ?? ""
        check(path.hasPrefix("./"), "\(key) — путь от корня плагина")
        check(FileManager.default.fileExists(atPath: plugin.appendingPathComponent(path).path), "\(key) существует")
    }
    check(((manifest["interface"] as? [String: Any])?["displayName"] as? String) == "Mostik")

    // Скилл плагина — тот же, что ставит прежний способ: один источник, расхождение ловит тест.
    let skill = try? String(contentsOf: plugin.appendingPathComponent("skills/mostik/SKILL.md"), encoding: .utf8)
    let original = try? String(contentsOf: root.appendingPathComponent("integrations/codex/skills/mostik/SKILL.md"), encoding: .utf8)
    check(skill != nil && skill == original, "скилл плагина совпадает с integrations/codex")

    // MCP: запускалка плагина, только на чтение, рабочая папка — корень плагина.
    let server = (json(plugin.appendingPathComponent(".mcp.json"))["mcpServers"] as? [String: Any])?[AgentIntegration.mcpName] as? [String: Any] ?? [:]
    equal(server["command"] as? String, "./bin/mostik-app")
    equal(server["args"] as? [String], AgentIntegration.readOnlyMCPArgs, "MCP плагина — только чтение плюс предложения по настройке")
    check(AgentIntegration.argsAllowProposals(server["args"] as? [String] ?? []), "MCP плагина Codex видит предложения (w5-agent-ux)")
    equal(server["cwd"] as? String, ".")
    check(FileManager.default.isExecutableFile(atPath: plugin.appendingPathComponent("bin/mostik-app").path), "запускалка исполняемая")

    // Хук: та же команда движка на старте сессии, через запускалку из копии плагина.
    let hooks = json(plugin.appendingPathComponent("hooks/hooks.json"))["hooks"] as? [String: Any] ?? [:]
    equal(Array(hooks.keys), ["SessionStart"])
    let start = (hooks["SessionStart"] as? [[String: Any]])?.first
    let hook = (start?["hooks"] as? [[String: Any]])?.first
    equal(start?["matcher"] as? String, "startup")
    equal(hook?["command"] as? String, "\"${PLUGIN_ROOT}\"/bin/mostik-app " + AgentIntegration.hookMarker)
    equal(hook?["timeout"] as? Int, 5)
}

/// Переход Codex на временной папке: команды `codex` — заглушка, файлы — настоящие.
private func runCodexPluginRunnerTests() {
    let fm = FileManager.default
    let cli = "/Applications/Mostik.app/Contents/Resources/bin/mostik"
    let now = Date(timeIntervalSince1970: 1_797_000_000)
    let root = fm.temporaryDirectory.appendingPathComponent("mostik-codex-runner-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    let home = root.appendingPathComponent("codex")
    let configPath = home.appendingPathComponent("config.toml")
    let foreignConfig = "model = \"gpt-5\"\r\n# мой сервер\r\n[mcp_servers.github]\r\ncommand = \"gh-mcp\"\r\n"
    let foreignHooks = #"{"hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": "/usr/local/bin/other start"}]}], "Stop": [{"hooks": [{"type": "command", "command": "/usr/local/bin/other stop"}]}]}}"#

    func prepare() {
        try? fm.removeItem(at: root)
        try? fm.createDirectory(at: home.appendingPathComponent("skills/mostik"), withIntermediateDirectories: true)
        try? fm.createDirectory(at: home.appendingPathComponent("skills/other"), withIntermediateDirectories: true)
        try? Data("---\nname: mostik\n---\n".utf8).write(to: home.appendingPathComponent("skills/mostik/SKILL.md"))
        try? Data("---\nname: other\n---\n".utf8).write(to: home.appendingPathComponent("skills/other/SKILL.md"))
        try? Data((AgentIntegration.appendCodexMCP(to: foreignConfig, cliPath: cli) ?? "").utf8).write(to: configPath)
        try? (try? AgentIntegration.mergeHook(into: Data(foreignHooks.utf8), cliPath: cli))?.write(to: home.appendingPathComponent("hooks.json"))
    }
    func detect() -> CodexLegacyInstall {
        AgentIntegration.codexLegacy(codexHome: home,
                                     skillText: try? String(contentsOf: home.appendingPathComponent("skills/mostik/SKILL.md"), encoding: .utf8),
                                     hooks: try? Data(contentsOf: home.appendingPathComponent("hooks.json")),
                                     config: try? String(contentsOf: configPath, encoding: .utf8))
    }

    do {
        prepare()
        let legacy = detect()
        check(legacy.skillFolder != nil && legacy.hookFile != nil && legacy.mcpFile != nil, "прежняя установка найдена")
        let plan = AgentIntegration.codexPluginPlan(codexHome: home, cliPath: cli, codexPath: "/bin/codex", status: .init(), legacy: legacy, now: now)
        let shown = AgentIntegration.backupPath(for: configPath.path, now: now)
        var calls: [String] = []
        let outcome = AgentPluginRunner.run(plan, now: now.addingTimeInterval(5), backups: [configPath.path: shown]) { args, _ in
            calls.append(args.joined(separator: " "))
            // `codex plugin add` дописывает в config.toml свои таблицы — блок Mostik снимается уже после этого.
            if args.starts(with: ["plugin", "add"]), let text = try? String(contentsOf: configPath, encoding: .utf8) {
                try? Data((text + "\n[plugins.\"mostik@mostik\"]\nenabled = true\n").utf8).write(to: configPath)
            }
            return (0, "")
        }
        equal(calls, ["plugin marketplace add /Applications/Mostik.app/Contents/Resources/integrations/codex-plugin", "plugin add mostik@mostik"])
        check(!outcome.stopped && outcome.failures.isEmpty, "без сбоев: \(outcome.failures)")
        let config = (try? String(contentsOf: configPath, encoding: .utf8)) ?? ""
        equal(config, foreignConfig + "\n[plugins.\"mostik@mostik\"]\nenabled = true\n", "чужое и записи codex на месте, блока Mostik нет")
        check(config.contains("\r\n# мой сервер\r\n"), "CRLF и чужие комментарии не тронуты")
        check(AgentIntegration.codexMCPAccess((try? String(contentsOfFile: shown, encoding: .utf8)) ?? "") == .readOnly, "копия config.toml — с блоком, под именем из листа")
        let hooks = try? Data(contentsOf: home.appendingPathComponent("hooks.json"))
        check(!AgentIntegration.hasHook(hooks), "хук Mostik снят")
        let parsed = hooks.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? NSDictionary
        let expected = (try? JSONSerialization.jsonObject(with: Data(foreignHooks.utf8))) as? NSDictionary
        check(parsed != nil && parsed == expected, "чужой хук на месте")
        check(!fm.fileExists(atPath: home.appendingPathComponent("skills/mostik").path), "скилл убран из skills/")
        check(fm.fileExists(atPath: home.appendingPathComponent("skills/other/SKILL.md").path), "чужой скилл на месте")
        check(fm.fileExists(atPath: AgentIntegration.codexPluginBackupPath(codexHome: home, now: now) + "/SKILL.md"), "копия скилла")
        check(detect().isEmpty, "после перехода прежнего не найдено")
        equal(outcome.backups.count, 3, "три копии: скилл, hooks.json, config.toml")
    }

    // `codex plugin add` не прошёл — прежнее не тронуто.
    do {
        prepare()
        let before = try? Data(contentsOf: configPath)
        let plan = AgentIntegration.codexPluginPlan(codexHome: home, cliPath: cli, codexPath: "/bin/codex", status: .init(), legacy: detect(), now: now)
        let outcome = AgentPluginRunner.run(plan, now: now) { args, _ in
            args.starts(with: ["plugin", "add"]) ? (1, "Error: plugin `mostik` not found in marketplace `mostik`") : (0, "")
        }
        check(outcome.stopped)
        check(outcome.failures.first?.contains("not found in marketplace") ?? false, "причина из вывода codex")
        equal(try? Data(contentsOf: configPath), before, "config.toml не тронут")
        check(fm.fileExists(atPath: home.appendingPathComponent("skills/mostik/SKILL.md").path), "скилл на месте")
    }

    // config.toml — ссылка в dotfiles: правится настоящий файл, ссылка остаётся.
    do {
        prepare()
        let dotfiles = root.appendingPathComponent("dotfiles")
        try? fm.createDirectory(at: dotfiles, withIntermediateDirectories: true)
        try? fm.moveItem(at: configPath, to: dotfiles.appendingPathComponent("config.toml"))
        try? fm.createSymbolicLink(at: configPath, withDestinationURL: dotfiles.appendingPathComponent("config.toml"))
        let status = CodexPluginStatus(state: .installed, marketplacePath: AgentIntegration.codexPluginMarketplacePath(cliPath: cli))
        let plan = AgentIntegration.codexPluginPlan(codexHome: home, cliPath: cli, codexPath: nil, status: status, legacy: detect(), now: now)
        let outcome = AgentPluginRunner.run(plan, now: now) { _, _ in (0, "") }
        check(outcome.failures.isEmpty)
        check((try? fm.destinationOfSymbolicLink(atPath: configPath.path)) != nil, "ссылка осталась ссылкой")
        equal(try? String(contentsOf: dotfiles.appendingPathComponent("config.toml"), encoding: .utf8), foreignConfig, "блок снят в настоящем файле")
    }
}
