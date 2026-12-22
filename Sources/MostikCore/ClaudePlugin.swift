import Foundation

/// Mostik как плагин Claude Code — основной путь подключения (волна 5, решение 7; до неё — MCP-4, запасной).
///
/// В ресурсах приложения лежит локальный маркетплейс `integrations/claude-plugin/` с одним плагином
/// `mostik` (скилл, MCP только на чтение, хук на старте сессии). Маркетплейс, добавленный из локальной
/// папки, Claude Code читает на месте при каждом старте сессии, поэтому скилл и описание инструментов
/// обновляются вместе с приложением и не устаревают. «Подключить…» запускает `claude plugin` само
/// (`claudePluginPlan`), а если CLI не найден — показывает эти же команды для Терминала.
public extension AgentIntegration {
    /// Маркетплейс и плагин: `mostik@mostik`.
    static let pluginMarketplace = "mostik"
    static let pluginName = "mostik"
    /// Папка маркетплейса относительно ресурсов приложения (рядом с `bin/`).
    static let pluginFolder = "integrations/claude-plugin"

    /// Корень маркетплейса по пути CLI: `<ресурсы>/bin/mostik` → `<ресурсы>/integrations/claude-plugin`.
    static func pluginMarketplacePath(cliPath: String) -> String {
        URL(fileURLWithPath: cliPath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(pluginFolder).path
    }

    /// Две команды для Терминала: добавить локальный маркетплейс и поставить из него плагин.
    static func claudePluginCommand(cliPath: String) -> String {
        "claude plugin marketplace add \(shellQuote(pluginMarketplacePath(cliPath: cliPath))) && "
            + "claude plugin install \(pluginName)@\(pluginMarketplace)"
    }

    /// Ручная команда, чтобы снять прежнюю регистрацию MCP (если переход делают в Терминале).
    static func claudePluginCleanupCommand() -> String {
        "claude mcp remove --scope user \(mcpName)"
    }

    /// Пояснение к строке Claude Code: что ставит плагин и как устроен переход с прежней установки.
    static func claudePluginDetails() -> String {
        UIText.pick(
            "Mostik ставит плагин командой claude: скилл /mostik, MCP-сервер встреч и хук на старте сессии. Плагин читается прямо из приложения, поэтому скилл и список инструментов не устаревают после обновления. Если Claude Code уже подключён прежним способом, кнопка «Перейти на плагин…» сначала поставит плагин, а потом уберёт только записи Mostik: папку ~/.claude/skills/mostik перенесёт в копию, снимет регистрацию MCP mostik и уберёт хук Mostik из ~/.claude/settings.json, сохранив копию файла. Чужие хуки, серверы и настройки не меняются. MCP плагина — только на чтение (плюс предложения агента, если вы их разрешите); запись заметок включается настройкой плагина allow_notes.",
            "Mostik installs the plugin with the claude command: the /mostik skill, the meetings MCP server and the session-start hook. The plugin is read straight from the app, so the skill and the tool list don’t go stale after an update. If Claude Code is connected the old way, Switch to plugin… first installs the plugin, then removes only Mostik’s entries: it moves the ~/.claude/skills/mostik folder to a backup, removes the mostik MCP registration and removes the Mostik hook from ~/.claude/settings.json, keeping a copy of the file. Other hooks, servers and settings stay as they are. The plugin’s MCP is read-only (plus agent proposals, if you allow them); note writing is turned on with the plugin’s allow_notes option.")
    }
}
