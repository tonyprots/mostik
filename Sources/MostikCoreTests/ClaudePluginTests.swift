import Foundation
import MostikCore

/// Плагин Claude Code (MCP-4, основной путь с волны 5) в `integrations/claude-plugin` — команды установки и сверка файлов
/// плагина с прежней установкой (скилл тот же, MCP только на чтение, хук тот же).
func runClaudePluginTests() {
    let cli = "/Applications/Mostik App.app/Contents/Resources/bin/mostik"
    equal(AgentIntegration.pluginMarketplacePath(cliPath: cli),
          "/Applications/Mostik App.app/Contents/Resources/integrations/claude-plugin")
    equal(AgentIntegration.claudePluginCommand(cliPath: cli),
          "claude plugin marketplace add '/Applications/Mostik App.app/Contents/Resources/integrations/claude-plugin' && claude plugin install mostik@mostik")
    equal(AgentIntegration.claudePluginCleanupCommand(), "claude mcp remove --scope user mostik")
    // Переход с прежней установки: все три её части названы, и сказано, что чужое не меняется.
    let savedLanguage = UIText.isRussian
    for ru in [true, false] {
        UIText.isRussian = ru
        let details = AgentIntegration.claudePluginDetails()
        for part in ["~/.claude/skills/mostik", "~/.claude/settings.json", AgentIntegration.pluginNotesOption,
                     ru ? "Перейти на плагин" : "Switch to plugin", ru ? "Чужие хуки" : "Other hooks"] {
            check(details.contains(part), "шаги перехода называют «\(part)»")
        }
    }
    UIText.isRussian = savedLanguage

    let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let market = root.appendingPathComponent(AgentIntegration.pluginFolder)
    let plugin = market.appendingPathComponent(AgentIntegration.pluginName)
    func json(_ url: URL) -> [String: Any] {
        (try? Data(contentsOf: url)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    }

    // Маркетплейс: имя и единственный плагин по относительному пути — тогда он читается на месте.
    let catalog = json(market.appendingPathComponent(".claude-plugin/marketplace.json"))
    equal(catalog["name"] as? String, AgentIntegration.pluginMarketplace, "имя маркетплейса")
    let entries = catalog["plugins"] as? [[String: Any]] ?? []
    equal(entries.map { $0["name"] as? String }, [AgentIntegration.pluginName], "один плагин")
    equal(entries.first?["source"] as? String, "./\(AgentIntegration.pluginName)", "относительный путь")
    equal(json(plugin.appendingPathComponent(".claude-plugin/plugin.json"))["name"] as? String, AgentIntegration.pluginName)

    // Скилл плагина — тот же, что ставит «Подключить…»: не расходятся и не устаревают по отдельности.
    let skill = try? String(contentsOf: plugin.appendingPathComponent("skills/mostik/SKILL.md"), encoding: .utf8)
    let original = try? String(contentsOf: root.appendingPathComponent("integrations/claude-code/skills/mostik/SKILL.md"), encoding: .utf8)
    check(skill != nil && skill == original, "скилл плагина совпадает с integrations/claude-code")

    // MCP: тот же сервер, только на чтение, CLI из ресурсов приложения (три уровня вверх от плагина).
    let servers = json(plugin.appendingPathComponent(".mcp.json"))["mcpServers"] as? [String: Any] ?? [:]
    let server = servers[AgentIntegration.mcpName] as? [String: Any] ?? [:]
    let command = server["command"] as? String ?? ""
    // Только на чтение, пока настройка плагина allow_notes не включена явно (движок: mcp_read_only),
    // плюс очередь предложений агента (`--proposals`, по настройке «Агент может предлагать действия»).
    let pluginArgs = server["args"] as? [String] ?? []
    equal(pluginArgs, ["mcp", "--proposals", "--allow-notes", "${user_config.allow_notes}"],
          "MCP плагина — по настройке allow_notes и с предложениями")
    check(AgentIntegration.argsAllowProposals(pluginArgs), "MCP плагина видит предложения и в режиме только чтения")
    let option = (json(plugin.appendingPathComponent(".claude-plugin/plugin.json"))["userConfig"] as? [String: Any])?[AgentIntegration.pluginNotesOption] as? [String: Any]
    equal(option?["default"] as? Bool, false, "allow_notes по умолчанию выключена")
    check(command.hasPrefix("${CLAUDE_PLUGIN_ROOT}/"), "путь от корня плагина: \(command)")
    let resolved = command.replacingOccurrences(of: "${CLAUDE_PLUGIN_ROOT}", with: plugin.path)
    equal(URL(fileURLWithPath: resolved).standardizedFileURL.path, root.appendingPathComponent("bin/mostik").path,
          "в репозитории и в бандле CLI лежит в bin/ рядом с integrations/")
    check(FileManager.default.isExecutableFile(atPath: resolved), "CLI исполняемый")

    // Хук: та же команда на старте сессии; подсказка по-прежнему выключена, пока её не включат в Mostik.
    let hooks = json(plugin.appendingPathComponent("hooks/hooks.json"))["hooks"] as? [String: Any] ?? [:]
    let start = (hooks["SessionStart"] as? [[String: Any]])?.first
    let hook = (start?["hooks"] as? [[String: Any]])?.first
    equal(start?["matcher"] as? String, "startup")
    check((hook?["command"] as? String ?? "").hasSuffix("/bin/mostik " + AgentIntegration.hookMarker), "команда хука")
}
