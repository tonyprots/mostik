import Foundation
import MostikCore

/// Делегат Sparkle (`SPUUpdaterDelegate`) без линковки фреймворка: Sparkle спрашивает методы через
/// `respondsToSelector:`, объекты Sparkle читаются через KVC.
///
/// 1. Обновление с другим требованием подписи не ставится молча (`UpdateRequirement`): Sparkle принял бы
///    его по верной подписи EdDSA, а macOS забыла бы разрешения Mostik. Объяснение с кнопкой «Скачать»
///    показывает `onBlocked`: по кнопке «Проверить обновления…» — сразу, после фоновой проверки — по кнопке
///    в интерфейсе (`onEvent(.blocked)`), чтобы окно не выскочило посреди диктовки или встречи.
///    Sparkle получает ошибку `SUInstallationCanceledError` и своего окна не показывает (Sparkle 2.10,
///    `SPUUIBasedUpdateDriver._abortUpdateWithError`), иначе окон было бы два и в его окне нет ссылки.
/// 2. Перезапуск после установки ждёт, пока идёт запись (`isBusy`): иначе он оборвал бы встречу.
/// 3. Скачанное в фоне обновление Sparkle отдаёт блоком немедленной установки: когда его вызвать, решает
///    `SparkleUpdater` (`onEvent(.downloaded)`). Не вызвали — Sparkle поставит обновление при выходе.
/// 4. Своё окно по расписанию Sparkle не показывает (`SPUStandardUserDriverDelegate`): вместо него — плашка.
///
/// Файл собирается и в пробу цепочки обновления (`scripts/update-e2e.sh`) вместе с `UpdatePolicy.swift`.
public class SparkleUpdateGuard: NSObject {
    /// Шаги фоновой проверки. Приходят на главном потоке.
    public enum Event {
        case downloading(version: String)
        /// Скачано, проверено и ждёт: `install` ставит и перезапускает, его можно вызвать повторно.
        case downloaded(version: String, install: () -> Void)
        /// Sparkle нужен ответ человека; окно откроет `checkForUpdates`.
        case needsAttention(version: String)
        case attentionOver
        case blocked(version: String, title: String, body: String, download: URL?)
        /// Проверка закончилась или прервалась: скачанного обновления больше нет.
        case finished
        /// Только для журнала: проверка прошла, сорвалась или назначена. Без этого не понять, почему Mostik не обновился.
        case note(String)
    }

    public static let errorDomain = "app.mostik.update"
    /// `SUSparkleErrorDomain` / `SUInstallationCanceledError` из `SUErrors.h`: отмена без окна ошибки.
    static let sparkleErrorDomain = "SUSparkleErrorDomain"
    static let sparkleCanceledCode = 4007
    /// `SUNoUpdateError`: новой версии нет, это не сбой.
    static let sparkleNoUpdateCode = 1001

    private let hostBundleURL: URL
    private let russian: Bool
    private let isBusy: () -> Bool
    private let onBlocked: (_ title: String, _ body: String, _ download: URL?) -> Void
    private let onEvent: ((Event) -> Void)?
    private var waitTimer: Timer?
    /// Идёт фоновая проверка, а не проверка по кнопке: у той своё окно Sparkle.
    private var background = false

    /// Без `onEvent` поведение Sparkle стандартное: окна по расписанию и установка при выходе.
    public init(hostBundleURL: URL, russian: Bool, isBusy: @escaping () -> Bool = { false },
                onEvent: ((Event) -> Void)? = nil,
                onBlocked: @escaping (_ title: String, _ body: String, _ download: URL?) -> Void) {
        self.hostBundleURL = hostBundleURL
        self.russian = russian
        self.isBusy = isBusy
        self.onEvent = onEvent
        self.onBlocked = onBlocked
    }

    /// Вердикт для элемента ленты: требование установленной копии против требования из ленты.
    public func verdict(for item: NSObject) -> UpdateRequirementVerdict {
        let properties = item.value(forKey: "propertiesDictionary") as? [String: Any] ?? [:]
        return UpdateRequirement.verdict(installed: CodeRequirement.designated(at: hostBundleURL),
                                         offered: UpdateRequirement.offered(in: properties))
    }

    /// `-updater:shouldProceedWithUpdate:updateCheck:error:` (Sparkle ≥ 2.4). `updateCheck`: 0 — по кнопке
    /// пользователя, 1 — фоновая, 2 — только узнать о версии.
    @objc(updater:shouldProceedWithUpdate:updateCheck:error:)
    public func updater(_ updater: NSObject, shouldProceedWithUpdate item: NSObject, updateCheck: Int) throws {
        background = updateCheck == 1
        let verdict = verdict(for: item)
        guard !UpdateRequirement.allowsUpdate(verdict) else { return }
        let version = Self.version(item)
        let download = UpdateRequirement.downloadURL(fileURL: item.value(forKey: "fileURL") as? URL,
                                                     infoURL: item.value(forKey: "infoURL") as? URL)
        let message = UpdateRequirement.blockedMessage(verdict, version: version, russian: russian,
                                                       canDownload: download != nil)
            ?? (title: "Mostik", body: "")
        NSLog("Mostik: обновление \(version) не ставится — \(verdict)")
        onEvent?(.note("blocked \(version): other signing requirement"))
        if background, let onEvent {
            onEvent(.blocked(version: version, title: message.title, body: message.body, download: download))
        } else {
            onBlocked(message.title, message.body, download)
        }
        throw NSError(domain: Self.sparkleErrorDomain, code: Self.sparkleCanceledCode, userInfo: [
            NSLocalizedDescriptionKey: message.title,
            NSLocalizedRecoverySuggestionErrorKey: message.body,
            NSUnderlyingErrorKey: NSError(domain: Self.errorDomain, code: 1),
        ])
    }

    /// `-updater:shouldPostponeRelaunchForUpdate:untilInvokingBlock:`: идёт запись — перезапуск после неё.
    @objc(updater:shouldPostponeRelaunchForUpdate:untilInvokingBlock:)
    public func updater(_ updater: NSObject, shouldPostponeRelaunchForUpdate item: NSObject,
                        untilInvokingBlock handler: @escaping @convention(block) () -> Void) -> Bool {
        guard isBusy() else { return false }
        NSLog("Mostik: обновление установится после записи")
        waitTimer?.invalidate()
        waitTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] timer in
            guard let self, !self.isBusy() else { return }
            timer.invalidate()
            self.waitTimer = nil
            handler()
        }
        return true
    }

    @objc(updater:didAbortWithError:)
    public func updater(_ updater: NSObject, didAbortWithError error: NSError) {
        NSLog("Mostik: обновление прервано: \(error.domain) \(error.code) \(error.localizedDescription)")
        if error.domain == Self.sparkleErrorDomain, error.code == Self.sparkleNoUpdateCode {
            onEvent?(.note("check: no new version"))
        } else {
            let cause = (error.userInfo[NSUnderlyingErrorKey] as? NSError).map { ", \($0.domain) \($0.code)" } ?? ""
            onEvent?(.note("check failed: \(error.domain) \(error.code)\(cause)"))
        }
        onEvent?(.finished)
    }

    @objc(updater:didFindValidUpdate:)
    public func updater(_ updater: NSObject, didFindValidUpdate item: NSObject) {
        onEvent?(.note("check: found \(Self.version(item))"))
    }

    @objc(updater:willScheduleUpdateCheckAfterDelay:)
    public func updater(_ updater: NSObject, willScheduleUpdateCheckAfterDelay delay: TimeInterval) {
        onEvent?(.note("next check in \(Int((delay / 60).rounded(.up))) min"))
    }

    // MARK: фоновая загрузка

    @objc(updater:willDownloadUpdate:withRequest:)
    public func updater(_ updater: NSObject, willDownloadUpdate item: NSObject, with request: NSMutableURLRequest) {
        if background { onEvent?(.downloading(version: Self.version(item))) }
    }

    /// `true` — момент установки выбираем мы; при выходе Sparkle поставит обновление в любом случае.
    @objc(updater:willInstallUpdateOnQuit:immediateInstallationBlock:)
    public func updater(_ updater: NSObject, willInstallUpdateOnQuit item: NSObject,
                        immediateInstallationBlock install: @escaping @convention(block) () -> Void) -> Bool {
        guard let onEvent else { return false }
        onEvent(.downloaded(version: Self.version(item), install: install))
        return true
    }

    @objc(updater:didFinishUpdateCycleForUpdateCheck:error:)
    public func updater(_ updater: NSObject, didFinishUpdateCycleFor updateCheck: Int, error: NSError?) {
        onEvent?(.finished)
    }

    // MARK: окна Sparkle (SPUStandardUserDriverDelegate)

    @objc public var supportsGentleScheduledUpdateReminders: Bool { onEvent != nil }

    /// Найденное по расписанию показываем плашкой, а не окном поверх работы. Проверку по кнопке Sparkle показывает сам.
    @objc(standardUserDriverShouldHandleShowingScheduledUpdate:andInImmediateFocus:)
    public func standardUserDriverShouldHandleShowingScheduledUpdate(_ item: NSObject, andInImmediateFocus focus: Bool) -> Bool {
        onEvent == nil
    }

    @objc(standardUserDriverWillHandleShowingUpdate:forUpdate:state:)
    public func standardUserDriverWillHandleShowingUpdate(_ handled: Bool, forUpdate item: NSObject, state: NSObject) {
        if !handled { onEvent?(.needsAttention(version: Self.version(item))) }
    }

    @objc public func standardUserDriverWillFinishUpdateSession() { onEvent?(.attentionOver) }

    private static func version(_ item: NSObject) -> String {
        item.value(forKey: "displayVersionString") as? String ?? ""
    }
}
