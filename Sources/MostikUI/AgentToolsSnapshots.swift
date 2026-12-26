import SwiftUI
import MostikCore

/// Снимки группы «Агенты: CLI, MCP, скилл» (G1, G2, G4) и листа «что и куда запишется».
extension Snapshots {
    @MainActor
    static func renderAgentTools(to dir: URL) {
        let cli = "/Applications/Mostik.app/Contents/Resources/bin/mostik"
        // Ничего не установлено: команда для симлинка, две кнопки установки, рабочие часы.
        for dark in [false, true] {
            let model = demoModel()
            model.agentTools.cliPath = cli
            write(agentToolsStage(AgentToolsSection(model: model)), "settings-agent-tools" + (dark ? "-dark" : ""), dir,
                  width: 688, dark: dark)
        }
        // Claude Code подключён плагином, симлинк есть, подсказка выключена.
        let market = AgentIntegration.pluginMarketplacePath(cliPath: cli)
        let done = demoModel()
        done.agentTools.cliPath = cli
        done.agentTools.cliLinked = true
        done.agentTools.installed = [.claudeCode: true, .codex: false]
        done.agentTools.claudePlugin = ClaudePluginStatus(state: .installed, marketplacePath: market)
        done.agentTools.mcpAccess = [.claudeCode: .readOnly]
        done.agentTools.desktopPackageReady = true
        done.settings.agentContext.hookEnabled = false
        done.agentTools.message = L("Готово: claude plugin marketplace add '\(market)'; claude plugin install mostik@mostik --scope user. Новые сессии Claude Code подхватят плагин сами.",
                                    "Done: claude plugin marketplace add '\(market)'; claude plugin install mostik@mostik --scope user. New Claude Code sessions pick up the plugin.")
        write(agentToolsStage(AgentToolsSection(model: done)), "settings-agent-tools-installed", dir, width: 688)

        // Прежняя установка: предлагается переход на плагин.
        let legacyModel = demoModel()
        legacyModel.agentTools.cliPath = cli
        legacyModel.agentTools.claudeLegacy = true
        legacyModel.agentTools.mcpAccess = [.claudeCode: .readOnly]
        legacyModel.agentTools.desktopPackageReady = true
        write(agentToolsStage(AgentToolsSection(model: legacyModel)), "settings-agent-tools-legacy", dir, width: 688)

        let skill = "---\nname: mostik\ndescription: Meeting brief and debrief from Mostik…\n---\n\n# Mostik: brief before a meeting, debrief after\n\nMostik records meetings and dictation on this Mac…"
        let home = URL(fileURLWithPath: "/Users/demo")
        let config = home.appendingPathComponent(".claude")
        let stamp = Date(timeIntervalSince1970: 1_791_000_000)
        var legacy = ClaudeLegacyInstall()
        legacy.skillFolder = config.appendingPathComponent("skills/mostik").path
        legacy.mcpUser = true
        legacy.hookFile = config.appendingPathComponent("settings.json").path
        let claudePlans = [
            ("agent-tools-install-claude", AgentIntegration.claudePluginPlan(configDir: config, cliPath: cli, claudePath: "/Users/demo/.local/bin/claude",
                                                                             status: .init(), legacy: .init(), now: stamp)),
            ("agent-tools-migrate-claude", AgentIntegration.claudePluginPlan(configDir: config, cliPath: cli, claudePath: "/Users/demo/.local/bin/claude",
                                                                             status: .init(), legacy: legacy, now: stamp)),
            ("agent-tools-remove-claude", AgentIntegration.claudePluginRemovePlan(claudePath: "/Users/demo/.local/bin/claude",
                                                                                  status: ClaudePluginStatus(state: .installed, marketplacePath: market))),
        ]
        for (name, plan) in claudePlans {
            var backups: [String: String] = [:]
            for step in plan.steps where step.kind == .removeHook {
                backups[step.path] = AgentIntegration.backupPath(for: step.path, now: stamp)
            }
            for dark in [false, true] {
                write(AgentInstallSheet(pending: .init(plan: plan, backups: backups), onInstall: {}, onCancel: {}),
                      name + (dark ? "-dark" : ""), dir, width: 560, dark: dark)
            }
        }
        // Codex: плагин (основной путь), переход с прежней установки и прежний способ без команды codex.
        let codexHome = home.appendingPathComponent(".codex")
        var codexLegacy = CodexLegacyInstall()
        codexLegacy.skillFolder = codexHome.appendingPathComponent("skills/mostik").path
        codexLegacy.hookFile = codexHome.appendingPathComponent("hooks.json").path
        codexLegacy.mcpFile = codexHome.appendingPathComponent("config.toml").path
        let codexPlans = [
            ("agent-tools-install-codex", AgentIntegration.codexPluginPlan(codexHome: codexHome, cliPath: cli, codexPath: "/Users/demo/.local/bin/codex",
                                                                           status: .init(), legacy: .init(), now: stamp)),
            ("agent-tools-migrate-codex", AgentIntegration.codexPluginPlan(codexHome: codexHome, cliPath: cli, codexPath: "/Users/demo/.local/bin/codex",
                                                                           status: .init(), legacy: codexLegacy, now: stamp)),
            ("agent-tools-install-codex-legacy", AgentIntegration.plan(.codex, home: home, cliPath: cli, skill: skill)),
        ]
        for (name, plan) in codexPlans {
            var backups: [String: String] = [:]
            for step in plan.steps where [.mergeHook, .appendToml, .removeHook, .removeTomlBlock].contains(step.kind) {
                backups[step.path] = AgentIntegration.backupPath(for: step.path, now: stamp)
            }
            for dark in [false, true] {
                write(AgentInstallSheet(pending: .init(plan: plan, backups: backups), onInstall: {}, onCancel: {}),
                      name + (dark ? "-dark" : ""), dir, width: 560, dark: dark)
            }
        }
    }

    @MainActor
    private static func agentToolsStage<V: View>(_ view: V) -> some View {
        view
            .padding(DS.Space.l)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(Palette.canvas)
    }
}
