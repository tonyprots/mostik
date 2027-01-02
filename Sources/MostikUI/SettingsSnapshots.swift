import SwiftUI
import MostikCore

/// Снимки Настроек по разделам: `settings-<раздел>.png`,
/// «Встречи» — `settings-meetings-pane` (имя `settings-meetings` занято снимком одной группы).
/// Кадр — вкладка Настроек без переключателя вкладок высотой под содержимое раздела, но не ниже её минимальной высоты 520 pt;
/// `main-settings-tab` — всё главное окно на вкладке Настроек.
/// Отдельно — «Распознавание», когда чего-то не хватает: модель качается, проверка нашла проблемы.
extension Snapshots {
    static func settingsPaneShot(_ pane: SettingsPane) -> (name: String, height: CGFloat) {
        switch pane {
        case .general: return ("settings-general", 1200)
        case .text: return ("settings-text", 1760)
        case .meetings: return ("settings-meetings-pane", 1420)
        case .agents: return ("settings-agents", 1400)
        case .recognition: return ("settings-recognition", 620)
        case .privacy: return ("settings-privacy", 1440)
        }
    }

    /// Каталог моделей как в манифесте движка (`engine/mostik_engine/models_manifest.json`).
    static func demoModelRows(llmInstalled: Bool = true) -> [ModelRow] {
        [
            ModelRow(key: "silero-vad", label: "Silero VAD", purpose: "vad", required: true, size: 2_327_554, installed: true),
            ModelRow(key: "gigaam-v4", label: "GigaAM v4 E2E RNNT", purpose: "ru", required: true, size: 946_998_954, installed: true),
            ModelRow(key: "gigaam-dev", label: "GigaAM-Dev", purpose: "ru-dev", required: false, size: 7_319_079, installed: false, missingBytes: 7_319_079),
            ModelRow(key: "whisper-turbo", label: "Whisper large-v3-turbo (MLX)", purpose: "en", required: true, size: 1_618_633_596, installed: true),
            ModelRow(key: "parakeet-v3", label: "Parakeet TDT 0.6B v3", purpose: "eu", required: false, size: 660_024_433, installed: true),
            ModelRow(key: "gemma-4-e2b", label: "Gemma 4 E2B", purpose: "llm", required: false, size: 3_583_086_498,
                     installed: llmInstalled, missingBytes: llmInstalled ? 0 : 3_583_086_498),
        ]
    }

    @MainActor
    static func settingsDemo(_ pane: SettingsPane, reveal: String? = nil) -> AppModel {
        let model = demoModel()
        model.settingsPane = pane
        model.settingsReveal = reveal
        model.doctor.checks = doctorAllGood()
        model.engineNetworkBlocked = true
        model.fileVaultOn = true
        model.updatesConfigurable = true
        model.updatesCheckable = true
        model.appVersion = "0.1.4 (421)"
        model.agentTools.cliPath = L10n.neutralName ? "/Applications/App.app/Contents/MacOS/app"
                                                    : "/Applications/Mostik.app/Contents/MacOS/mostik"
        if L10n.neutralName {
            model.settings.projectPath = model.settings.projectPath.map { UIText.neutralize($0, russian: L10n.isRussian) }
            model.settings.enginePython = UIText.neutralize(model.settings.enginePython, russian: L10n.isRussian)
        }
        model.agentTools.agentFound = true
        model.models.update(demoModelRows())
        if pane == .text {
            model.settings.polish = PolishSettings(backend: .mlx, style: .business,
                                                   forcedOff: ["ru.keepcoder.Telegram"])
            model.polishAvailable = ["claude": true, "mlx": true]
        }
        return model
    }

    @MainActor
    static func renderSettingsPanes(to dir: URL) {
        // Настройки — вкладка главного окна (B1): кадр всего окна с переключателем вкладок сверху.
        for dark in [false, true] {
            let model = settingsDemo(.general)
            model.selectedTab = .settings
            write(MainWindowView(model: model), "main-settings-tab" + (dark ? "-dark" : ""), dir,
                  width: 1080, height: 760, dark: dark)
        }
        for pane in SettingsPane.allCases {
            let shot = settingsPaneShot(pane)
            for dark in [false, true] {
                write(SettingsWindowView(model: settingsDemo(pane)), shot.name + (dark ? "-dark" : ""), dir,
                      width: 900, height: shot.height, dark: dark)
            }
        }
        // Проверка вёрстки (обрезанные строки, зазоры) в свёрнутых группах: только по MOSTIK_SNAPSHOT_SETTINGS_OPEN=1,
        // в docs/snapshots эти кадры не идут.
        if ProcessInfo.processInfo.environment["MOSTIK_SNAPSHOT_SETTINGS_OPEN"] == "1" {
            for (pane, reveal, name) in [(SettingsPane.general, "triggers", "general-triggers"), (.text, "voice", "text-voice"),
                                         (.text, "styles", "text-styles"), (.agents, "more", "agents-more")] {
                write(SettingsWindowView(model: settingsDemo(pane, reveal: reveal)), "check-settings-" + name, dir,
                      width: 900, height: 2400)
            }
        }
        do {
            let m = settingsDemo(.recognition)
            m.settings.developerTerms = true
            m.settings.polish.backend = .mlx
            m.models.rows = demoModelRows().map { row in
                row.purpose == "ru" ? ModelRow(key: row.key, label: row.label, purpose: row.purpose, required: true, size: row.size,
                                               installed: false, missingBytes: row.size) : row
            }
            m.models.known = true
            m.models.start(["gigaam-v4"])
            m.models.start(["gigaam-dev"])
            m.models.progressed(key: "gigaam-v4", done: 412_000_000, total: 946_998_954)
            m.doctor.checks = doctorProblems()
            write(SettingsWindowView(model: m), "check-settings-recognition-problems", dir, width: 900, height: 1320, dark: true)
        }
        // Пауза, сроки хранения и выключенный FileVault; рядом — «Текст» с выбранным облаком на паузе.
        for pane in [SettingsPane.privacy, .text] {
            let sealed = settingsDemo(pane)
            sealed.settings.polish = PolishSettings(backend: .claude, cloudConsent: true)
            sealed.settings.sendNothing = true
            sealed.settings.meetingAudioDays = 30
            sealed.settings.meetingDays = 365
            sealed.fileVaultOn = false
            write(SettingsWindowView(model: sealed), "check-" + settingsPaneShot(pane).name + "-sealed", dir,
                  width: 900, height: settingsPaneShot(pane).height + 120, dark: false)
        }
        // Сводка, когда наружу уходит всё, что может: облако, агент, календарь, своя команда.
        let open = settingsDemo(.privacy)
        open.settings.polish = PolishSettings(backend: .claude, cloudConsent: true)
        open.settings.voiceEdit = true
        open.settings.voiceIntents.enabled = true
        open.settings.grantMeetingAI()
        open.settings.agentContext.askCloud = true
        open.settings.calendarEnabled = true
        open.settings.calendarAccounts.google = CalendarAccounts.Account(login: "alex@example.com", calendars: [RemoteCalendar(id: "work", name: "Work")])
        open.settings.meetingHook = MeetingHookSettings(enabled: true, command: "~/bin/after-meeting.sh")
        open.agentTools.agentAccess = true
        write(SettingsWindowView(model: open), "settings-privacy-open", dir, width: 900, height: 1300)
    }
}
