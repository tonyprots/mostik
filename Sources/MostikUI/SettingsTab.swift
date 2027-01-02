import AppKit
import SwiftUI
import MostikCore

/// Вкладка «Настройки» главного окна (отзыв автора, B1; имя осталось от отдельного окна R3b):
/// боковая панель с разделами и поиском, справа форма раздела. Открывается ⌘, и ссылками
/// `AppModel.openSettings(_:)`; снимки рендерят её и сами по себе, без панели вкладок.
/// Согласие на облако для причёсывания даётся только здесь — на месте выбора в разделе «Текст».
public struct SettingsWindowView: View {
    @ObservedObject var model: AppModel

    public init(model: AppModel) { self.model = model }

    public var body: some View {
        SettingsTab(model: model)
            .frame(minWidth: 760, minHeight: 520)
            .background(Palette.canvas)
            .foregroundStyle(Palette.ink)
            .onAppear { model.onSettingsShown() }
    }
}

/// Перерисовывает содержимое, когда меняется вложенная модель: за ней `AppModel` сам не следит.
private struct Observing<Object: ObservableObject, Content: View>: View {
    @ObservedObject var object: Object
    @ViewBuilder var content: () -> Content
    var body: some View { content() }
}

/// Содержимое вкладки Настроек (П9-А): слева разделы и поиск, справа форма раздела.
/// Каждое изменение сразу уходит в `onUpdateSettings`. Полный перечень настроек и их разделов —
/// `SettingsIndex`; что ни одна настройка старого экрана не потерялась, проверяет SettingsInventoryTests.
struct SettingsTab: View {
    @ObservedObject var model: AppModel
    @Environment(\.mostikSnapshot) private var snapshot
    @State private var query = ""

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(model: model, query: $query)
                .frame(width: 216)
            Rectangle().fill(Palette.edge).frame(width: 1)
            ScrollViewReader { proxy in
                MostikScroll {
                    VStack(alignment: .leading, spacing: DS.Space.l) {
                        header
                        pane
                    }
                    .frame(maxWidth: 640, alignment: .leading)
                    .padding(.horizontal, DS.Space.xl)
                    .padding(.top, DS.Space.l)
                    .padding(.bottom, DS.Space.xl)
                    .frame(maxWidth: .infinity)
                }
                .onAppear {
                    // Ссылка от встречи, «Нужны модели», «Вся диагностика»: блок ниже экрана, показать его сразу.
                    guard let target = model.settingsReveal, Self.scrollTargets.contains(target) else { return }
                    DispatchQueue.main.async { proxy.scrollTo(target, anchor: .top) }
                }
            }
            .id(model.settingsPane.rawValue + (model.settingsReveal ?? ""))  // новый раздел — с начала; ссылка с раскрытием — заново
        }
    }

    private static let scrollTargets: Set<String> = [SettingsRoute.meetingModel, SettingsRoute.models,
                                                     SettingsRoute.developer, SettingsRoute.doctor]

    private var header: some View {
        VStack(alignment: .leading, spacing: DS.Space.xxs) {
            Text(model.settingsPane.title).font(TType.title).foregroundStyle(Palette.ink)
                .accessibilityAddTraits(.isHeader)
            if let subtitle = model.settingsPane.subtitle {
                Text(subtitle).font(TType.callout).foregroundStyle(Palette.inkSecondary)
            }
        }
    }

    @ViewBuilder private var pane: some View {
        switch model.settingsPane {
        case .general: generalPane
        case .text: textPane
        case .meetings: meetingsPane
        case .agents: agentsPane
        case .recognition: recognitionPane
        case .privacy: privacyPane
        }
    }

    // MARK: pane general

    /// Имя учётной записи macOS как подсказка; на снимках — условное, чтобы в картинки не попало настоящее.
    private var namePlaceholder: String {
        let full = snapshot ? "" : NSFullUserName()
        return full.isEmpty ? L("Имя Фамилия", "First Last") : full
    }

    @ViewBuilder private var generalPane: some View {
        // Имя для звонков: своя плитка в Zoom и «Я» в расшифровке. Узнанное на встрече
        // вписывается само, пока поле пустое.
        FormGroup(title: L("Вы", "You")) {
            FormRow(title: L("Имя и фамилия", "Your name"),
                    hint: L("Введите имя так, как оно написано на вашей плитке в Zoom.",
                            "Use the spelling shown on your Zoom tile."),
                    details: L("Метка «Я» в Zoom помогает узнать вас при любом написании имени. При поиске по имени Mostik игнорирует регистр и лишние пробелы. Кириллица и латиница считаются разными написаниями. Если оставить поле пустым, Mostik может заполнить его после звонка.",
                               "Zoom’s “Me” marker identifies your tile whatever the spelling. Name matching ignores case and extra spaces, but the same name in two alphabets counts as two names. Leave this blank to let Mostik fill it in when it learns your name.")) {
                MostikTextField(placeholder: namePlaceholder,
                                text: bind(\.myName), leadingSymbol: "person")
                    .frame(width: 240)
            }
        }

        // Выше клавиши: внизу раздела, за прокруткой, язык не находили.
        FormGroup(title: L("Язык", "Language")) {
            LanguageRows(model: model)
        }

        FormGroup(title: L("Клавиша записи", "Record key")) {
            // Один контрол: клавиши сами и есть выбор, а не плитка рядом с сегментами (R3b).
            // ⇧-защёлка — умолчание без переключателя (решение автора): о ней говорит «i».
            FormRow(title: L("Держите и говорите", "Hold and speak"),
                    hint: L("Отпустите — текст встанет туда, где курсор.", "Release, and the text lands at the cursor."),
                    details: L("Начали говорить и поняли, что надолго? Нажмите ⇧ и отпустите клавишу — запись продолжится без рук. Esc отменяет запись.",
                               "Started talking and it’s going to take a while? Press ⇧ and let go of the key: recording continues hands-free. Esc cancels.")) {
                KeyPicker(selection: bind(\.holdKey))
            }
            FormDivider()
            FormToggle(title: L("Запись двойным нажатием", "Record with a double tap"),
                       hint: L("Нажмите клавишу дважды — говорите, не держа её. Ещё раз — стоп.",
                               "Tap the key twice to talk without holding it. Tap again to stop."),
                       isOn: bind(\.handsFreeDoubleTap))
            FormDivider()
            // Окошко диктовки перетаскивается мышью (решение автора); вернуть — здесь.
            FormRow(title: L("Окошко диктовки", "Dictation window"),
                    hint: model.hudMoved
                        ? L("Стоит там, куда вы его перетащили.", "It stays where you dragged it.")
                        : L("Внизу по центру экрана. Его можно перетащить мышью.", "Bottom centre of the screen. Drag it to move it.")) {
                Button(L("Вернуть на место", "Move back")) { model.onResetHUDPosition() }
                    .buttonStyle(.mostik(.secondary, compact: true))
                    .disabled(!model.hudMoved)
            }
        }

        FormGroup(title: L("Микрофон", "Microphone")) {
            MicrophoneRow(model: model)
            FormDivider()
            FormToggle(title: L("Шумоподавление", "Noise suppression"),
                       hint: L("Глушит вентилятор и клавиатуру во время диктовки.", "Removes fan and keyboard noise while you dictate."),
                       details: L("При обработке микрофона macOS может сделать музыку или звонок тише, пока вы диктуете. Для записи встречи шум и эхо настраиваются отдельно в разделе «Встречи».",
                                  "While filtering the mic, macOS may lower music or call volume during dictation. Meeting recordings have their own noise and echo setting under Meetings."),
                       isOn: bind(\.meetingLive.dictationVoiceProcessing))
            FormDivider()
            FormToggle(title: L("Приглушать звук во время записи", "Mute sound while recording"),
                       hint: L("Музыка и видео молчат, пока вы диктуете.", "Music and video go quiet while you dictate."),
                       isOn: bind(\.muteWhileRecording))
        }

        FormGroup(title: L("Запуск", "Startup")) {
            FormToggle(title: L("Запускать при входе в систему", "Open at login"),
                       hint: L("Mostik будет в строке меню сразу после входа в macOS.",
                               "Mostik is in the menu bar right after you log in to macOS."),
                       details: L("Если macOS не дала включить, причина — в «Диагностике» (раздел «Распознавание»).",
                                  "If macOS didn’t allow it, the reason is in Diagnostics (under Recognition)."),
                       isOn: bind(\.launchAtLogin))
        }

        // Редкое — свёрнуто со сводкой; если что-то уже включено, группа открыта сразу.
        let mouseOn = model.settings.mouseTrigger != "off"
        let headsetOn = model.settings.headsetTrigger
        FormDisclosure(title: L("Другие способы начать запись", "Other ways to start recording"),
                       contents: L("Сочетание, мышь, гарнитура", "Shortcut, mouse, headset"),
                       state: otherTriggersState(mouse: mouseOn, headset: headsetOn, toggle: model.settings.toggleShortcutEnabled),
                       open: mouseOn || headsetOn || model.settingsReveal == "triggers") {
            FormToggle(title: L("Начать и остановить сочетанием", "Start and stop with a shortcut"),
                       keys: ["⌥", "Space"],
                       hint: L("Из любого приложения. Другие приложения это сочетание не получат.",
                               "From any app. Other apps stop getting this shortcut."),
                       isOn: bind(\.toggleShortcutEnabled))
            FormDivider()
            FormRow(title: L("Боковая кнопка мыши", "Side mouse button"),
                    hint: L("Работает как клавиша записи: держите и говорите.", "Works like the record key: hold and speak."),
                    details: L("Пока включено, своё действие кнопки, например «назад» в браузере, не срабатывает.",
                               "While on, the button’s own action, such as Back in a browser, is off.")) {
                Segmented(options: [("off", L("Выкл", "Off")), ("back", L("«Назад»", "Back")), ("forward", L("«Вперёд»", "Forward"))],
                          selection: bind(\.mouseTrigger))
            }
            FormDivider()
            FormToggle(title: L("Кнопка гарнитуры", "Headset button"),
                       hint: L("▶︎⏸ на гарнитуре начинает и останавливает запись.", "▶︎⏸ on the headset starts and stops recording."),
                       details: L("Медиаклавиша на клавиатуре тоже перестаёт управлять музыкой.",
                                  "The keyboard media key stops controlling music too."),
                       isOn: bind(\.headsetTrigger))
        }
    }

    private func otherTriggersState(mouse: Bool, headset: Bool, toggle: Bool) -> String {
        var on: [String] = []
        if toggle { on.append(L("сочетание", "shortcut")) }
        if mouse { on.append(L("мышь", "mouse")) }
        if headset { on.append(L("гарнитура", "headset")) }
        return on.isEmpty ? L("всё выключено", "all off") : L("включено: ", "on: ") + on.joined(separator: ", ")
    }

    // MARK: pane text

    @ViewBuilder private var textPane: some View {
        // Выбор пользователя, а не то, что работает сейчас: пауза «Ничего не отправлять» — отдельной строкой.
        let backend = model.settings.polish.consentedBackend
        let pending = model.polishConsentPending
        if backend.isCloud || pending { SendNothingNotice(model: model) }
        FormGroup(title: L("Причёсывание", "Polishing")) {
            let shown = pending ? PolishBackend.claude : backend
            FormRow(title: L("Чем причёсывать", "Polish with"), hint: polishHint(shown), details: polishDetails(shown),
                    warning: polishUnavailable(shown)) {
                Segmented(options: [(PolishBackend.off, L("Выкл", "Off")),
                                    (.mlx, L("На этом Mac", "On this Mac")),
                                    (.claude, "Claude/Codex")],
                          selection: Binding(get: { pending ? .claude : backend }, set: { choosePolishBackend($0) }))
                    .accessibilityLabel(L("Чем причёсывать", "Polish with"))
            }
            // Облако — предупреждение прямо под выбором (слепой раунд 4), без окна поверх Настроек.
            if pending {
                PolishCloudConsent(model: model)
            } else if backend == .claude {
                FormDivider()
                FormRow(title: L("Через что", "Run through"), hint: cloudCLIHint) {
                    Segmented(options: [(PolishCLI.auto, L("Сам", "Auto")), (.claude, "Claude"), (.codex, "Codex")],
                              selection: Binding(get: { model.settings.polish.cli },
                                                 set: { choice in
                                                     var s = model.settings
                                                     s.polish.cli = choice
                                                     model.onUpdateSettings(s)
                                                 }))
                        .accessibilityLabel(L("Через что причёсывать: Claude или Codex", "Run polishing through Claude or Codex"))
                }
                cloudNotice
                MeetingCloudOffer(model: model)
            }
            if backend == .mlx { localModelMissing }
            if backend != .off {
                FormDivider()
                FormRow(title: L("Стиль", "Style"),
                        hint: L("Как переписать сказанное.", "How to rewrite what you said.")) {
                    Segmented(options: [(PolishStyle.plain, L("Обычный", "Plain")),
                                        (.business, L("Деловой", "Business")),
                                        (.brief, L("Кратко", "Brief")),
                                        (.list, L("Списком", "List"))],
                              selection: Binding(get: { model.settings.polish.style },
                                                 set: { value in var s = model.settings; s.polish.style = value; model.onUpdateSettings(s) }))
                }
            }
        }

        // «Абзац» и «Зачеркни» — умолчания без переключателя (решение автора): на виду два правила.
        PolishExtrasSection(model: model, parts: [.rules])

        if backend != .off {
            PolishExtrasSection(model: model, parts: [.context])
        }

        // Слепой раунд 4: сценарии и прежние «Исключения» — одна группа с явным порядком.
        let p = model.settings.polish
        let appRules = p.scenarios.count + p.forcedOff.count
        FormDisclosure(title: L("Приложения и сайты", "Apps and sites"),
                       contents: L("Сценарии и исключения", "Scenarios and exceptions"),
                       state: appRules == 0 ? L("везде общие правила", "general rules everywhere")
                                            : L10n.plural(appRules, ru: "своё правило", "своих правила", "своих правил",
                                                          en: "custom rule", "custom rules"),
                       open: appRules > 0 || model.settingsReveal == "apps") {
            FormNote(text: L("Что важнее: сценарий → исключение → общие правила. Подошли несколько сценариев — действует верхний.",
                             "What wins: scenario → exception → general rules. If several scenarios match, the top one wins."))
            FormDivider()
            PolishExtrasSection(model: model, parts: [.scenarios])
            if backend != .off {
                FormDivider()
                // Только «не причёсывать»: причёсывание и так действует везде, `forcedOn` ничего не менял.
                FormRow(title: L("Исключения: не причёсывать", "Exceptions: never polish"),
                        hint: L("Текст причёсывается везде. В этих приложениях он встанет как сказано.",
                                "Text is polished everywhere. In these apps it goes in as spoken."),
                        details: L("В окнах агентов текст причёсывается обычным стилем, без перефраза. Чтобы агент получал сказанное дословно, добавьте его приложение сюда.",
                                   "In agent windows text is polished in the plain style, without rephrasing. To give an agent your exact words, add its app here.")) { EmptyView() }
                AppOverrideList(overrides: p.forcedOff.map { ($0, false) },
                                onTitle: nil, offTitle: L("как сказано", "as spoken"),
                                set: { bundle, on in var s = model.settings; s.polish.setOverride(bundle, on); model.onUpdateSettings(s) })
            }
        }

        // Действия голосом — реже нужны, чем правила: свёрнуты, пока ничего не включено.
        let editOn = model.settings.voiceEdit
        let intentsOn = model.settings.voiceIntents.enabled
        FormDisclosure(title: L("Действия голосом", "Voice actions"),
                       contents: L("Правка выделенного, встречи и письма", "Edit a selection, events and emails"),
                       state: voiceActionsState(edit: editOn, intents: intentsOn),
                       open: editOn || intentsOn || model.settingsReveal == "voice") {
            VoiceEditSettingsRow(model: model)
            FormDivider()
            VoiceIntentSettingsSection(model: model)  // D6: действия голосом по ⌃⌘K
        }

        FormDisclosure(title: backend == .off ? L("Разовые режимы", "One-off modes") : L("Стили и разовые режимы", "Styles and one-off modes"),
                       contents: L("Перевод, задача для агента", "Translation, task for an agent"),
                       state: backend == .off ? L("нужна модель", "model required") : stylesState,
                       open: model.settingsReveal == "styles", grouped: false) {
            PolishExtrasSection(model: model, parts: backend == .off ? [.modes] : [.styleFiles, .modes, .tone])
        }
    }

    private func voiceActionsState(edit: Bool, intents: Bool) -> String {
        var on: [String] = []
        if edit { on.append(L("правка", "edit")) }
        if intents { on.append(L("встречи и письма", "events and emails")) }
        return on.isEmpty ? L("всё выключено", "all off") : L("включено: ", "on: ") + on.joined(separator: ", ")
    }

    /// Какой стиль действует сейчас: встроенный или из папки.
    private var stylesState: String {
        if let id = model.settings.polish.pack, let pack = model.polishExtras.packs.first(where: { $0.id == id }) {
            return L("стиль «\(pack.name)»", "style “\(pack.name)”")
        }
        return L("встроенный стиль", "built-in style")
    }

    /// Строка модели на этом Mac из каталога движка (`purpose == "llm"`).
    private var localModelRow: ModelRow? { model.models.rows.first { $0.purpose == "llm" } }

    /// Модель выбрана, но не скачана: «Скачать» и ход загрузки прямо под выбором.
    private var localModelMissing: some View {
        Observing(object: model.models) {
            if let row = localModelRow, !row.installed {
                FormDivider()
                localModelDownload(row)
            }
        }
    }

    private func localModelDownload(_ row: ModelRow) -> some View {
        FormRow(title: L("Модель на этом Mac", "On-device model"),
                hint: L("Не установлена · ", "Not installed · ") + ModelCatalog.size(row.size, russian: L10n.isRussian),
                warning: true) {
            if let p = model.models.progress[row.key] {
                Text(ModelCatalog.size(p.done, russian: L10n.isRussian) + L(" из ", " of ")
                     + ModelCatalog.size(p.total, russian: L10n.isRussian))
                    .font(TType.body.monospacedDigit()).foregroundStyle(Palette.inkSecondary)
            } else {
                Button(L("Скачать", "Download")) { model.models.start([row.key]) }
                    .buttonStyle(.mostik(.secondary, compact: true))
                    .disabled(model.models.downloading)
            }
        }
    }

    /// Claude включён: где сейчас текст и как вернуть. Строка сводки приватности — тут же, тем же видом.
    private var cloudNotice: some View {
        HStack(alignment: .center, spacing: DS.Space.xs) {
            ledgerPreview(now: true)
            Spacer(minLength: DS.Space.s)
            if model.visibleSettingsPanes.contains(.privacy) {
                Button(L("Открыть «Приватность и данные»", "Open Privacy & Data")) { model.openSettings(.pane(SettingsPane.privacy.rawValue)) }
                    .buttonStyle(.mostik(.quiet, compact: true))
            }
            Button(L("Отозвать согласие", "Revoke consent")) {
                var s = model.settings
                s.polish.cloudConsent = false
                s.polish.backend = .off
                s.polish.pausedBackend = nil
                model.onUpdateSettings(s)
            }
            .buttonStyle(.mostik(.quiet, compact: true))
        }
        .padding(.leading, DS.Space.s)
        .padding(.vertical, DS.Space.xxs)
        .background(Palette.doubtSoft, in: RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous))
        .padding(.bottom, DS.Space.s)
    }

    /// Строка «Текст диктовки» из сводки приватности — с той же точкой состояния, что в «Приватности и данных».
    private func ledgerPreview(now: Bool) -> some View {
        LedgerLine(now: now, paused: now && model.settings.sendNothing, what: L("текст диктовки уходит в Anthropic или OpenAI", "dictated text goes to Anthropic or OpenAI"))
    }

    /// Что из двух программ есть на этом Mac и через что текст идёт сейчас.
    private var cloudCLIHint: String {
        func state(_ key: String, _ title: String) -> String {
            switch model.polishCLIFound[key] {
            case "ok": return title + " — " + (key == "codex" ? L("установлен", "installed") : L("вход выполнен", "signed in"))
            case "login": return title + " — " + L("вход истёк", "signed out")
            case "missing": return title + " — " + L("не установлен", "not installed")
            default: return title
            }
        }
        var text = state("claude", "Claude Code") + " · " + state("codex", "Codex") + "."
        switch model.settings.polish.cli {
        case .auto:
            text += " " + L("«Сам» берёт Claude Code, а если его нет или вход истёк — Codex.",
                            "Auto uses Claude Code, or Codex when Claude is missing or signed out.")
            if let using = model.polishCLIUsing {
                text += " " + L("Сейчас: \(using == "codex" ? "Codex" : "Claude Code").", "Now: \(using == "codex" ? "Codex" : "Claude Code").")
            }
        case .claude:
            if model.polishCLIFound["claude"] == "login" {
                text += " " + L("В Терминале: claude auth login.", "In Terminal: claude auth login.")
            }
        case .codex:
            if model.polishCLIFound["codex"] == "missing" {
                text += " " + L("Установка в Терминале: npm i -g @openai/codex, затем codex login.",
                                "Install in Terminal: npm i -g @openai/codex, then codex login.")
            }
        }
        return text
    }

    private func polishUnavailable(_ backend: PolishBackend) -> Bool {
        switch backend {
        case .off: false
        case .claude: model.polishAvailable["claude"] == false
        case .mlx: model.polishAvailable["mlx"] != true
        }
    }

    private func polishHint(_ backend: PolishBackend) -> String {
        switch backend {
        case .off:
            return L("Вставляется как сказано, с правилами ниже.", "Text goes in as spoken; only the rules below apply.")
        case .claude:
            if model.settings.polish.cli == .codex, model.polishAvailable["claude"] == false {
                return L("Codex не найден на этом Mac — текст вставляется как сказано. Установите его или выберите Claude ниже.",
                         "Codex isn’t on this Mac, so text goes in as spoken. Install it or pick Claude below.")
            }
            if model.polishReasons["claude"] == "login", model.polishCLIFound["codex"] == "ok" {
                return L("Вход в Claude Code истёк — текст вставляется как сказано. Выберите Codex ниже или войдите: claude auth login в Терминале.",
                         "The Claude Code sign-in expired, so text goes in as spoken. Pick Codex below, or sign in: claude auth login in Terminal.")
            }
            if model.polishReasons["claude"] == "login" {
                return L("Claude Code не вошёл или вход истёк — текст вставляется как сказано. В Терминале: claude auth login, затем перезапустите Mostik.",
                         "Claude Code isn’t signed in or the sign-in expired, so text goes in as spoken. In Terminal: claude auth login, then restart Mostik.")
            }
            if model.polishAvailable["claude"] == false {
                return L("Claude Code не найден на этом Mac — текст вставится как сказано. Установка в Терминале: curl -fsSL https://claude.ai/install.sh | bash, затем войти командой claude.",
                         "Claude Code isn’t on this Mac, so text goes in as spoken. Install in Terminal: curl -fsSL https://claude.ai/install.sh | bash, then sign in with claude.")
            }
            let name = model.polishCLIUsing == "codex" ? "Codex" : (model.polishCLIUsing == "claude" ? "Claude Code" : "Claude/Codex")
            return L("Через \(name) по подписке. Текст появится через 3–6 с.", "Via \(name) on your subscription. Text appears in 3–6 s.")
        case .mlx:
            if let gb = MemoryProfile.lowGigabytes() {
                return L("На Mac с \(gb) ГБ модели тесно рядом с распознаванием: диктовка и весь Mac тормозят. Лучше Claude/Codex или «Выкл».",
                         "With \(gb) GB of memory the model crowds speech recognition: dictation and the whole Mac slow down. Claude/Codex or Off works better.")
            }
            if model.polishAvailable["mlx"] == true {
                return L("Модель на этом Mac: текст не уходит в сеть, около 2 с.", "On-device model: text stays local, about 2 s.")
            }
            return L("Модель не установлена — текст вставится как сказано.", "Model not installed, so text goes in as spoken.")
        }
    }

    private func polishDetails(_ backend: PolishBackend) -> String {
        let what = L("Причёсывание убирает «э», самоисправления и повторы, расставляет знаки. Смысл не меняется.",
                     "Polishing removes “um”, self-corrections and repeats, and adds punctuation. Meaning stays the same.")
        switch backend {
        case .off:
            return what
        case .claude:
            if model.polishReasons["claude"] == "login" {
                return what + " " + L("claude установлен, но не вошёл: claude auth status показывает loggedIn: false. Войдите командой claude auth login.",
                                      "claude is installed but not signed in (claude auth status shows loggedIn: false). Sign in with claude auth login.")
            }
            if model.polishAvailable["claude"] == false {
                return what + " " + L("Программа claude не найдена в PATH и ~/.local/bin, поэтому текст вставляется как сказано.",
                                      "The claude program wasn’t found in PATH or ~/.local/bin, so text goes in as spoken.")
            }
            return what + " " + L("Работает через claude -p (модель sonnet), а если Claude Code нет или вход в него истёк — через codex exec: 3–6 с после того, как отпустите клавишу. Если ответа нет за 30 с, вставится текст как сказано.",
                                  "Runs via claude -p (sonnet), or codex exec if Claude Code is missing or signed out: 3–6 s after you release the key. If there’s no reply within 30 s, the text goes in as spoken.")
        case .mlx:
            let size = localModelRow.map { ModelCatalog.size($0.size, russian: L10n.isRussian) } ?? L("около 3,6 ГБ", "about 3.6 GB")
            if model.polishAvailable["mlx"] == true {
                return what + " " + L("Модель на этом Mac (\(size)), текст не уходит в сеть: около 2 с после того, как отпустите клавишу. При сбое вставится текст как сказано.",
                                      "On-device model (\(size)), text stays local: about 2 s after you release the key. On failure the text goes in as spoken.")
            }
            return what + " " + L("Модель на этом Mac (\(size)) пока не установлена — её можно скачать здесь же.",
                                  "The on-device model (\(size)) isn’t installed yet; download it right here.")
        }
    }

    /// `claude` впервые — только через предупреждение об облаке (решение автора по G7).
    private func choosePolishBackend(_ backend: PolishBackend) {
        var s = model.settings
        if backend != .claude {
            model.polishConsentPending = false
            model.meetingAI.offerAfterPolish = false
        }
        if backend == .claude && !s.polish.cloudConsent {
            model.polishConsentPending = true
            return
        }
        s.polish.backend = backend
        s.polish.pausedBackend = nil  // выбор в Настройках главнее быстрого выключателя в меню
        model.onUpdateSettings(s)
    }

    // MARK: pane meetings

    @ViewBuilder private var meetingsPane: some View {
        if model.settings.meetingEffectiveBackend.isCloud || model.settings.calendarAccounts.google != nil
            || model.settings.calendarAccounts.yandex != nil || model.settings.meetingHook.enabled {
            SendNothingNotice(model: model)
        }
        MeetingSettingsSection(model: model, part: .before)
        MeetingSettingsSection(model: model, part: .during)
        meetingAfterGroup
    }

    /// ИИ встреч (M5–M7): по умолчанию та же модель, что у причёсывания, можно выбрать свою;
    /// своё согласие — в расшифровке чужие голоса.
    private var meetingAfterGroup: some View {
        let backend = model.settings.meetingEffectiveBackend
        return FormGroup(title: L("После встречи", "After the meeting")) {
            FormRow(title: L("Модель для встреч", "Model for meetings"),
                    hint: MeetingModelChoice.hint(model.settings, localInstalled: model.localLLMInstalled),
                    details: L("Сводки и названия встреч. «Как у диктовки» — та же модель, что в разделе «Текст». Встречи «Только на этом Mac» обрабатывает только модель на этом Mac: если для встреч выбран Claude/Codex, они уходят на неё.",
                               "Summaries and meeting titles. “Same as dictation” uses the model from Text. “This Mac only” meetings are processed only by the on-device model: when Claude/Codex is chosen for meetings, they go to it instead.")) {
                Segmented(options: [(MeetingModelChoice.same, L("Как у диктовки", "Same as dictation")),
                                    (.mlx, L("На этом Mac", "On this Mac")),
                                    (.claude, "Claude/Codex"),
                                    (.off, L("Выкл", "Off"))],
                          selection: Binding(get: { MeetingModelChoice(model.settings.meetingBackend) },
                                             set: { choice in
                                                 var s = model.settings
                                                 s.meetingBackend = choice.backend
                                                 model.onUpdateSettings(s)
                                             }))
                    .accessibilityLabel(L("Модель для встреч", "Model for meetings"))
            }
            if backend == .mlx { localModelMissing }
            if backend != .off {
                FormDivider()
                MeetingNotesChoice(model: model)
            }
            FormDivider()
            VoiceMemorySettingsSection(model: model)
            FormDivider()
            AssistantSettingsSection(model: model, part: .suggestions)
            FormDivider()
            ArchiveSettingsSection(model: model, part: .digest)
            FormDivider()
            AssistantSettingsSection(model: model, part: .askCloud)  // облачный ответ на «Спросить»
            FormDivider()
            MeetingHookRows(model: model)
        }
        .id(SettingsRoute.meetingModel)
    }

    // MARK: pane agents

    @ViewBuilder private var agentsPane: some View {
        AgentToolsSection(model: model, part: .connect)

        AssistantSettingsSection(model: model, part: .agents)  // G3+: агент предлагает, человек решает

        AgentVoiceSection(model: model, part: .main)

        PolishExtrasSection(model: model, parts: [.midTurn])

        FormGroup(title: L("Окна агентов и терминал", "Agent windows and terminal")) {
            AgentVoiceSection(model: model, part: .tmux)
            FormDivider()
            FormRow(title: L("Приложения агентов", "Agent apps"),
                    hint: L("Mostik сам находит окна с агентом.", "Mostik finds agent windows by itself."),
                    details: agentDetectionDetails) { EmptyView() }
            AppOverrideList(overrides: model.settings.agentPolicy.forcedOn.map { ($0, true) } + model.settings.agentPolicy.forcedOff.map { ($0, false) },
                            onTitle: L("агент", "agent"), offTitle: L("не агент", "not agent"),
                            set: { bundle, on in setOverride(bundle, on) })
            AgentToolsSection(model: model, part: .more)
        }
    }

    private var agentDetectionDetails: String {
        let policy = model.settings.agentPolicy
        return L("Mostik узнаёт \(policy.agentApps.count) редакторов, \(policy.terminals.count) терминалов с запущенным \(policy.agentCLIs.sorted().prefix(3).joined(separator: ", ")) и браузеры с \(policy.browserTitleMarkers.joined(separator: ", ")) в заголовке. В окне агента текст причёсывается обычным стилем — без перефраза, — а слова под вопросом идут агенту. Исключения — ниже.",
                 "Detected: \(policy.agentApps.count) editors, \(policy.terminals.count) terminals running \(policy.agentCLIs.sorted().prefix(3).joined(separator: ", ")), browsers with \(policy.browserTitleMarkers.joined(separator: ", ")) in the title. In an agent window text is polished in the plain style, without rephrasing, and unsure words go to the agent. Exceptions below.")
    }

    private func setOverride(_ bundle: String, _ on: Bool?) {
        let id = bundle.trimmingCharacters(in: .whitespaces)
        guard !id.isEmpty else { return }
        var s = model.settings
        s.agentPolicy.forcedOn.remove(id)
        s.agentPolicy.forcedOff.remove(id)
        if let on { if on { s.agentPolicy.forcedOn.insert(id) } else { s.agentPolicy.forcedOff.insert(id) } }
        model.onUpdateSettings(s)
    }

    // MARK: pane recognition

    @ViewBuilder private var recognitionPane: some View {
        FormGroup(title: L("Точность", "Accuracy")) {
            engineRow
            Observing(object: model.models) { accuracyRows }
        }

        // Моделей, которые уже стоят, не показываем: с ними нечего делать. Группа видна, пока чего-то не хватает.
        ModelsSection(models: model.models)
            .id(SettingsRoute.models)

        FormGroup(title: L("Для разработчиков", "For developers")) { developerRows }
            .id(SettingsRoute.developer)

        DoctorSection(doctor: model.doctor)
            .id(SettingsRoute.doctor)
    }

    /// Русскую диктовку проверяет английская модель, английскую — Parakeet (`eu`).
    private var verifyModel: ModelRow? {
        let purpose = model.settings.language == "ru" ? "en" : "eu"
        return model.models.rows.first { $0.purpose == purpose }
    }

    private var developerTermsRow: ModelRow? { model.models.rows.first { $0.purpose == "ru-dev" } }

    /// Включили — недостающая модель качается сама, отдельной кнопки для этого нет.
    private func toggle(_ key: WritableKeyPath<MostikSettings, Bool>, downloading row: ModelRow?) -> Binding<Bool> {
        let setting = bind(key)
        return Binding(get: { setting.wrappedValue }, set: { on in
            setting.wrappedValue = on
            if on, let row, !row.installed { model.models.start([row.key]) }
        })
    }

    /// Вторая строка подсказки: сколько весит модель и что с ней сейчас.
    private func modelNote(_ row: ModelRow?) -> String {
        guard let row else { return "" }
        let size = ModelCatalog.size(row.size, russian: L10n.isRussian)
        let state = row.installed ? L("уже скачана", "already downloaded")
            : model.models.scheduled(row.key) ? L("скачивается", "downloading")
            : L("скачается, когда включите", "downloads when you turn this on")
        return "\n" + L("Модель \(row.label), \(size): \(state).", "\(row.label) model, \(size): \(state).")
    }

    /// Тумблер включён, а модели нет: загрузка или кнопка, если её остановили или она не начиналась.
    @ViewBuilder private func modelDownload(_ row: ModelRow?, on: Bool) -> some View {
        // Нужную самой диктовке модель показывает группа «Модели» ниже.
        if on, let row, !row.installed, !model.models.missing.contains(where: { $0.key == row.key }) {
            FormRow(title: L("Без модели не работает", "Needs the model to work"),
                    hint: model.models.progress[row.key].map {
                        ModelCatalog.size($0.done, russian: L10n.isRussian) + L(" из ", " of ") + ModelCatalog.size($0.total, russian: L10n.isRussian)
                    } ?? row.label, warning: true) {
                if model.models.scheduled(row.key) {
                    Button(L("Остановить", "Pause")) { model.models.cancel() }
                        .buttonStyle(.mostik(.secondary, compact: true))
                } else {
                    Button(L("Скачать", "Download")) { model.models.start([row.key]) }
                        .buttonStyle(.mostik(.secondary, compact: true))
                }
            }
            if let p = model.models.progress[row.key] { ModelBar(fraction: p.fraction).padding(.bottom, DS.Space.s) }
        }
    }

    /// Распознавание ещё запускается или не запустилось. Готово — строки нет.
    @ViewBuilder private var engineRow: some View {
        if model.engineStatus != .ready {
            FormRow(title: L("Распознавание речи", "Speech recognition"), hint: nil) {
                HStack(spacing: 6) {
                    StatusDot(color: engine.color, size: 7)
                    Text(engine.text).font(TType.body).foregroundStyle(Palette.inkSecondary).lineLimit(2)
                }
            }
            FormDivider()
        }
    }

    @ViewBuilder private var accuracyRows: some View {
        if model.hasSpeechRules {
            FormToggle(title: L("Второе распознавание терминов", "Second pass for terms"),
                       hint: L("Вторая модель помечает сомнительные слова. Вставка на полсекунды дольше.",
                               "A second model marks doubtful words. Pasting takes half a second longer.") + modelNote(verifyModel),
                       isOn: toggle(\.verify, downloading: verifyModel))
            modelDownload(verifyModel, on: model.settings.verify)
        } else {
            FormCollapsed(title: L("Второе распознавание терминов", "Second pass for terms"), reason: model.noSpeechRulesReason)
        }
        if model.usedLanguages.contains("ru"), developerTermsRow != nil {
            FormDivider()
            FormToggle(title: L("IT-термины в русской речи", "Tech terms in Russian speech"),
                       hint: L("Чаще пишет Docker, README и JSON латиницей. Для тех, кто диктует про разработку.",
                               "Writes Docker, README and JSON in Latin letters more often. For people who dictate about software.") + modelNote(developerTermsRow),
                       details: L("Русскую диктовку распознаёт GigaAM-Dev, вариант той же модели. Обычные слова, похожие на названия, она иногда тоже пишет латиницей. Встречи расшифровываются как раньше.",
                                  "Russian dictation uses GigaAM-Dev, a variant of the same model. It sometimes puts ordinary words that resemble product names in Latin letters. Meetings are transcribed as before."),
                       isOn: toggle(\.developerTerms, downloading: developerTermsRow))
            modelDownload(developerTermsRow, on: model.settings.developerTerms)
        }
    }

    @ViewBuilder private var developerRows: some View {
        FormToggle(title: L("Термины из кода", "Terms from code"),
                   hint: L("Словарь из репозитория, открытого в редакторе или терминале.",
                           "Glossary from the repository open in your editor or terminal."),
                   details: L("Выключено — словарь берётся только из ваших папок с документами, календаря и личного словаря. В репозитории тысячи имён из кода, и с ними русская речь чаще превращается в короткие английские слова. Если проект лежит в «Документах», на «Рабочем столе» или в «Загрузках», macOS один раз спросит доступ к этой папке: Mostik читает её, чтобы найти корень репозитория.",
                              "When off, the glossary comes only from your document folders, calendar and personal glossary. A repository holds thousands of code names, and with them speech more often turns into short English words. If the project is in Documents, Desktop or Downloads, macOS asks once for access to that folder: Mostik reads it to find the repository root."),
                   isOn: bind(\.codeTerms))
        if model.settings.codeTerms {
            FormDivider()
            projectRows
        }
        PolishExtrasSection(model: model, parts: [.advanced])
        // П10 С3: свой Python — только в debug-сборке; в выпуске движок берёт встроенный.
        if EnginePaths.honorsExplicitPython() {
            FormDivider()
            FormRow(title: L("Python движка", "Engine Python"),
                    hint: model.settings.enginePython.isEmpty ? L("Встроенный. Свой нужен только разработчику.", "Built-in. A custom one is for developers only.")
                                                             : NSString(string: model.settings.enginePython).abbreviatingWithTildeInPath) {
                Button(L("Изменить…", "Change…")) { model.onChooseEnginePython() }
                    .buttonStyle(.mostik(.secondary, compact: true))
            }
        }
    }

    /// Проект для терминов из кода: автопоиск и запасная папка. Видны, только когда термины из кода включены.
    @ViewBuilder private var projectRows: some View {
        FormToggle(title: L("Определять проект сам", "Detect the project"),
                   hint: L("Берёт термины из проекта, открытого в редакторе или терминале.", "Takes terms from the project open in your editor or terminal."),
                   isOn: bind(\.autoProject))
        FormDivider()
        FormRow(title: model.settings.autoProject ? L("Если проект не нашёлся", "When no project is found") : L("Папка проекта", "Project folder"),
                hint: fallbackWarning ?? (model.settings.autoProject
                                          ? L("Запасная папка, если проект не нашёлся.", "A fallback folder when no project is found.")
                                          : L("Термины берутся из этой папки.", "Terms come from this folder.")),
                warning: fallbackWarning != nil) {
            HStack(spacing: DS.Space.xs) {
                Text(tilde(model.settings.projectPath) ?? L("не выбрана", "none"))
                    .font(TType.callout)
                    .foregroundStyle(Palette.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .frame(maxWidth: 160, alignment: .trailing)
                    .help(model.settings.projectPath ?? "")
                Button(model.settings.projectPath == nil ? L("Выбрать…", "Choose…") : L("Сменить…", "Change…")) {
                    model.onChooseProject(nil)
                }
                .buttonStyle(.mostik(.secondary, compact: true))
            }
        }
    }

    /// Запасная папка проекта, которая ничего не даёт словарю.
    private var fallbackWarning: String? {
        guard model.settings.projectPath != nil else { return nil }
        switch model.fallbackProjectStatus {
        case .missing: return L("Папки нет — словарь проекта из неё не берётся.", "Folder not found, so no project terms come from it.")
        case .empty: return L("В папке нет терминов — она не помогает распознаванию.", "No terms in this folder, so it doesn't help recognition.")
        case .unknown, .terms: return nil
        }
    }

    private var engine: (text: String, color: Color) {
        switch model.engineStatus {
        case .starting: (L("Запускается", "Starting"), Palette.inkTertiary)
        case let .loading(what): (what.isEmpty ? L("Загружает модель", "Loading model") : what, Palette.doubt)
        case .ready: (L("Готов", "Ready"), Palette.accent)
        case let .failed(why): (why, Palette.record)
        }
    }

    /// Привязка к полю настроек: запись идёт через намерение, не напрямую.
    private func bind<T>(_ keyPath: WritableKeyPath<MostikSettings, T>) -> Binding<T> {
        Binding(
            get: { model.settings[keyPath: keyPath] },
            set: { value in
                var s = model.settings
                s[keyPath: keyPath] = value
                model.onUpdateSettings(s)
            }
        )
    }

    // MARK: pane privacy

    @ViewBuilder private var privacyPane: some View {
        SendNothingSection(model: model)
        // Проверка обновлений — переключатель прямо в строке сводки, а не второй раз группой ниже (слепой раунд 4).
        PrivacyLedger(model: model, updates: UpdateChecksSection())

        FormGroup(title: L("Хранение", "Storage")) {
            FormRow(title: L("Хранить историю", "Keep history"),
                    hint: L("Старые записи удаляются сами.", "Older entries are removed automatically.")) {
                StepperField(value: bind(\.retentionDays), range: 1...90) { Fmt.days($0) }
            }
            FormDivider()
            FormToggle(title: L("Сохранять звук диктовок", "Keep dictation audio"),
                       hint: L("Сутки — чтобы распознать запись заново. Текст остаётся.",
                               "For a day, to re-transcribe. The text stays."),
                       isOn: bind(\.keepAudio))
            FormDivider()
            MeetingAudioRow(model: model)
            FormDivider()
            MeetingAudioStorageRow(model: model)  // REC-8: FLAC, компактно или WAV
            FormDivider()
            MeetingKeepRows(model: model)
            FileVaultRow(model: model)
        }

        FormGroup(title: L("Доступ", "Access")) {
            permissionRow(.microphone, L("Микрофон", "Microphone"),
                          L("Для диктовки и встреч.", "For dictation and meetings."), model.permissions.microphone)
            FormDivider()
            permissionRow(.accessibility, L("Универсальный доступ", "Accessibility"),
                          L("Чтобы слышать клавишу и вставлять текст.", "To hear the hotkey and paste text."),
                          model.permissions.accessibility)
            FormDivider()
            permissionRow(.screenRecording, L("Звук собеседников", "Other side’s audio"),
                          L("Только для встреч. В macOS — «Запись экрана и звука».", "Meetings only. In macOS: Screen & System Audio Recording."),
                          model.permissions.screenRecording)
            FormDivider()
            permissionRow(.screenCapture, L("Запись экрана", "Screen Recording"),
                          L("Имена с плиток Телемоста, рамка говорящего в Zoom, слайды со встречи.",
                            "Names from the Zoom speaker frame and call tiles, meeting slides."),
                          model.permissions.screenCapture)
        }
    }

    private func permissionRow(_ kind: AppModel.PermissionKind, _ title: String, _ hint: String, _ granted: Bool) -> some View {
        FormRow(title: title, hint: hint) {
            if granted {
                // Статус, а не действие: вторичный текст без рамки и цвета ссылки (слепой раунд 4).
                HStack(spacing: 5) {
                    Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Palette.accent)
                    Text(L("Разрешено", "Allowed")).font(TType.callout).foregroundStyle(Palette.inkSecondary)
                }
                .frame(minHeight: DS.hit)
                .accessibilityElement(children: .combine)
            } else {
                Button(L("Открыть настройки", "Open Settings")) { model.onRequestPermission(kind) }
                    .buttonStyle(.mostikSecondary)
            }
        }
    }
}

// MARK: - Боковая панель

/// Разделы с поиском. Пока в поиске текст — вместо разделов найденные настройки.
struct SettingsSidebar: View {
    @ObservedObject var model: AppModel
    @Binding var query: String

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            MostikTextField(placeholder: L("Поиск настроек", "Search settings"), text: $query, leadingSymbol: "magnifyingglass")
                .accessibilityLabel(L("Поиск настроек", "Search settings"))
            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(model.visibleSettingsPanes) { pane in paneRow(pane) }
                }
            } else {
                results
            }
            Spacer(minLength: 0)
            if !model.appVersion.isEmpty { versionFooter }
        }
        .padding(DS.Space.s)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// Версия и проверка обновлений — там, где их ищут: внизу левой колонки. У локальной сборки ленты
    /// нет (`UpdatePolicy.showsCheckForUpdates`), поэтому вместо кнопки — подпись, почему её нет.
    private var versionFooter: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(L("Версия \(model.appVersion)", "Version \(model.appVersion)"))
                .font(TType.caption).foregroundStyle(Palette.inkSecondary)
                .textSelection(.enabled)
            if model.updatesCheckable {
                // О готовой новой версии говорит плашка над вкладкой: здесь — та же кнопка вместо проверки.
                if model.updateNotice == .none || model.updateNotice.actionable {
                    Button(UpdateCopy.button(model.updateNotice) ?? L("Проверить обновления…", "Check for Updates…")) {
                        if model.updateNotice.actionable { model.onInstallUpdate() } else { model.onCheckForUpdates() }
                    }
                    .buttonStyle(.plain)
                    .font(TType.caption).foregroundStyle(Palette.accent)
                    .frame(minHeight: 24, alignment: .leading)
                    .contentShape(Rectangle())
                } else {
                    Text(UpdateCopy.title(model.updateNotice))
                        .font(TType.caption).foregroundStyle(Palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(L("Локальная сборка: обновляется вручную", "Local build: updated by hand"))
                    .font(TType.caption).foregroundStyle(Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, DS.Space.xs)
        .padding(.bottom, DS.Space.xs)
    }

    private func paneRow(_ pane: SettingsPane) -> some View {
        let on = model.settingsPane == pane
        return Button { withAnimation(Motion.quick) { model.settingsPane = pane } } label: {
            HStack(spacing: DS.Space.s) {
                Image(systemName: pane.symbol)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(on ? Palette.accent : Palette.inkSecondary)
                    .frame(width: 18)
                Text(pane.title)
                    .font(on ? TType.bodyStrong : TType.body)
                    .foregroundStyle(Palette.ink)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, DS.Space.xs)
            .frame(height: 32)
        }
        .buttonStyle(RowButtonStyle(selected: on))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder private var results: some View {
        let found = SettingsIndex.search(query).filter {
            // Вставка по ходу и буфер видны, только когда им есть с чем работать.
            model.visibleSettingsPanes.contains($0.pane)
                && ($0.id != "streamInsert" || model.settings.polish.effectiveBackend == .mlx)
                && ($0.id != "contextClipboard" || model.settings.polish.contextInUse)
        }
        if found.isEmpty {
            Text(L("Ничего не нашлось.", "Nothing found."))
                .font(TType.callout).foregroundStyle(Palette.inkSecondary)
                .padding(.horizontal, DS.Space.xs)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(found) { item in
                    Button {
                        withAnimation(Motion.quick) { model.settingsReveal = item.reveal; model.settingsPane = item.pane }
                    } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title).font(TType.body).foregroundStyle(Palette.ink).lineLimit(1)
                            Text(item.pane.title).font(TType.caption).foregroundStyle(Palette.inkSecondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, DS.Space.xs)
                        .padding(.vertical, 5)
                    }
                    .buttonStyle(RowButtonStyle(selected: model.settingsPane == item.pane))
                }
            }
        }
    }
}

// MARK: - Что уходит с этого Mac

/// Claude выбран впервые: предупреждение на месте выбора и то, как изменится «Что уходит с этого Mac».
/// «Включить Claude» даёт согласие и выбирает бэкенд, «Отмена» оставляет всё как было (G7).
private struct PolishCloudConsent: View {
    @ObservedObject var model: AppModel
    /// В «Тексте» после согласия тут же спрашиваем о встречах; в «Приватности» у встреч своя строка рядом.
    var offerMeetings = true

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
                Image(systemName: "cloud")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.doubt)
                    .accessibilityHidden(true)
                Text(L("Каждая диктовка, которую нужно причесать, уйдёт в облако Anthropic или OpenAI по вашей подписке Claude или Codex, в окнах агентов тоже. Туда же уйдут голосовая правка и действия голосом, если вы их включите. Звук не отправляется, только текст.",
                       "Every dictation to be polished goes to Anthropic or OpenAI cloud under your Claude/Codex subscription, in agent windows too. So do voice edit and voice actions if you turn them on. Only text is sent, never audio."))
                    .font(TType.callout)
                    .foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LedgerLine(now: false, what: L("текст диктовки уходит в Anthropic или OpenAI", "dictated text goes to Anthropic or OpenAI"))
            HStack(spacing: DS.Space.xs) {
                Spacer(minLength: 0)
                Button(L("Отмена", "Cancel")) { model.polishConsentPending = false }
                    .buttonStyle(.mostik(.quiet, compact: true))
                    .keyboardShortcut(.cancelAction)
                Button(L("Включить Claude/Codex", "Turn on Claude/Codex")) {
                    var s = model.settings
                    s.polish.cloudConsent = true
                    s.polish.backend = .claude
                    s.polish.pausedBackend = nil
                    model.polishConsentPending = false
                    model.onUpdateSettings(s)
                    // Согласий два (в расшифровке чужие голоса), но спрашиваем о встречах сразу, тут же.
                    model.meetingAI.offerAfterPolish = offerMeetings && !MeetingCloudPolicy.cloudAllowed(model.settings)
                }
                .buttonStyle(.mostik(.primary, compact: true))
            }
        }
        .padding(DS.Space.s)
        .background(Palette.doubtSoft, in: RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous))
        .padding(.bottom, DS.Space.s)
        .accessibilityElement(children: .contain)
    }
}

/// Сводка приватности: каждый путь, по которому что-то может уйти с Mac, его состояние сейчас и переключатель.
/// Включено — уходит. Облако включается только через то же согласие, что и в разделе пути.
struct PrivacyLedger: View {
    @ObservedObject var model: AppModel
    /// Свой наблюдатель: что подключено, публикует `AgentToolsModel`, а не `AppModel`.
    @ObservedObject private var tools: AgentToolsModel
    /// Строка «Проверка обновлений» — без переключателя: проверка всегда включена.
    private let updates: UpdateChecksSection?
    /// Согласие на отправку расшифровок открыто под своей строкой.
    @State private var meetingsPending = false
    /// До облака диктовку причёсывала модель на этом Mac: выключили облако — вернуть её.
    @State private var wasLocal = false

    init(model: AppModel, updates: UpdateChecksSection? = nil) {
        self.model = model
        tools = model.agentTools
        self.updates = updates
    }

    var body: some View {
        let s = model.settings
        // Команду mostik в терминале может вызвать любой агент, даже без плагина.
        let leaves = DataLeaving(s, agentAccess: tools.agentAccess || tools.cliLinked)
        FormGroup(title: L("Что уходит с этого Mac", "What leaves this Mac"),
                  footer: L("Звук диктовок и встреч Mostik не отправляет никуда. Встречи с пометкой «Только на этом Mac» не уходят никогда. Модели скачиваются с Hugging Face — по кнопке «Скачать».",
                            "Mostik never sends dictation or meeting audio anywhere. Meetings marked “This Mac only” never leave it. Models are downloaded from Hugging Face when you click Download.")) {
            if model.engineNetworkBlocked == true {
                // Только когда движок проверил запрет сам: обещание без проверки ничего не стоит.
                line(L("Распознавание речи", "Speech recognition"),
                     L("Без доступа к сети: его закрывает сама macOS.", "No network access: macOS itself blocks it."),
                     details: L("Распознавание, модель на этом Mac и расшифровка встреч работают в процессе, которому macOS запрещает любые соединения. Mostik проверяет запрет при каждом запуске. Загрузку моделей по кнопке и отправку текста в Claude/Codex с вашего согласия выполняет отдельный процесс, звук ему не передаётся.",
                                "Recognition, the on-device model and meeting transcription run in a process that macOS denies any connection. Mostik checks this at every launch. A separate process handles model downloads you start and text you agreed to send to Claude/Codex; it never gets audio."),
                     out: false) { EmptyView() }
                FormDivider()
            }
            dictationRows(leaves)
            FormDivider()
            line(L("Расшифровки встреч", "Meeting transcripts"), transcripts(leaves),
                 out: leaves.meetingsToCloud || leaves.agents) {
                toggle(L("Расшифровки встреч", "Meeting transcripts"),
                       isOn: leaves.meetingsToCloud || meetingsPending, enabled: !s.sendNothing, set: setMeetings)
            }
            if meetingsPending { meetingsConsent }
            FormDivider()
            line(L("Подключённые агенты", "Connected agents"),
                 s.sendNothing ? L("На паузе: Mostik ничего им не отдаёт.", "Paused: Mostik gives them nothing.")
                 : leaves.agents
                    ? L("По запросу читают встречи, расшифровки, историю диктовок, словарь и календарь. Прочитанное уходит в облако их модели.",
                        "On request they read meetings, transcripts, dictation history, glossary and calendar. What they read goes to their model’s cloud.")
                    : L("Mostik не видит подключённых агентов.", "Mostik sees no connected agents."),
                 details: L("Claude Code, Codex и команда mostik в терминале. Стоит ли пакет Mostik в Claude Desktop или другом клиенте MCP, Mostik не знает: если вы его ставили, он читает то же самое.",
                            "Claude Code, Codex and the mostik terminal command. Mostik can’t tell whether its package is installed in Claude Desktop or another MCP client; if you installed it, it reads the same data."),
                 out: leaves.agents) { agentButtons(leaves) }
            if let message = tools.message { FormNote(text: message) }
            FormDivider()
            let hint = s.agentContext.hookEnabled && !s.sendNothing
            line(L("Ближайшая встреча — агенту", "Your next meeting, to agents"),
                 s.sendNothing ? L("На паузе: Mostik ничего им не отдаёт.", "Paused: Mostik gives them nothing.")
                 : hint ? (s.agentContext.includeAttendees
                         ? L("Название и участники — агенту на старте, он шлёт их в облако.", "Title and attendees go to the agent at start, and on to its cloud.")
                         : L("Название — агенту на старте, он шлёт его в облако.", "The title goes to the agent at start, and on to its cloud."))
                      // По MCP календарь агент читает и без хука; имена участников — по той же настройке.
                      : (s.agentContext.includeAttendees
                         ? L("На старте — нет; подключённый по MCP агент видит календарь с именами участников.", "Not at start; an agent connected over MCP sees the calendar with attendees’ names.")
                         : L("На старте — нет; подключённый по MCP агент видит календарь без имён участников.", "Not at start; an agent connected over MCP sees the calendar without attendees’ names.")),
                 out: !s.sendNothing && (hint || s.agentContext.includeAttendees)) {
                toggle(L("Ближайшая встреча — агенту", "Your next meeting, to agents"), isOn: hint, enabled: !s.sendNothing) { on in
                    update { $0.agentContext.hookEnabled = on; $0.agentContext.hookExplicit = true }
                }
            }
            // Необязательные выходы в сеть — только когда настроены.
            if !leaves.calendars.isEmpty {
                FormDivider()
                line(L("Календарь", "Calendar"),
                     leaves.calendars.map(calendarName).joined(separator: L(" и ", " and "))
                        + L(": Mostik раз в 5 минут запрашивает события. Встречи и диктовки туда не уходят.",
                            ": Mostik requests events every 5 minutes. No meetings or dictations go there."),
                     out: true) {
                    VStack(alignment: .trailing, spacing: DS.Space.xxs) {
                        ForEach(leaves.calendars, id: \.self) { kind in
                            quiet(L("Отключить \(calendarName(kind))", "Disconnect \(calendarName(kind))")) { model.onDisconnectCalendar(kind) }
                        }
                    }
                }
            }
            if !s.meetingHook.command.trimmingCharacters(in: .whitespaces).isEmpty {
                FormDivider()
                line(L("Своя команда после встречи", "Your command after a meeting"),
                     leaves.meetingCommand ? L("Получает папку встречи. Что из неё уйдёт дальше, решает сама команда.",
                                               "Gets the meeting folder. What it sends on is up to the command.")
                                           : L("Не запускается.", "Doesn’t run."),
                     out: leaves.meetingCommand) {
                    toggle(L("Своя команда после встречи", "Your command after a meeting"),
                           isOn: leaves.meetingCommand, enabled: !s.sendNothing) { on in update { $0.meetingHook.enabled = on } }
                }
            }
            // Пока лента обновлений не задана, строки нет.
            if model.updatesConfigurable, let updates {
                FormDivider()
                updates
            }
        }
        .onAppear { tools.onRefresh() }
        .onDisappear { model.polishConsentPending = false }
        .sheet(item: Binding(get: { tools.pending }, set: { tools.pending = $0 })) { pending in
            AgentInstallSheet(pending: pending, includeAttendees: s.agentContext.includeAttendees,
                              onInstall: tools.onInstall, onCancel: { tools.pending = nil })
        }
    }

    /// Диктовка и то, что уходит только вместе с ней: контекст и голосовые команды.
    @ViewBuilder private func dictationRows(_ leaves: DataLeaving) -> some View {
        let s = model.settings
        line(L("Текст диктовки", "Dictated text"), dictation(leaves), out: leaves.dictationToCloud || leaves.agents) {
            toggle(L("Текст диктовки", "Dictated text"), isOn: leaves.dictationToCloud || model.polishConsentPending,
                   enabled: !s.sendNothing, set: setDictation)
        }
        if model.polishConsentPending { PolishCloudConsent(model: model, offerMeetings: false) }
        FormDivider()
        line(L("Текст вокруг курсора", "Text around the cursor"),
             leaves.clipboardToCloud ? L("Уходит в Anthropic или OpenAI вместе с диктовкой, и буфер обмена тоже.", "Goes to Anthropic or OpenAI with the dictation, and so does the clipboard.")
             : leaves.contextToCloud ? L("Уходит в Anthropic или OpenAI вместе с диктовкой.", "Goes to Anthropic or OpenAI with the dictation.")
             : leaves.dictationToCloud ? L("В облако не уходит.", "Never goes to the cloud.")
                                       : L("В облако не уходит: его можно отправлять только вместе с диктовкой.", "Not sent to the cloud: it can only go along with the dictation."),
             out: leaves.contextToCloud) {
            toggle(L("Текст вокруг курсора", "Text around the cursor"), isOn: leaves.contextToCloud, enabled: leaves.dictationToCloud) { on in
                update {
                    if on { $0.polish.context.enabled = true }
                    $0.polish.context.toCloud = on
                }
            }
        }
        FormDivider()
        line(L("Правка и действия голосом", "Voice edit and voice actions"),
             leaves.polishToCloud ? voice(leaves)
                                  : L("В облако не уходят: для них нужна отправка диктовки.", "Not sent to the cloud: they need dictation to be sent."),
             out: leaves.voiceEditToCloud || leaves.voiceIntentsToCloud) {
            toggle(L("Правка и действия голосом", "Voice edit and voice actions"),
                   isOn: leaves.voiceEditToCloud || leaves.voiceIntentsToCloud, enabled: leaves.polishToCloud) { on in
                update { $0.voiceEdit = on; $0.voiceIntents.enabled = on }
            }
        }
    }

    // MARK: переключатели

    private func update(_ change: (inout MostikSettings) -> Void) {
        var s = model.settings
        change(&s)
        model.onUpdateSettings(s)
    }

    /// Впервые — через согласие под строкой; выключить — то же, что «Отозвать согласие» в «Тексте».
    private func setDictation(_ on: Bool) {
        guard on else {
            model.polishConsentPending = false
            model.meetingAI.offerAfterPolish = false
            return update {
                $0.polish.cloudConsent = false
                if $0.polish.backend.isCloud { $0.polish.backend = wasLocal ? .mlx : .off }
                $0.polish.pausedBackend = nil
            }
        }
        wasLocal = model.settings.polish.backend == .mlx
        guard model.settings.polish.cloudConsent else { model.polishConsentPending = true; return }
        update { $0.polish.backend = .claude; $0.polish.pausedBackend = nil }
    }

    /// Расшифровки в облако — только через согласие: в них чужие слова. Выключили — сводки делает модель
    /// на этом Mac, если она скачана и ей хватает памяти; нет — встречи только расшифровываются.
    private func setMeetings(_ on: Bool) {
        meetingsPending = on
        guard !on else { return }
        let local = model.localLLMInstalled && MemoryProfile.lowGigabytes() == nil
        if MeetingCloudPolicy.consented(model.settings) {
            update { if local { $0.useLocalModelForMeetings() } else { $0.revokeMeetingAI() } }
        }
    }

    private var meetingsConsent: some View {
        MeetingConsentText.block {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                MeetingConsentText.warningRow()
                LedgerLine(now: false, what: MeetingConsentText.ledger)
                HStack(spacing: DS.Space.xs) {
                    Spacer(minLength: 0)
                    Button(L("Отмена", "Cancel")) { meetingsPending = false }
                        .buttonStyle(.mostik(.quiet, compact: true))
                    Button(L("Включить для встреч", "Turn on for meetings")) {
                        meetingsPending = false
                        update {
                            if !$0.meetingEffectiveBackend.isCloud { $0.meetingBackend = .claude }
                            $0.grantMeetingAI()
                        }
                    }
                    .buttonStyle(.mostik(.primary, compact: true))
                }
            }
        }
    }

    /// Плагины Mostik отключаются отсюда же, через тот же лист, что в «Агентах». Остальное (прежняя установка,
    /// команда в терминале) снимается только там, где видно, что именно стоит.
    @ViewBuilder private func agentButtons(_ leaves: DataLeaving) -> some View {
        let claude = tools.claudePlugin.state != .none && !tools.claudePlugin.foreignMarketplace
        let codex = tools.codexPlugin.state != .none && !tools.codexPlugin.foreignMarketplace
        if claude || codex {
            VStack(alignment: .trailing, spacing: DS.Space.xxs) {
                if claude { quiet(L("Отключить Claude Code…", "Disconnect Claude Code…")) { tools.onRemove(.claudeCode) } }
                if codex { quiet(L("Отключить Codex…", "Disconnect Codex…")) { tools.onRemove(.codex) } }
            }
            .disabled(tools.busy)
        } else if model.visibleSettingsPanes.contains(.agents) {
            quiet(tools.agentAccess || tools.cliLinked ? L("Открыть «Агенты»", "Open Agents") : L("Подключить…", "Connect…")) {
                model.openSettings(.pane(SettingsPane.agents.rawValue))
            }
        }
    }

    private func calendarName(_ kind: CalendarAccounts.Kind) -> String { kind == .google ? "Google" : L("Яндекс", "Yandex") }

    private func quiet(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(.mostik(.quiet, compact: true))
            .padding(.trailing, -10)  // текст — по правой колонке контролов
    }

    private func toggle(_ title: String, isOn: Bool, enabled: Bool, set: @escaping (Bool) -> Void) -> some View {
        FormSwitch(isOn: Binding(get: { isOn }, set: set), label: L("Отправлять: ", "Send: ") + title)
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.5)
    }

    private func dictation(_ leaves: DataLeaving) -> String {
        if leaves.polishToCloud {
            return L("Уходит в Anthropic или OpenAI: причёсывает Claude/Codex.", "Goes to Anthropic or OpenAI: Claude/Codex polishes it.")
        }
        if !leaves.cloudScenarios.isEmpty {
            let names = leaves.cloudScenarios.joined(separator: ", ")
            return L("Уходит в Anthropic или OpenAI только по сценариям: \(names).", "Goes to Anthropic or OpenAI only in these scenarios: \(names).")
        }
        return leaves.agents
            ? L("Для причёсывания не уходит, но историю диктовок читают подключённые агенты.", "Not sent for polishing, but connected agents can read your dictation history.")
            : L("Остаётся на этом Mac.", "Stays on this Mac.")
    }

    private func voice(_ leaves: DataLeaving) -> String {
        switch (leaves.voiceEditToCloud, leaves.voiceIntentsToCloud) {
        case (true, true): return L("Выделенный текст и команды уходят в Anthropic или OpenAI.", "The selected text and commands go to Anthropic or OpenAI.")
        case (true, false): return L("Выделенный текст и команда правки уходят в Anthropic или OpenAI.", "The selected text and the edit command go to Anthropic or OpenAI.")
        case (false, true): return L("Текст команды уходит в Anthropic или OpenAI.", "The command text goes to Anthropic or OpenAI.")
        case (false, false): return L("В облако не уходят.", "Not sent to the cloud.")
        }
    }

    private func transcripts(_ leaves: DataLeaving) -> String {
        if leaves.meetingsToCloud {
            return leaves.questionsToCloud
                ? L("Уходят в Anthropic или OpenAI для заметок, сводки и ответов на вопросы.", "Go to Anthropic or OpenAI for notes, summary and answers to questions.")
                : L("Уходят в Anthropic или OpenAI для заметок и сводки.", "Go to Anthropic or OpenAI for notes and summary.")
        }
        return leaves.agents
            ? L("Для сводки не уходят, но их читают подключённые агенты.", "Not sent for summaries, but connected agents can read them.")
            : L("Остаются на этом Mac.", "Stay on this Mac.")
    }

    private func line<Control: View>(_ title: String, _ state: String, details: String? = nil, out: Bool,
                                     @ViewBuilder control: () -> Control) -> some View {
        FormRow(title: title, hint: state, details: details, status: out ? Palette.doubt : Palette.accent, control: control)
    }
}

// MARK: - Клавиша записи и микрофон (R3b)

/// Выбор клавиши записи одним контролом: три клавиши, нажатая — выбранная.
/// Плитка-картинка и сегменты рядом говорили одно и то же дважды.
struct KeyPicker: View {
    @Binding var selection: String

    /// Меньше — и подпись «правый» упирается в обводку выбранной клавиши.
    private static let capSize: CGFloat = 48

    private var keys: [(id: String, symbol: String, caption: String?, spoken: String)] {
        [("rightOption", "⌥", L("правый", "right"), L("правый Option", "right Option")),
         ("rightCommand", "⌘", L("правый", "right"), L("правый Command", "right Command")),
         ("fn", "fn", nil, "fn")]
    }

    var body: some View {
        HStack(spacing: DS.Space.xs) {
            ForEach(keys, id: \.id) { key in
                let on = selection == key.id
                Button { withAnimation(Motion.quick) { selection = key.id } } label: {
                    KeyCap(symbol: key.symbol, caption: key.caption, size: Self.capSize, pressed: on)
                        .overlay {
                            // Выбранная клавиша — обводка акцентом по контуру самой клавиши.
                            RoundedRectangle(cornerRadius: Self.capSize * 0.18, style: .continuous)
                                .strokeBorder(Palette.accent, lineWidth: 1.5)
                                .offset(y: on ? 2 : 0)
                                .opacity(on ? 1 : 0)
                        }
                        .padding(.vertical, 3)  // нижняя губа клавиши и зона нажатия 54 pt
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(key.spoken)
                .accessibilityAddTraits(on ? [.isSelected, .isButton] : .isButton)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Клавиша записи", "Record key"))
    }
}

/// Вход звука в Настройках (R3b).
public struct InputDevice: Identifiable, Hashable, Sendable {
    public let id: UInt32
    /// UID Core Audio: по нему выбор хранится в настройках, числовой `id` меняется при переподключении.
    public let uid: String
    public let name: String
    public init(id: UInt32, uid: String, name: String) { self.id = id; self.uid = uid; self.name = name }
}

/// Первая строка группы «Микрофон»: с какого входа пишет Mostik (R3b, `MicChoice`).
/// Выбор — только для захвата Mostik; вход по умолчанию в macOS не меняется, Zoom и Телемост не задеты.
struct MicrophoneRow: View {
    @ObservedObject var model: AppModel

    private var devices: [MicChoice.Device] { model.inputDevices.map { MicChoice.Device(id: $0.id, uid: $0.uid, name: $0.name) } }

    private var options: [(String, String)] {
        var list: [(String, String)] = [("", L("Как в системе", "System default"))]
        list += model.inputDevices.map { ($0.uid, $0.name) }
        let chosen = model.settings.micDeviceUID
        if !chosen.isEmpty, !model.inputDevices.contains(where: { $0.uid == chosen }) {
            let name = model.settings.micDeviceName.isEmpty ? L("Выбранный микрофон", "Chosen microphone") : model.settings.micDeviceName
            list.append((chosen, name + L(" — не подключён", " — not connected")))
        }
        return list
    }

    var body: some View {
        FormRow(title: L("Вход", "Input"),
                hint: MicChoice.hint(chosenUID: model.settings.micDeviceUID, chosenName: model.settings.micDeviceName,
                                     devices: devices)) {
            FormMenu(options: options,
                     selection: Binding(get: { model.settings.micDeviceUID },
                                        set: { uid in
                                            var s = model.settings
                                            s.micDeviceUID = uid
                                            if let device = model.inputDevices.first(where: { $0.uid == uid }) {
                                                s.micDeviceName = device.name
                                            } else if uid.isEmpty {
                                                s.micDeviceName = ""
                                            }
                                            model.onUpdateSettings(s)
                                        }),
                     label: L("Вход микрофона", "Microphone input"))
        }
    }
}

/// Строка из сводки приватности «Что уходит с этого Mac» — с той же точкой состояния, что в «Приватности и данных».
private struct LedgerLine: View {
    let now: Bool
    /// Согласие дано, но «Ничего не отправлять» включено.
    var paused = false
    let what: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            StatusDot(color: paused ? Palette.accent : Palette.doubt, size: 7)
            (Text(now ? L("Что уходит с этого Mac: ", "What leaves this Mac: ")
                      : L("В «Что уходит с этого Mac» станет: ", "“What leaves this Mac” will say: "))
                .foregroundStyle(Palette.inkSecondary)
             + Text(paused ? L("ничего, пауза", "nothing, paused") : what).fontWeight(.semibold).foregroundStyle(Palette.ink))
                .font(FormType.hint)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}

private enum MeetingConsentText {
    static var ledger: String { L("расшифровки встреч уходят в Anthropic или OpenAI", "meeting transcripts go to Anthropic or OpenAI") }
    static var warning: String {
        L("Заметки, сводку и задачи сделает Claude или Codex по вашей подписке. Уйдёт текст расшифровки и пометки, звук — никогда. В расшифровке слова других участников, поэтому согласие отдельное от диктовки. Встречи «Только на этом Mac» не уходят.",
          "Claude or Codex writes the notes, summary and tasks under your subscription. The transcript text and marks are sent, never audio. It holds other people’s words, so this consent is separate from dictation. Meetings marked “This Mac only” are never sent.")
    }

    static func block<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(DS.Space.s)
            .background(Palette.doubtSoft, in: RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous))
            .padding(.bottom, DS.Space.s)
            .accessibilityElement(children: .contain)
    }

    static func warningRow() -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
            Image(systemName: "cloud")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.doubt)
                .accessibilityHidden(true)
            Text(warning)
                .font(TType.callout)
                .foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// «Текст»: Claude только что включён — тут же спросить, не включить ли его и для встреч.
private struct MeetingCloudOffer: View {
    @ObservedObject var model: AppModel
    @ObservedObject var ai: MeetingAIModel

    init(model: AppModel) {
        self.model = model
        self.ai = model.meetingAI
    }

    var body: some View {
        if ai.offerAfterPolish && !MeetingCloudPolicy.cloudAllowed(model.settings) {
            MeetingConsentText.block {
                VStack(alignment: .leading, spacing: DS.Space.s) {
                    Text(L("Включить Claude/Codex и для встреч?", "Use Claude/Codex for meetings too?"))
                        .font(TType.bodyStrong).foregroundStyle(Palette.ink)
                    MeetingConsentText.warningRow()
                    LedgerLine(now: false, what: MeetingConsentText.ledger)
                    HStack(spacing: DS.Space.xs) {
                        Spacer(minLength: 0)
                        Button(L("Не сейчас", "Not now")) { ai.offerAfterPolish = false }
                            .buttonStyle(.mostik(.quiet, compact: true))
                        Button(L("Включить и для встреч", "Turn on for meetings")) {
                            var s = model.settings
                            s.grantMeetingAI()
                            ai.offerAfterPolish = false
                            model.onUpdateSettings(s)
                        }
                        .buttonStyle(.mostik(.primary, compact: true))
                    }
                }
            }
        }
    }
}

/// «Встречи»: выбор того же вида, что «Чем причёсывать» в «Тексте». Для Claude — согласие на месте выбора,
/// без окна поверх Настроек; при смене модели оно сбрасывается (`MeetingCloudPolicy.reconcile`).
private struct MeetingNotesChoice: View {
    @ObservedObject var model: AppModel
    @ObservedObject var ai: MeetingAIModel

    init(model: AppModel) {
        self.model = model
        self.ai = model.meetingAI
    }

    /// Модель встреч бывает своя, не та же, что у диктовки: спрашиваем именно её.
    private var cloud: Bool { model.settings.meetingEffectiveBackend.isCloud }
    private var pending: Bool { ai.consentFor == MeetingAIModel.settingsConsent }

    var body: some View {
        let on = MeetingCloudPolicy.toggleIsOn(model.settings)
        FormRow(title: L("Заметки, сводка и задачи", "Notes, summary and tasks"),
                hint: hint(on: on || pending),
                details: L("После расшифровки пометки становятся заметками, появляются сводка и задачи. Работает модель, выбранная выше; ей уходит текст расшифровки, не звук. С Claude нужно отдельное согласие: в расшифровке чужие голоса. При смене модели Mostik спросит снова.",
                           "After transcription, marks become notes, plus a summary and tasks. The model chosen above does it; it gets the transcript text, not audio. Claude needs a separate consent, since the transcript holds other people’s voices. Change the model and Mostik asks again.")) {
            Segmented(options: [(false, L("Выкл", "Off")), (true, cloud ? "Claude/Codex" : L("На этом Mac", "On this Mac"))],
                      selection: Binding(get: { on || pending }, set: { choose($0) }))
                .accessibilityLabel(L("Заметки, сводка и задачи", "Notes, summary and tasks"))
        }
        if pending {
            consent
        } else if cloud && on {
            notice
        }
    }

    private func hint(on: Bool) -> String {
        guard on else { return L("Встречи только расшифровываются.", "Meetings are only transcribed.") }
        return cloud ? L("Через Claude/Codex по подписке: расшифровка уходит в Anthropic или OpenAI.", "Via Claude/Codex on your subscription: the transcript goes to Anthropic or OpenAI.")
                     : L("Модель на этом Mac получает текст расшифровки, не звук.", "The on-device model gets the transcript text, never audio.")
    }

    private func choose(_ value: Bool) {
        if !value { ai.consentFor = nil }
        switch MeetingCloudPolicy.toggle(value, settings: model.settings) {
        case .apply(let s): model.onUpdateSettings(s)
        case .askCloudConsent: ai.consentFor = MeetingAIModel.settingsConsent
        }
    }

    private var consent: some View {
        MeetingConsentText.block {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                MeetingConsentText.warningRow()
                LedgerLine(now: false, what: MeetingConsentText.ledger)
                HStack(spacing: DS.Space.xs) {
                    Spacer(minLength: 0)
                    Button(L("Отмена", "Cancel")) { ai.consentFor = nil }
                        .buttonStyle(.mostik(.quiet, compact: true))
                        .keyboardShortcut(.cancelAction)
                    Button(L("Включить для встреч", "Turn on for meetings")) {
                        var s = model.settings
                        s.grantMeetingAI()
                        ai.consentFor = nil
                        model.onUpdateSettings(s)
                    }
                    .buttonStyle(.mostik(.primary, compact: true))
                }
            }
        }
    }

    private var notice: some View {
        HStack(alignment: .center, spacing: DS.Space.xs) {
            LedgerLine(now: true, paused: model.settings.sendNothing, what: MeetingConsentText.ledger)
            Spacer(minLength: DS.Space.s)
            Button(L("Отозвать согласие", "Revoke consent")) {
                var s = model.settings
                s.revokeMeetingAI()
                model.onUpdateSettings(s)
            }
            .buttonStyle(.mostik(.quiet, compact: true))
        }
        .padding(.leading, DS.Space.s)
        .padding(.vertical, DS.Space.xxs)
        .background(Palette.doubtSoft, in: RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous))
        .padding(.bottom, DS.Space.s)
    }
}

/// Выбор модели для встреч: своя или как у диктовки (`MostikSettings.meetingBackend`).
enum MeetingModelChoice: Hashable {
    case same, mlx, claude, off

    init(_ backend: PolishBackend?) {
        switch backend {
        case nil: self = .same
        case .mlx?: self = .mlx
        case .claude?: self = .claude
        case .off?: self = .off
        }
    }

    var backend: PolishBackend? {
        switch self {
        case .same: nil
        case .mlx: .mlx
        case .claude: .claude
        case .off: .off
        }
    }

    /// Подсказка под выбором в одну строку: чего не хватает или куда уходят встречи «Только на этом Mac».
    static func hint(_ settings: MostikSettings, localInstalled: Bool) -> String {
        switch settings.meetingEffectiveBackend {
        case .off:
            // «Как у диктовки», а там модель выключена: сказать, почему сводок нет.
            return settings.meetingBackend == nil
                ? L("У диктовки модель выключена — сводок нет.", "Dictation has no model, so no summaries.")
                : L("Сводок и названий встреч нет.", "No meeting summaries or titles.")
        case .mlx:
            return localInstalled ? L("Расшифровки не уходят с этого Mac.", "Transcripts stay on this Mac.")
                                  : L("Модель на этом Mac не скачана.", "The on-device model isn’t downloaded.")
        case .claude:
            return localInstalled ? L("Встречи «Только на этом Mac» обрабатывает модель на этом Mac.", "The on-device model handles “This Mac only” meetings.")
                                  : L("Для встреч «Только на этом Mac» скачайте модель на этом Mac.", "“This Mac only” meetings need the on-device model. Download it first.")
        }
    }
}
