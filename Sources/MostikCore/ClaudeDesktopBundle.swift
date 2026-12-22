import Foundation

/// Волна 5, решение 9: пакет `.mcpb` для Claude Desktop. Собирает `scripts/build-mcpb.py` при сборке
/// приложения; в пакете — манифест и запускалка, которая находит Mostik.app и запускает
/// `bin/mostik mcp --read-only`. Приложение только открывает пакет в Claude Desktop: установку
/// подтверждает пользователь в окне Claude Desktop.
public extension AgentIntegration {
    /// Bundle id Claude Desktop — чтобы открыть пакет именно в нём, а не в том, что macOS считает владельцем `.mcpb`.
    static let claudeDesktopBundleID = "com.anthropic.claudefordesktop"
    static let claudeDesktopPackage = "integrations/claude-desktop/Mostik.mcpb"

    /// `<ресурсы>/bin/mostik` → `<ресурсы>/integrations/claude-desktop/Mostik.mcpb`.
    static func claudeDesktopPackagePath(cliPath: String) -> String {
        URL(fileURLWithPath: cliPath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(claudeDesktopPackage).path
    }

    /// Пояснение к строке «Claude Desktop»: что ставится и куда уходят данные. Честно: Mostik сам ничего
    /// не отправляет, но всё прочитанное через инструменты Claude Desktop отправит в облако своей модели.
    static func claudeDesktopDetails() -> String {
        UIText.pick(
            "Mostik откроет пакет Mostik.mcpb в Claude Desktop, установку подтверждаете вы в его окне. Пакет добавляет MCP-сервер встреч только на чтение: поиск по встречам, расшифровки, сводки, задачи, словарь и календарь. Заметки он не пишет и расшифровки не меняет. Сервер работает на этом Mac из установленного Mostik.app, но всё, что Claude прочитает через него по вашему запросу, включая расшифровки с именами говорящих, названия встреч и участников, Claude Desktop отправит в облако Anthropic вместе с разговором. Пакет не подписан, поэтому Claude Desktop покажет предупреждение. Mostik не видит, установлен ли пакет; удаляется он в Claude Desktop → Настройки → Расширения.",
            "Mostik opens the Mostik.mcpb package in Claude Desktop; you confirm the install in its window. The package adds a read-only meetings MCP server: meeting search, transcripts, summaries, action items, glossary and calendar. It doesn’t write notes or change transcripts. The server runs on this Mac from the installed Mostik.app, but whatever Claude reads through it when you ask, including transcripts with speaker names, meeting titles and attendees, Claude Desktop sends to Anthropic’s cloud with the conversation. The package isn’t signed, so Claude Desktop shows a warning. Mostik can’t see whether the package is installed; remove it in Claude Desktop → Settings → Extensions.")
    }
}
