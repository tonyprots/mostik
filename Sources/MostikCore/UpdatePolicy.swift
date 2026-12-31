import Foundation

/// Автообновление через Sparkle 2: можно ли проверять обновления с тем, что лежит в Info.plist и в бандле.
///
/// Sparkle грузится в рантайме из `Contents/Frameworks`, поэтому сборка без него (swift run, CI) работает,
/// а пункт меню честно объясняет, почему проверка недоступна.
public enum UpdateAvailability: Equatable, Sendable {
    /// Лента задана, ключ на месте, фреймворк в бандле.
    case ready(feed: URL)
    /// В бандле нет Sparkle.framework (swift run или сборка без vendor/sparkle).
    case frameworkMissing
    /// `SUFeedURL` пустой, не https или заглушка — адрес ленты ещё не выбран.
    case feedNotConfigured
    /// Нет `SUPublicEDKey`: без ключа Sparkle откажется ставить обновление.
    case keyMissing
}

public enum UpdatePolicy {
    /// Хосты-заглушки: RFC 2606/6761 зарезервированы и никогда не резолвятся.
    public static let placeholderDomains = ["invalid", "example", "test", "localhost", "example.com", "example.org", "example.net"]

    public static func availability(feedURL: String?, publicKey: String?, frameworkPresent: Bool) -> UpdateAvailability {
        guard frameworkPresent else { return .frameworkMissing }
        guard let url = configuredFeed(feedURL) else { return .feedNotConfigured }
        let key = (publicKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // EdDSA-ключ ed25519 — 32 байта, в base64 это 44 символа.
        guard let raw = Data(base64Encoded: key), raw.count == 32 else { return .keyMissing }
        return .ready(feed: url)
    }

    /// Адрес ленты, если он настоящий: https и не зарезервированный хост.
    public static func configuredFeed(_ raw: String?) -> URL? {
        let text = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        if placeholderDomains.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            return nil
        }
        return url
    }

    /// Проверка обновлений всегда включена (решение автора): ни вопроса при первом запуске, ни выключателя.
    /// Без настоящей ленты Sparkle не запускается вовсе, проверять там нечего.
    public static func checksAutomatically(_ availability: UpdateAvailability) -> Bool {
        if case .ready = availability { return true }
        return false
    }

    /// Строка «Проверка обновлений» в сводке «Что уходит с этого Mac» — только с настоящей лентой.
    public static func showsUpdateLedgerLine(_ availability: UpdateAvailability) -> Bool {
        checksAutomatically(availability)
    }

    /// Пункт «Проверить обновления…» (меню строки меню) есть, только когда `SUFeedURL` — настоящий https-адрес.
    /// С заглушкой (`.invalid`, локальная сборка) пункта нет нигде; появится адрес ленты — пункт вернётся сам.
    /// Решает адрес, а не состояние Sparkle: без модуля Sparkle `availability` — `.frameworkMissing` и до проверки ленты.
    public static func showsCheckForUpdates(feedURL: String?) -> Bool {
        configuredFeed(feedURL) != nil
    }

    /// Текст для пункта «Проверить обновления…», когда проверка недоступна; nil — окна нет.
    public static func unavailableMessage(_ availability: UpdateAvailability, russian: Bool) -> (title: String, body: String)? {
        switch availability {
        case .ready:
            return nil
        case .frameworkMissing:
            return russian
                ? ("Обновления недоступны", "Эта сборка Mostik собрана без модуля обновлений. Новую версию можно поставить из .dmg.")
                : ("Updates unavailable", "This build of Mostik was made without the update module. Install a new version from the .dmg.")
        case .feedNotConfigured:
            // Пункта «Проверить обновления…» с заглушкой ленты нет (`showsCheckForUpdates`) — объяснять нечего.
            return nil
        case .keyMissing:
            return russian
                ? ("Обновления недоступны", "В сборке нет ключа проверки обновлений, поэтому Mostik не станет их ставить.")
                : ("Updates unavailable", "This build has no update verification key, so Mostik will not install updates.")
        }
    }
}

// MARK: - Тихая установка

/// Что показать об обновлении в меню, в главном окне и в подвале Настроек. Строка — версия из ленты.
public enum UpdateNotice: Equatable, Sendable {
    case none
    /// Скачивается в фоне: нажимать ещё нечего.
    case downloading(String)
    /// Скачано и проверено: встанет само в тихий момент, при выходе или по кнопке.
    case ready(String)
    /// Кнопку нажали посреди записи или расшифровки: встанет, когда работа закончится.
    case afterWork(String)
    /// Mostik перезапускается.
    case installing(String)
    /// Само не ставится (человек снял галочку в окне Sparkle или нужен пароль администратора): кнопка открывает окно Sparkle.
    case available(String)
    /// Подписано иначе (`UpdateRequirement`): только вручную из `.dmg`, кнопка открывает объяснение.
    case manual(String)

    /// Есть что нажать: пункт «Проверить обновления…» уступает место кнопке.
    public var actionable: Bool {
        switch self {
        case .ready, .available, .manual: true
        case .none, .downloading, .afterWork, .installing: false
        }
    }
}

/// Когда скачанное обновление ставится без вопроса. Перезапуск занимает секунды, но диктовку, встречу
/// и открытое окно он обрывать не должен.
public enum QuietInstall {
    /// Столько никто не трогал клавиатуру и мышь: человек отошёл или смотрит, а не работает.
    public static let idleSeconds: TimeInterval = 5 * 60
    /// Перезапуск не состоялся — сам Mostik пробует снова не раньше.
    public static let retrySeconds: TimeInterval = 60 * 60

    /// Почему скачанное обновление ещё ждёт. Значение идёт в журнал.
    public enum Obstacle: String, Sendable {
        case work, window, call, person
    }

    /// Что мешает поставить обновление сейчас; `nil` — можно.
    /// `requested` — нажали «Обновить»: ждать отхода от Mac не нужно, ждать конца работы — нужно всегда.
    /// `away` — экран заблокирован или погашен: человека за Mac точно нет, пять минут не ждём. Иначе ноутбук,
    /// который засыпает раньше, не обновился бы никогда.
    public static func obstacle(requested: Bool, busy: Bool, windowOpen: Bool, onCall: Bool,
                                away: Bool, idle: TimeInterval) -> Obstacle? {
        if busy { return .work }
        if requested { return nil }
        if windowOpen { return .window }
        if onCall { return .call }
        return away || idle >= idleSeconds ? nil : .person
    }
}

// MARK: - Требование подписи (designated requirement)

/// Сверка требования подписи установленного Mostik и предложенного обновления.
///
/// macOS выдаёт разрешения (микрофон, Универсальный доступ, «Запись экрана», звук системы) по
/// требованию подписи. Sparkle при верной подписи EdDSA ставит и сборку с другим сертификатом, после
/// чего macOS молча забывает все разрешения. Поэтому требование собранного приложения пишется в ленту
/// (`<mostik:designatedRequirement>`, `scripts/appcast.py`), а Mostik до загрузки сравнивает его со своим.
public enum UpdateRequirementVerdict: Equatable, Sendable {
    /// Требование то же — разрешения переживут обновление.
    case same
    /// Обновление подписано иначе: после установки macOS спросит все разрешения заново.
    case changed(installed: String, offered: String)
    /// Лента не сообщает требование подписи — проверить нечем, молча не ставим.
    case offeredUnknown
    /// Своё требование прочитать не удалось (сборка без подписи, swift run).
    case installedUnknown
}

public enum UpdateRequirement {
    /// Элемент `<item>` в ленте; Sparkle кладёт его в `SUAppcastItem.propertiesDictionary` под этим именем.
    public static let appcastElement = "mostik:designatedRequirement"

    /// Текст требования без `designated => `, с одиночными пробелами и хешами `H"…"` в нижнем регистре:
    /// `codesign -d -r-` и `SecRequirementCopyString` пишут одно и то же по-разному.
    public static func normalized(_ raw: String?) -> String? {
        var text = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("designated =>") { text = String(text.dropFirst("designated =>".count)) }
        text = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !text.isEmpty else { return nil }
        var out = ""
        var rest = Substring(text)
        while let open = rest.range(of: "H\"") {
            out += rest[..<open.upperBound]
            rest = rest[open.upperBound...]
            guard let close = rest.firstIndex(of: "\"") else { break }
            out += rest[..<close].lowercased()
            rest = rest[close...]
        }
        return out + rest
    }

    /// Требование из свойств элемента ленты: ключ с префиксом пространства имён или без него.
    public static func offered(in properties: [String: Any]) -> String? {
        let suffix = ":designatedRequirement"
        let value = properties[appcastElement]
            ?? properties.first(where: { $0.key == "designatedRequirement" || $0.key.hasSuffix(suffix) })?.value
        return normalized(value as? String)
    }

    public static func verdict(installed: String?, offered: String?) -> UpdateRequirementVerdict {
        guard let mine = normalized(installed) else { return .installedUnknown }
        guard let theirs = normalized(offered) else { return .offeredUnknown }
        return mine == theirs ? .same : .changed(installed: mine, offered: theirs)
    }

    /// Можно ли ставить молча. Всё, кроме `.same`, — объяснение и ручная установка из `.dmg`.
    public static func allowsUpdate(_ verdict: UpdateRequirementVerdict) -> Bool {
        verdict == .same
    }

    /// Откуда скачать новую версию для кнопки в окне отказа: `.dmg` из ленты, иначе страница версии.
    /// Только https — адрес пришёл из сети, и открывать в браузере что попало не нужно.
    public static func downloadURL(fileURL: URL?, infoURL: URL?) -> URL? {
        [fileURL, infoURL].compactMap { $0 }.first { $0.scheme?.lowercased() == "https" && $0.host != nil }
    }

    /// Кнопки окна отказа: скачать новую версию и закрыть окно.
    public static func buttons(russian: Bool) -> (download: String, later: String) {
        russian ? ("Скачать", "Позже") : ("Download", "Later")
    }

    /// Объяснение, почему обновление не ставится само, и что делать по шагам. `version` — версия из ленты;
    /// `canDownload` — в окне есть кнопка «Скачать» (`downloadURL`), иначе текст отправляет на GitHub.
    public static func blockedMessage(_ verdict: UpdateRequirementVerdict, version: String,
                                      russian: Bool, canDownload: Bool = true) -> (title: String, body: String)? {
        let v = version.isEmpty ? "" : " \(version)"
        let get = canDownload
            ? (russian ? "Нажмите «Скачать»" : "Click Download")
            : (russian ? "Скачайте новую версию со страницы Mostik на GitHub (github.com/tonyprots/mostik/releases)"
                       : "Download the new version from Mostik’s GitHub page (github.com/tonyprots/mostik/releases)")
        let install = russian
            ? "\(get), откройте скачанный файл и перетащите Mostik в папку «Программы», согласившись заменить старую копию."
            : "\(get), open the downloaded file and drag Mostik to the Applications folder, replacing the old copy."
        let permissions = russian
            ? "Затем включите Mostik заново в Системных настройках → Конфиденциальность и безопасность: «Микрофон», «Универсальный доступ» и «Запись экрана и системного звука»."
            : "Then turn Mostik back on in System Settings → Privacy & Security: Microphone, Accessibility and Screen & System Audio Recording."
        let once = russian
            ? "Это нужно один раз: следующие версии установятся сами."
            : "You only need to do this once: later versions will install by themselves."
        switch verdict {
        case .same:
            return nil
        case .changed:
            return russian
                ? ("Mostik\(v) нужно установить вручную",
                   "Эта копия Mostik подписана не так, как новая версия, поэтому обновиться сама не может. \(install) \(permissions) \(once)")
                : ("Install Mostik\(v) manually",
                   "This copy of Mostik is signed differently from the new version, so it can’t update itself. \(install) \(permissions) \(once)")
        case .offeredUnknown:
            return russian
                ? ("Mostik\(v) нужно установить вручную",
                   "Mostik не смог проверить подпись новой версии и не стал ставить её сам, чтобы macOS не забыла его разрешения. \(install)")
                : ("Install Mostik\(v) manually",
                   "Mostik couldn’t check how the new version is signed, so it won’t install it by itself and risk macOS forgetting its permissions. \(install)")
        case .installedUnknown:
            return russian
                ? ("Эта копия Mostik не обновляется сама",
                   "У этой копии нет постоянной подписи, и после обновления macOS забыла бы разрешения Mostik. \(install) \(permissions) \(once)")
                : ("This copy of Mostik doesn’t update itself",
                   "This copy has no stable signature, so after an update macOS would forget Mostik’s permissions. \(install) \(permissions) \(once)")
        }
    }
}
