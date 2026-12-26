import AppKit
import Foundation
import MostikCore
import MostikKit
import MostikUI

/// CLI, MCP, скилл и хук для агентов (G1, G2, G4).
///
/// Установка — только по кнопке и после листа «что и куда». Claude Code (волна 5): плагин из ресурсов
/// приложения, команды `claude plugin …` запускает Mostik; прежняя установка (скилл, MCP, хук) снимается
/// при «Перейти на плагин» — только свои записи, с копиями. Codex — так же: плагин из ресурсов приложения,
/// команды `codex plugin …`; переход снимает прежние скилл, хук в `hooks.json` и блок MCP в `config.toml`.
/// Без команды `codex` остаётся прежний способ (запасной): скилл, хук и MCP пишутся в `~/.codex` напрямую.
/// Claude Desktop: пакет `.mcpb` открывается в Claude Desktop.
/// Симлинк `mostik` в PATH приложение не создаёт — только показывает команду.
/// Слияние конфигов — `AgentIntegration` (MostikCore, с тестами); здесь файлы и копии.
@MainActor
final class AgentToolsController {
    private let model: AppModel
    private let fm = FileManager.default

    init(model: AppModel) {
        self.model = model
        let tools = model.agentTools
        tools.cliPath = cliPath
        tools.onRefresh = { [weak self] in self?.refresh() }
        tools.onPrepare = { [weak self] target in self?.prepare(target) }
        tools.onInstall = { [weak self] in self?.install() }
        tools.onOpenDesktop = { [weak self] in self?.openDesktopPackage() }
        tools.onRemove = { [weak self] target in self?.prepareRemove(target) }
    }

    func start() {
        refresh()
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    // MARK: пути

    private var home: URL { fm.homeDirectoryForCurrentUser }

    /// Ресурсы приложения, где лежат `bin/mostik` и `integrations/`; в отладке — корень репозитория.
    private var resources: URL {
        if let res = Bundle.main.resourceURL, fm.fileExists(atPath: res.appendingPathComponent("bin/mostik").path) {
            return res
        }
        // Только dev-сборка знает репозиторий; в релизе путей к машине сборщика нет (П8, пункт 1).
        return EngineLocator.devRepoRoot() ?? Bundle.main.resourceURL ?? URL(fileURLWithPath: "/")
    }

    private var cliPath: String { AgentIntegration.cliPath(resources: resources) }

    /// `claude mcp add` запускает пользователь: проверяем по `.claude.json`, выполнил ли.
    /// Самый широкий доступ среди мест, где Claude Code хранит регистрации.
    private nonisolated static func claudeMCPAccess(home: URL) -> AgentIntegration.MCPAccess {
        let accesses = AgentIntegration.claudeConfigFiles(home: home, environment: ProcessInfo.processInfo.environment)
            .map { AgentIntegration.claudeMCPAccess(try? Data(contentsOf: $0)) }
        return accesses.contains(.writable) ? .writable : accesses.contains(.readOnly) ? .readOnly : .none
    }

    private func skillText(_ target: AgentTarget) -> String? {
        let folder = target == .claudeCode ? "claude-code" : "codex"
        let url = resources.appendingPathComponent("integrations/\(folder)/skills/\(AgentIntegration.skillName)/SKILL.md")
        return try? String(contentsOf: url, encoding: .utf8)
    }

    // MARK: состояние

    /// Что найдено на диске; собирается вне главного потока: `~/.claude.json` бывает в мегабайты.
    private struct Scan: Sendable {
        var cliLinked = false
        var installed: [AgentTarget: Bool] = [:]
        var mcpAccess: [AgentTarget: AgentIntegration.MCPAccess] = [:]
        var proposalsReachable = false
        var agentAccess = false
        var agentFound = false
        var claudePlugin = ClaudePluginStatus()
        var claudeLegacy = ClaudeLegacyInstall()
        var claudePath: String?
        var codexPlugin = CodexPluginStatus()
        var codexLegacy = CodexLegacyInstall()
        /// Прежняя установка Codex целиком и в версии этого приложения (запасной путь без команды codex).
        var codexLegacyCurrent = false
        var codexPath: String?
        var desktopPackage = false
    }

    /// Копию плагина в кэше Codex освежаем сами не чаще раза за запуск: если `codex plugin add` не прошёл,
    /// строка покажет «Обновить…», а не будет запускать codex при каждой активации приложения.
    private var codexRefreshTried = false

    private var scanning = false
    private var scanAgain = false

    /// Перечитать состояние: на старте, после установки, при показе раздела «Агенты»,
    /// при активации приложения и перед началом встречи (текст согласия зависит от доступа агента).
    func refresh() {
        let tools = model.agentTools
        tools.cliPath = cliPath
        guard !scanning else { scanAgain = true; return }
        scanning = true
        let home = home, cliPath = cliPath
        var skills: [AgentTarget: String] = [:]
        for agent in AgentTarget.allCases { skills[agent] = skillText(agent) }
        let snapshot = skills
        Task { [weak self] in
            let scan = await Task.detached(priority: .utility) {
                Self.scan(home: home, cliPath: cliPath, skills: snapshot)
            }.value
            guard let self else { return }
            self.apply(scan)
            self.scanning = false
            if self.scanAgain { self.scanAgain = false; self.refresh() }
        }
    }

    private func apply(_ scan: Scan) {
        let tools = model.agentTools
        tools.cliLinked = scan.cliLinked
        tools.installed = scan.installed
        tools.mcpAccess = scan.mcpAccess
        tools.proposalsReachable = scan.proposalsReachable
        tools.agentAccess = scan.agentAccess
        tools.agentFound = scan.agentFound
        tools.claudePlugin = scan.claudePlugin
        tools.claudeLegacy = !scan.claudeLegacy.isEmpty
        tools.claudeCLIFound = scan.claudePath != nil
        tools.desktopPackageReady = scan.desktopPackage
        tools.codexPlugin = scan.codexPlugin
        tools.codexLegacy = !scan.codexLegacy.isEmpty
        tools.codexLegacyCurrent = scan.codexLegacyCurrent
        tools.codexCLIFound = scan.codexPath != nil
        refreshCodexCopy(scan)
    }

    /// Codex загружает копию плагина из своего кэша, а не из приложения. После обновления Mostik копия
    /// устаревает: если плагин поставлен из этого приложения и включён, кладём свежую тем же `codex plugin add`,
    /// которым он ставился. Маркетплейс из другой копии приложения не перенаправляем молча — это «Обновить…».
    private func refreshCodexCopy(_ scan: Scan) {
        let status = scan.codexPlugin
        guard !codexRefreshTried, !model.agentTools.busy, let codex = scan.codexPath, status.state == .installed, status.stale,
              status.readsFrom(marketplace: AgentIntegration.codexPluginMarketplacePath(cliPath: cliPath)) else { return }
        codexRefreshTried = true
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                Self.runTool(codex, ["plugin", "add", AgentIntegration.pluginID], "")
            }.value
            // Вывод codex — чужая программа: в журнал только признаки ошибки (LogLine.diagnostic), не сам текст.
            NSLog("Mostik agents: codex plugin copy refresh exited \(result.status)\(result.status == 0 ? "" : ": " + LogLine.diagnostic(result.output))")
            self?.refresh()
        }
    }

    /// Файлы Claude Code: что поставлено плагином и что осталось от прежней установки.
    private nonisolated static func claudeState(home: URL) -> (ClaudePluginStatus, ClaudeLegacyInstall, String?) {
        let env = ProcessInfo.processInfo.environment
        let dir = AgentIntegration.claudeConfigDir(home: home, environment: env)
        func read(_ path: String) -> Data? { try? Data(contentsOf: dir.appendingPathComponent(path)) }
        let settings = read("settings.json")
        let status = AgentIntegration.claudePluginStatus(settings: settings, installed: read("plugins/installed_plugins.json"),
                                                         marketplaces: read("plugins/known_marketplaces.json"))
        let skill = read("skills/\(AgentIntegration.skillName)/SKILL.md").flatMap { String(data: $0, encoding: .utf8) }
        let state = try? Data(contentsOf: AgentIntegration.claudeStateFile(home: home, environment: env))
        let legacy = AgentIntegration.claudeLegacy(configDir: dir, skillText: skill, stateJSON: state, settings: settings)
        let claude = AgentIntegration.claudeCLICandidates(home: home, environment: env)
            .first { FileManager.default.isExecutableFile(atPath: $0) }
        return (status, legacy, claude)
    }

    /// Файлы Codex: плагин (config.toml и копия в кэше), прежняя установка и где команда codex.
    private nonisolated static func codexState(home: URL, cliPath: String) -> (CodexPluginStatus, CodexLegacyInstall, String?) {
        let env = ProcessInfo.processInfo.environment
        let dir = AgentIntegration.codexHome(home: home, environment: env)
        func read(_ path: String) -> Data? { try? Data(contentsOf: dir.appendingPathComponent(path)) }
        let config = read("config.toml").flatMap { String(data: $0, encoding: .utf8) }
        let matches = AgentIntegration.codexPluginCacheMatches(
            bundled: URL(fileURLWithPath: AgentIntegration.codexPluginSourcePath(cliPath: cliPath)),
            cacheDir: AgentIntegration.codexPluginCacheDir(codexHome: dir))
        let status = AgentIntegration.codexPluginStatus(config: config, cacheMatches: matches)
        let skill = read("skills/\(AgentIntegration.skillName)/SKILL.md").flatMap { String(data: $0, encoding: .utf8) }
        let legacy = AgentIntegration.codexLegacy(codexHome: dir, skillText: skill, hooks: read("hooks.json"), config: config)
        let codex = AgentIntegration.codexCLICandidates(home: home, environment: env)
            .first { FileManager.default.isExecutableFile(atPath: $0) }
        return (status, legacy, codex)
    }

    private nonisolated static func scan(home: URL, cliPath: String, skills: [AgentTarget: String]) -> Scan {
        let fm = FileManager.default
        var out = Scan()
        let link = home.appendingPathComponent(".local/bin/mostik").path
        let target = (try? fm.destinationOfSymbolicLink(atPath: link)).map {
            $0.hasPrefix("/") ? $0 : URL(fileURLWithPath: link).deletingLastPathComponent().appendingPathComponent($0).path
        }
        out.cliLinked = target.map { URL(fileURLWithPath: $0).standardizedFileURL.path == URL(fileURLWithPath: cliPath).standardizedFileURL.path } ?? false
        let claudeAccess = claudeMCPAccess(home: home)
        // Claude Code (волна 5): подключено = плагин стоит и читается из этого приложения.
        let (plugin, legacy, claude) = claudeState(home: home)
        out.claudePlugin = plugin
        out.claudeLegacy = legacy
        out.claudePath = claude
        out.installed[.claudeCode] = plugin.isCurrent(marketplace: AgentIntegration.pluginMarketplacePath(cliPath: cliPath))
        let pluginAccess: AgentIntegration.MCPAccess = plugin.state == .installed ? (plugin.allowNotes ? .writable : .readOnly) : .none
        let accesses = [pluginAccess, claudeAccess]
        let access: AgentIntegration.MCPAccess = accesses.contains(.writable) ? .writable : accesses.contains(.readOnly) ? .readOnly : .none
        out.mcpAccess[.claudeCode] = access
        out.agentAccess = plugin.state == .installed || !legacy.isEmpty || claudeAccess != .none
        // Предложения агента: MCP плагина запускается с `--proposals` (из ресурсов приложения), прежние
        // регистрации — по своим аргументам в `.claude.json`; Codex — ниже, по `config.toml`.
        out.proposalsReachable = plugin.state == .installed
            || AgentIntegration.claudeConfigFiles(home: home, environment: ProcessInfo.processInfo.environment)
                .contains { AgentIntegration.claudeMCPProposals(try? Data(contentsOf: $0)) }
        out.desktopPackage = fm.fileExists(atPath: AgentIntegration.claudeDesktopPackagePath(cliPath: cliPath))
        // Пакет Claude Desktop не обнаружить по файлам; раз его открывали — для текста согласия агент подключён.
        out.agentAccess = out.agentAccess || UserDefaults.standard.bool(forKey: Self.desktopOpenedKey)
        // Codex: подключено = плагин стоит, читается из этого приложения и его копия свежая.
        let (codexPlugin, codexLegacy, codex) = codexState(home: home, cliPath: cliPath)
        out.codexPlugin = codexPlugin
        // MCP плагина Codex запускается с `--read-only --proposals` — предложения ему доступны (w5-agent-ux).
        out.proposalsReachable = out.proposalsReachable || codexPlugin.state == .installed
        out.codexLegacy = codexLegacy
        out.codexPath = codex
        // Прежний способ (запасной путь без codex): все три записи на месте и скилл этой версии.
        for agent in AgentTarget.allCases where agent == .codex {
            let bundled = skills[agent]
            let plan = AgentIntegration.plan(agent, home: home, cliPath: cliPath, skill: bundled ?? "")
            var all = true
            var any = false
            for step in plan.steps {
                let present: Bool
                let current: Bool
                switch step.kind {
                case .writeFile:
                    // Скилл из прошлой версии приложения не знает новых инструментов: «Установить» снова.
                    let text = try? String(contentsOfFile: step.path, encoding: .utf8)
                    present = text != nil
                    current = text != nil && (bundled == nil || text == bundled)
                case .mergeHook:
                    present = AgentIntegration.hasHook(try? Data(contentsOf: URL(fileURLWithPath: step.path)))
                    current = present
                case .appendToml:
                    let toml = (try? String(contentsOfFile: step.path, encoding: .utf8)) ?? ""
                    let access = AgentIntegration.codexMCPAccess(toml)
                    out.mcpAccess[agent] = access
                    out.proposalsReachable = out.proposalsReachable || AgentIntegration.codexMCPProposals(toml)
                    present = access != .none
                    current = present
                case .manual, .runCommand, .moveToBackup, .removeHook, .removeTomlBlock:
                    continue  // в прежнем плане Codex таких шагов нет
                }
                all = all && current
                any = any || present
            }
            out.codexLegacyCurrent = all
            out.agentAccess = out.agentAccess || any
        }
        out.installed[.codex] = codexPlugin.isCurrent(marketplace: AgentIntegration.codexPluginMarketplacePath(cliPath: cliPath))
        if codexPlugin.state == .installed && out.mcpAccess[.codex] != .writable { out.mcpAccess[.codex] = .readOnly }
        out.agentAccess = out.agentAccess || codexPlugin.state == .installed
        out.agentFound = [".claude", ".codex"].contains { fm.fileExists(atPath: home.appendingPathComponent($0).path) }
        return out
    }

    // MARK: установка

    /// Прежний способ для Codex (запасной): скилл, хук и MCP прямо в `~/.codex`. Только когда команды codex нет.
    private func prepare(_ target: AgentTarget) {
        if target == .claudeCode { prepareClaude(); return }
        if prepareCodex() { return }
        let ru = L10n.isRussian
        let tools = model.agentTools
        guard fm.isExecutableFile(atPath: cliPath), let skill = skillText(target) else {
            tools.message = ru ? "В сборке нет bin/mostik или файлов команды /mostik — пересоберите приложение (scripts/bundle.sh)."
                               : "bin/mostik or the skill files are missing from the build — rebuild the app (scripts/bundle.sh)."
            return
        }
        let plan = AgentIntegration.plan(target, home: home, cliPath: cliPath, skill: skill)
        // Конфиг, который не разобрать, не трогаем: сразу говорим, а не после «Записать».
        for step in plan.writes where step.kind == .mergeHook {
            let data = try? Data(contentsOf: URL(fileURLWithPath: step.path))
            if (try? AgentIntegration.mergeHook(into: data, cliPath: cliPath)) == nil {
                tools.message = (ru ? "Файл не разобрать как JSON-объект, он не тронут: " : "Not a JSON object, left untouched: ")
                    + NSString(string: step.path).abbreviatingWithTildeInPath
                return
            }
        }
        let now = Date()
        var backups: [String: String] = [:]
        for step in plan.writes where fm.fileExists(atPath: step.path) {
            backups[step.path] = AgentIntegration.backupPath(for: step.path, now: now)
        }
        tools.message = nil
        let fallback = L("Команда codex не найдена, поэтому Mostik подключит Codex прежним способом: запишет файлы ниже. Когда codex появится, кнопка «Перейти на плагин…» переведёт на плагин.",
            "The codex command wasn’t found, so Mostik connects Codex the old way and writes the files below. Once codex is installed, Switch to plugin… moves it to the plugin.")
        tools.pending = .init(plan: plan, backups: backups, notices: target == .codex ? [fallback] : [])
    }

    private func install() {
        let ru = L10n.isRussian
        let tools = model.agentTools
        guard let pending = tools.pending else { return }
        tools.pending = nil
        // Плагин (Claude Code, Codex): команды агента, перенос и снятие прежнего. Прежний способ Codex — запись файлов ниже.
        if !pending.plan.steps.contains(where: { [.writeFile, .mergeHook, .appendToml].contains($0.kind) }) {
            installPlugin(pending); return
        }
        var written: [String] = []
        do {
            for step in pending.plan.writes {
                // Настройки агента бывают ссылкой в dotfiles: пишем в настоящий файл, ссылку не заменяем.
                guard let url = LinkedFile.target(of: URL(fileURLWithPath: step.path)) else {
                    throw CocoaError(.fileWriteInvalidFileName, userInfo: [NSFilePathErrorKey: step.path])
                }
                let current = try? Data(contentsOf: url)
                let next: Data?
                switch step.kind {
                case .writeFile:
                    let data = Data((step.content ?? "").utf8)
                    next = current == data ? nil : data
                case .mergeHook:
                    next = try AgentIntegration.mergeHook(into: current, cliPath: cliPath)
                case .appendToml:
                    next = AgentIntegration.appendCodexMCP(to: current.flatMap { String(data: $0, encoding: .utf8) }, cliPath: cliPath)
                        .map { Data($0.utf8) }
                case .manual, .runCommand, .moveToBackup, .removeHook, .removeTomlBlock:
                    next = nil
                }
                guard let next else { continue }
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                if current != nil, let backup = pending.backups[step.path], !fm.fileExists(atPath: backup) {
                    try fm.copyItem(at: url, to: URL(fileURLWithPath: backup))
                }
                try next.write(to: url, options: .atomic)
                written.append(NSString(string: step.path).abbreviatingWithTildeInPath)
            }
            var text = written.isEmpty ? (ru ? "Всё уже было установлено." : "Everything was already installed.")
                                        : (ru ? "Записано: " : "Written: ") + written.joined(separator: ", ") + "."
            text += ru ? " Новые сессии подхватят сами." : " New sessions pick it up."
            tools.message = text
        } catch {
            tools.message = (ru ? "Не удалось записать: " : "Couldn’t write: ") + error.localizedDescription
                + (written.isEmpty ? "" : (ru ? " Уже записано: " : " Already written: ") + written.joined(separator: ", "))
        }
        refresh()
    }

    // MARK: Claude Code — плагин (волна 5, решения 7 и 8)

    /// План «Подключить…» / «Перейти на плагин»: что Mostik запустит и что уберёт. Состояние читается заново,
    /// чтобы план не опирался на устаревший снимок.
    private func prepareClaude() {
        let ru = L10n.isRussian
        let tools = model.agentTools
        let market = AgentIntegration.pluginMarketplacePath(cliPath: cliPath)
        guard fm.fileExists(atPath: market + "/.claude-plugin/marketplace.json") else {
            tools.message = ru ? "В сборке нет плагина Claude Code (integrations/claude-plugin) — пересоберите приложение (scripts/bundle.sh)."
                               : "The Claude Code plugin (integrations/claude-plugin) is missing from the build — rebuild the app (scripts/bundle.sh)."
            return
        }
        let (status, legacy, claude) = Self.claudeState(home: home)
        let env = ProcessInfo.processInfo.environment
        if status.foreignMarketplace {
            tools.message = ru ? "В Claude Code уже есть другой маркетплейс с именем mostik — Mostik его не трогает. Удалите его (claude plugin marketplace remove mostik) и подключите снова."
                               : "Claude Code already has another marketplace named mostik — Mostik leaves it alone. Remove it (claude plugin marketplace remove mostik) and connect again."
            return
        }
        let now = Date()
        let dir = AgentIntegration.claudeConfigDir(home: home, environment: env)
        let plan = AgentIntegration.claudePluginPlan(configDir: dir, cliPath: cliPath, claudePath: claude, status: status,
                                                     legacy: legacy, now: now)
        guard !plan.steps.isEmpty else {
            tools.message = ru ? "Плагин уже подключён и читается из этого приложения." : "The plugin is already connected and read from this app."
            refresh()
            return
        }
        var backups: [String: String] = [:]
        for step in plan.steps where step.kind == .removeHook {
            backups[step.path] = AgentIntegration.backupPath(for: step.path, now: now)
        }
        var notices: [String] = []
        if let notice = AgentIntegration.migrationNotesNotice(legacy: legacy, status: status) { notices.append(notice) }
        if let warning = AgentIntegration.claudeConfigDirWarning(
            environment: env, homeClaudeJSONExists: fm.fileExists(atPath: home.appendingPathComponent(".claude.json").path),
            defaultDirHasSettings: fm.fileExists(atPath: home.appendingPathComponent(".claude/settings.json").path)) {
            notices.append(warning)
        }
        tools.message = nil
        tools.pending = .init(plan: plan, backups: backups, notices: notices)
    }

    // MARK: Codex — плагин (как у Claude Code)

    /// План «Подключить…» / «Перейти на плагин» / «Обновить…» для Codex. `false` — команды codex нет и плагин
    /// не стоит: тогда работает прежний способ (запасной), его лист готовит `prepare`.
    private func prepareCodex() -> Bool {
        let tools = model.agentTools
        let market = AgentIntegration.codexPluginMarketplacePath(cliPath: cliPath)
        guard fm.fileExists(atPath: market + "/.agents/plugins/marketplace.json") else {
            tools.message = L("В сборке нет плагина Codex (integrations/codex-plugin) — пересоберите приложение (scripts/bundle.sh).",
                              "The Codex plugin (integrations/codex-plugin) is missing from the build — rebuild the app (scripts/bundle.sh).")
            return true
        }
        let (status, legacy, codex) = Self.codexState(home: home, cliPath: cliPath)
        if codex == nil && status.state == .none { return false }
        if status.foreignMarketplace {
            tools.message = L("В Codex уже есть другой маркетплейс с именем mostik — Mostik его не трогает. Удалите его (codex plugin marketplace remove mostik) и подключите снова.",
                              "Codex already has another marketplace named mostik — Mostik leaves it alone. Remove it (codex plugin marketplace remove mostik) and connect again.")
            return true
        }
        let env = ProcessInfo.processInfo.environment
        let now = Date()
        let dir = AgentIntegration.codexHome(home: home, environment: env)
        let plan = AgentIntegration.codexPluginPlan(codexHome: dir, cliPath: cliPath, codexPath: codex, status: status,
                                                    legacy: legacy, now: now)
        guard !plan.steps.isEmpty else {
            tools.message = L("Плагин уже подключён и его копия в Codex свежая.", "The plugin is already connected and Codex’s copy is up to date.")
            refresh()
            return true
        }
        var backups: [String: String] = [:]
        for step in plan.steps where step.kind == .removeHook || step.kind == .removeTomlBlock {
            backups[step.path] = AgentIntegration.backupPath(for: step.path, now: now)
        }
        var notices: [String] = []
        if let notice = AgentIntegration.codexMigrationNotesNotice(legacy: legacy) { notices.append(notice) }
        if legacy.foreignMCP {
            notices.append(L("В config.toml есть другой сервер с именем mostik — Mostik его не трогает. Он будет мешать MCP плагина, пока вы его не переименуете или не уберёте.",
                             "config.toml has another server named mostik — Mostik leaves it alone. It will clash with the plugin’s MCP until you rename or remove it."))
        }
        if let warning = AgentIntegration.codexHomeWarning(
            environment: env, defaultConfigExists: fm.fileExists(atPath: home.appendingPathComponent(".codex/config.toml").path)) {
            notices.append(warning)
        }
        if let warning = AgentIntegration.codexAppLocationWarning(bundlePath: Bundle.main.bundlePath, home: home) {
            notices.append(warning)
        }
        tools.message = nil
        tools.pending = .init(plan: plan, backups: backups, notices: notices)
        return true
    }

    /// «Отключить…»: снять плагин и маркетплейс Mostik командами агента. Прежняя установка не трогается.
    private func prepareRemove(_ target: AgentTarget) {
        if target == .codex { prepareCodexRemove() } else { prepareClaudeRemove() }
    }

    private func prepareClaudeRemove() {
        let tools = model.agentTools
        let (status, _, claude) = Self.claudeState(home: home)
        let plan = AgentIntegration.claudePluginRemovePlan(claudePath: claude, status: status)
        guard !plan.steps.isEmpty else {
            tools.message = status.foreignMarketplace
                ? L("Маркетплейс mostik в Claude Code чужой — Mostik его плагин не снимает.", "The mostik marketplace in Claude Code isn’t Mostik’s — Mostik doesn’t remove its plugin.")
                : L("Плагин Mostik в Claude Code не стоит.", "The Mostik plugin isn’t installed in Claude Code.")
            refresh()
            return
        }
        tools.message = nil
        tools.pending = .init(plan: plan, backups: [:])
    }

    private func prepareCodexRemove() {
        let tools = model.agentTools
        let (status, _, codex) = Self.codexState(home: home, cliPath: cliPath)
        let plan = AgentIntegration.codexPluginRemovePlan(codexPath: codex, status: status)
        guard !plan.steps.isEmpty else {
            tools.message = status.foreignMarketplace
                ? L("Маркетплейс mostik в Codex чужой — Mostik его плагин не снимает.", "The mostik marketplace in Codex isn’t Mostik’s — Mostik doesn’t remove its plugin.")
                : L("Плагин Mostik в Codex не стоит.", "The Mostik plugin isn’t installed in Codex.")
            refresh()
            return
        }
        tools.message = nil
        tools.pending = .init(plan: plan, backups: [:])
    }

    // MARK: выполнение плана плагина

    /// Команды агента и снятие прежнего по плану плагина (`AgentPluginRunner`) для Claude Code и Codex.
    private func installPlugin(_ pending: AgentToolsModel.PendingPlan) {
        let plan = pending.plan
        let tools = model.agentTools
        let claude = plan.target == .claudeCode
        let program = claude ? "claude" : "codex"
        guard plan.steps.contains(where: { $0.kind != .manual }) else {
            // CLI не найден: команды — пользователю, Mostik сам ничего не меняет.
            tools.message = L("Команда \(program) не найдена. Выполните в Терминале: ", "The \(program) command wasn’t found. Run in Terminal: ")
                + plan.steps.map(\.preview).joined(separator: " && ")
            return
        }
        // CLI ищем заново: между листом и нажатием его могли поставить или убрать.
        let found = claude ? Self.claudeState(home: home).2 : Self.codexState(home: home, cliPath: cliPath).2
        if plan.steps.contains(where: { $0.kind == .runCommand }) && found == nil {
            tools.message = claude ? L("Команда claude не найдена — установите Claude Code и попробуйте снова.", "The claude command wasn’t found — install Claude Code and try again.")
                                   : L("Команда codex не найдена — установите Codex и попробуйте снова.", "The codex command wasn’t found — install Codex and try again.")
            return
        }
        let tool = found ?? ""
        let removing = plan.removesPlugin
        tools.busy = true
        Task { [weak self] in
            let outcome = await Task.detached(priority: .userInitiated) {
                // Копии файлов — под теми именами, что показал лист, а не со временем нажатия.
                AgentPluginRunner.run(plan, now: Date(), backups: pending.backups) { arguments, directory in
                    Self.runTool(tool, arguments, directory)
                }
            }.value
            guard let self else { return }
            tools.busy = false
            var text: String
            if outcome.stopped {
                text = removing ? L("Не удалось снять плагин: ", "Couldn’t remove the plugin: ") + (outcome.failures.first ?? "")
                                : L("Плагин не поставился, прежняя установка не тронута: ", "The plugin didn’t install; the old setup is untouched: ")
                                    + (outcome.failures.first ?? "")
            } else {
                text = outcome.done.isEmpty ? "" : L("Готово: ", "Done: ") + outcome.done.joined(separator: "; ") + "."
                if !outcome.failures.isEmpty {
                    text += (text.isEmpty ? "" : " ") + L("Не вышло: ", "Didn’t work: ") + outcome.failures.joined(separator: "; ") + "."
                }
                let manual = plan.steps.filter { $0.kind == .manual }.map(\.preview)
                if !manual.isEmpty {
                    text += L(" Выполните в Терминале: ", " Run in Terminal: ") + manual.joined(separator: " && ")
                }
                if !outcome.backups.isEmpty {
                    text += L(" Копии: ", " Backups: ") + outcome.backups.map { NSString(string: $0).abbreviatingWithTildeInPath }.joined(separator: ", ") + "."
                }
                if removing {
                    text += claude ? L(" Плагин Mostik снят из Claude Code; открытые сессии работают до перезапуска.", " The Mostik plugin is removed from Claude Code; open sessions keep it until restarted.")
                                   : L(" Плагин Mostik снят из Codex; открытые сессии работают до перезапуска.", " The Mostik plugin is removed from Codex; open sessions keep it until restarted.")
                } else if claude {
                    text += L(" Новые сессии Claude Code подхватят плагин сами.", " New Claude Code sessions pick up the plugin.")
                    // Прежняя регистрация разрешала запись: плагин встал только на чтение — говорим, как включить.
                    if let notice = pending.notices.first(where: { $0.contains(AgentIntegration.pluginNotesOption) }) {
                        text += " " + notice
                    }
                } else {
                    text += L(" Новые сессии Codex подхватят плагин сами.", " New Codex sessions pick up the plugin.")
                    // Прежний блок MCP разрешал запись: плагин встал только на чтение — повторяем, как добавить заметку.
                    if let notice = pending.notices.first(where: { $0.contains("mostik meetings note") }) {
                        text += " " + notice
                    }
                }
            }
            tools.message = text
            self.refresh()
        }
    }

    /// `claude …` / `codex …` без оболочки: argv как есть, рабочая папка — для `--scope local`, не дольше двух минут.
    private nonisolated static func runTool(_ tool: String, _ arguments: [String], _ directory: String) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        if !directory.isEmpty { process.currentDirectoryURL = URL(fileURLWithPath: directory) }
        process.environment = AgentIntegration.claudeCommandEnvironment(base: ProcessInfo.processInfo.environment, claudePath: tool)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return (-1, error.localizedDescription) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 120) { if process.isRunning { process.terminate() } }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    // MARK: Claude Desktop — пакет .mcpb (волна 5, решение 9)

    private nonisolated static let desktopOpenedKey = "agentTools.claudeDesktopOpened"

    /// Открыть `Mostik.mcpb` в Claude Desktop: установку пользователь подтверждает в его окне.
    private func openDesktopPackage() {
        let ru = L10n.isRussian
        let tools = model.agentTools
        let package = URL(fileURLWithPath: AgentIntegration.claudeDesktopPackagePath(cliPath: cliPath))
        guard fm.fileExists(atPath: package.path) else {
            tools.message = ru ? "В сборке нет Mostik.mcpb — пересоберите приложение (scripts/bundle.sh)." : "Mostik.mcpb is missing from the build — rebuild the app (scripts/bundle.sh)."
            return
        }
        guard let claude = NSWorkspace.shared.urlForApplication(withBundleIdentifier: AgentIntegration.claudeDesktopBundleID) else {
            tools.message = ru ? "Claude Desktop не найден. Установите его с claude.ai/download и нажмите снова."
                               : "Claude Desktop wasn’t found. Install it from claude.ai/download and click again."
            return
        }
        NSWorkspace.shared.open([package], withApplicationAt: claude, configuration: NSWorkspace.OpenConfiguration()) { [weak self] _, error in
            if error == nil { UserDefaults.standard.set(true, forKey: Self.desktopOpenedKey) }
            Task { @MainActor in
                self?.refresh()
                tools.message = error.map { (ru ? "Не удалось открыть пакет: " : "Couldn’t open the package: ") + $0.localizedDescription }
                    ?? (ru ? "Пакет открыт в Claude Desktop — подтвердите установку в его окне." : "The package is open in Claude Desktop — confirm the install there.")
            }
        }
    }
}

/// Пара строк интерфейса по языку приложения.
private func L(_ ru: String, _ en: String) -> String { L10n.isRussian ? ru : en }
