import Foundation

/// Выполнение плана плагина Claude Code (`claudePluginPlan`) и Codex (`codexPluginPlan`): команды `claude`/`codex`,
/// перенос скилла в копию, снятие своего хука и своего блока MCP из `config.toml`. Команды запускает переданное замыкание — в приложении `Process`, в тестах заглушка;
/// файлы — `FileManager`, поэтому всё проверяется на временной папке.
///
/// Порядок: шаги идут как в плане (сначала плагин, потом снятие прежнего). Сбой установки плагина
/// останавливает всё — прежняя установка не тронута. Сбой при снятии прежнего записывается, остальные
/// шаги снятия выполняются: каждый из них касается только своей записи.
public enum AgentPluginRunner {
    /// Код выхода и вывод команды (stdout и stderr вместе).
    public typealias Command = (_ arguments: [String], _ directory: String) -> (status: Int32, output: String)

    public struct Outcome: Equatable, Sendable {
        /// Что сделано — по строке на шаг, для сообщения в Настройках.
        public var done: [String] = []
        /// Что не вышло; первая строка — причина остановки, если установка плагина не прошла.
        public var failures: [String] = []
        /// Установка плагина не прошла — прежняя установка не снималась.
        public var stopped = false
        /// Копии, сделанные перед правкой: прежний settings.json, папка скилла.
        public var backups: [String] = []
        public init() {}
    }

    /// `backups` — пути копий, показанные в листе (по пути шага): копия ложится туда, а не под новым временем.
    public static func run(_ plan: AgentInstallPlan, now: Date, backups: [String: String] = [:],
                           fileManager fm: FileManager = .default, command: Command) -> Outcome {
        var out = Outcome()
        for step in plan.steps {
            switch step.kind {
            case .runCommand:
                let installing = step.arguments.first == "plugin"
                if !step.path.isEmpty {
                    var isDir: ObjCBool = false
                    guard fm.fileExists(atPath: step.path, isDirectory: &isDir), isDir.boolValue else {
                        out.failures.append(step.preview + " — " + UIText.pick("папки проекта больше нет, регистрация осталась",
                                                                                 "the project folder is gone, the registration stays"))
                        continue
                    }
                }
                let result = command(step.arguments, step.path)
                if result.status == 0 {
                    out.done.append(step.preview)
                } else {
                    out.failures.append(step.preview + " — " + tail(result.output))
                    if installing { out.stopped = true; return out }
                }
            case .moveToBackup:
                guard let backup = step.content else { continue }
                let source = URL(fileURLWithPath: step.path)
                // Нет папки (уже перенесли) — шаг сделан. Ссылку из dotfiles переносим как ссылку.
                guard (try? fm.attributesOfItem(atPath: source.path)) != nil else { continue }
                var target = URL(fileURLWithPath: backup)
                var n = 2
                while fm.fileExists(atPath: target.path) { target = URL(fileURLWithPath: backup + "-\(n)"); n += 1 }
                do {
                    try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.moveItem(at: source, to: target)
                    out.done.append(tilde(source.path) + " → " + tilde(target.path))
                    out.backups.append(target.path)
                } catch {
                    out.failures.append(tilde(source.path) + " — " + error.localizedDescription)
                }
            case .removeHook:
                do {
                    // Настройки бывают ссылкой в dotfiles: правим настоящий файл, ссылку не заменяем.
                    guard let url = LinkedFile.target(of: URL(fileURLWithPath: step.path), fileManager: fm) else {
                        throw CocoaError(.fileReadInvalidFileName, userInfo: [NSFilePathErrorKey: step.path])
                    }
                    guard let current = try? Data(contentsOf: url) else { continue }
                    guard let next = try AgentIntegration.removeOwnHooks(from: current) else { continue }
                    let backup = backups[step.path] ?? AgentIntegration.backupPath(for: step.path, now: now)
                    if !fm.fileExists(atPath: backup) { try current.write(to: URL(fileURLWithPath: backup), options: .withoutOverwriting) }
                    try next.write(to: url, options: .atomic)
                    out.done.append(tilde(step.path))
                    out.backups.append(backup)
                } catch {
                    out.failures.append(tilde(step.path) + " — " + error.localizedDescription)
                }
            case .removeTomlBlock:
                do {
                    guard let url = LinkedFile.target(of: URL(fileURLWithPath: step.path), fileManager: fm) else {
                        throw CocoaError(.fileReadInvalidFileName, userInfo: [NSFilePathErrorKey: step.path])
                    }
                    guard let current = try? Data(contentsOf: url) else { continue }
                    guard let text = String(data: current, encoding: .utf8) else {
                        throw CocoaError(.fileReadInapplicableStringEncoding, userInfo: [NSFilePathErrorKey: step.path])
                    }
                    guard let next = AgentIntegration.removeCodexMCP(from: text) else { continue }
                    let backup = backups[step.path] ?? AgentIntegration.backupPath(for: step.path, now: now)
                    if !fm.fileExists(atPath: backup) { try current.write(to: URL(fileURLWithPath: backup), options: .withoutOverwriting) }
                    try Data(next.utf8).write(to: url, options: .atomic)
                    out.done.append(tilde(step.path))
                    out.backups.append(backup)
                } catch {
                    out.failures.append(tilde(step.path) + " — " + error.localizedDescription)
                }
            case .writeFile, .mergeHook, .appendToml, .manual:
                continue
            }
        }
        return out
    }

    /// Хвост вывода `claude`/`codex` для сообщения: последние строки, не больше 300 знаков.
    public static func tail(_ output: String) -> String {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let text = lines.suffix(3).joined(separator: " ")
        return text.isEmpty ? UIText.pick("без вывода", "no output") : String(text.suffix(300))
    }

    private static func tilde(_ path: String) -> String { NSString(string: path).abbreviatingWithTildeInPath }
}
