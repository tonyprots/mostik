import SwiftUI
import MostikCore

/// Настройки «Встречи» по порядку работы: до звонка, во время (M11, M13, W13, W14). Автостарта записи нет:
/// встречу начинает «Записать?» или ⌃⌘M. Всё, что трогает данные или запускает чужой код, выключено по умолчанию.
struct MeetingSettingsSection: View {
    enum Part { case before, during }
    @ObservedObject var model: AppModel
    var part: Part
    static let reminderLeads = [1, 2, 5, 10]

    var body: some View {
        switch part {
        case .before: before
        case .during: during
        }
    }

    private var before: some View {
        let calendar = model.settings.calendarEnabled
        return FormGroup(title: L("Перед встречей", "Before the meeting")) {
            FormToggle(title: L("Подсказывать о звонках", "Suggest recording calls"),
                       hint: L("Когда начнётся звонок, Mostik предложит его записать.", "When a call starts, Mostik offers to record it."),
                       details: L("Звонок занял микрофон — появится «Записать / Нет». Сам Mostik запись не начинает.",
                                  "When a call takes the mic, “Record / No” appears. Mostik never starts recording by itself."),
                       isOn: bind(\.meetingSuggest))
            FormDivider()
            // Напоминание: показывать ли и за сколько минут — одним меню.
            FormRow(title: L("Напоминать о встречах", "Meeting reminders"),
                    hint: calendar ? L("Перед началом появится карточка: ссылка на звонок и кнопка записи.",
                                       "Before the start you get a card with the call link and a record button.")
                                   : L("Включите календарь ниже: время встреч берётся из него.", "Turn on the calendar below: meeting times come from it."),
                    enabled: calendar) {
                FormMenu(options: [(0, L("Не напоминать", "Off"))] + Self.reminderLeads.map { ($0, L("За \($0) мин", "\($0) min before")) },
                         selection: Binding(get: { model.settings.meetingReminder ? model.settings.meetingReminderMinutes : 0 },
                                            set: { m in update { $0.meetingReminder = m > 0; if m > 0 { $0.meetingReminderMinutes = m } } }),
                         label: L("Напоминать о встречах", "Meeting reminders"))
            }
            FormDivider()
            ArchiveSettingsSection(model: model, part: .brief)
            FormDivider()
            FormToggle(title: L("Брать встречи из календаря", "Use your calendar"),
                       hint: calendar ? L("Mostik возьмёт оттуда название, участников и ссылку на звонок.",
                                          "Mostik takes the meeting title, attendees and call link from it.")
                                      : L("Тогда записи сами получат название и участников, а перед встречей придут напоминание и справка.",
                                          "Recordings then get a title and attendees by themselves, and you get a reminder and a brief before the meeting."),
                       details: L("Mostik только читает события и только из календарей, которые вы подключите. Имена участников ещё и пополняют словарь, чтобы фамилии писались правильно.",
                                  "Mostik only reads events, and only from the calendars you connect. Attendee names also go into the glossary so that surnames are spelled right."),
                       isOn: Binding(get: { calendar }, set: { model.onSetCalendarEnabled($0) }))
            if calendar {
                FormSub {
                    CalendarSourcesRows(model: model)
                    // Свой скрипт уже подключён — он тоже источник; подключают его в «Для разработчиков».
                    if model.settings.calendarCommand != nil {
                        FormDivider()
                        ExternalCalendarRow(model: model)
                    }
                }
            }
        }
        .sheet(item: Binding(get: { model.calendarPicker }, set: { model.calendarPicker = $0 })) { picker in
            CalendarPickerSheet(state: picker,
                                onSave: { s in
                                    model.calendarPicker = nil
                                    model.onSaveCalendars(s.kind, s.calendars.filter { s.selected.contains($0.id) })
                                },
                                onCancel: { model.calendarPicker = nil })
        }
        .sheet(item: Binding(get: { model.yandexSignIn }, set: { if $0 == nil { model.onCancelCalendarSignIn() } })) { state in
            YandexSignInSheet(state: state, onSubmit: model.onSubmitYandex, onCancel: model.onCancelCalendarSignIn)
        }
    }

    private var slidesBlocked: Bool { model.settings.meetingAssist.slides && !model.permissions.screenCapture }

    private var during: some View {
        FormGroup(title: L("Во время встречи", "During the meeting")) {
            MeetingLiveSettingsSection(model: model, part: .live)
            FormDivider()
            // Слайды (W26, отзыв автора): постоянная настройка вместо кнопки у записи «на одну встречу».
            FormToggle(title: L("Снимать слайды звонка", "Capture call slides"),
                       hint: slidesBlocked
                           ? L("Пока не работает: macOS нужен доступ «Запись экрана».", "Not working yet: macOS needs Screen Recording access.")
                           : L("Показали новый слайд, и его снимок появится на странице встречи. В браузере — пока открыта вкладка звонка. ",
                               "When a new slide is shown, its picture appears on the meeting page. In a browser, only while the call tab is open. ")
                           + (model.settings.meetingAssist.messengerWindow
                               ? L("Если звонок в Telegram или другом мессенджере, в кадр может попасть переписка.",
                                   "If the call is in Telegram or another messenger, your chats may get into the picture.")
                               : L("Окно Telegram и других мессенджеров — только если разрешите во время звонка: там видна переписка.",
                                   "Telegram and other messengers only if you allow it during the call: their window shows your chats.")),
                       details: L("Mostik раз в \(model.settings.meetingAssist.frameInterval) с смотрит на окно звонка и сохраняет кадр, когда слайд сменился. Другие приложения не снимаются, а окно мессенджера — только когда звонок идёт в нём самом. Текст слайдов распознаётся на Mac и попадает в сводку встречи. Встречи «Только текст» не снимаются; у встреч «Только на этом Mac» кадры, как и расшифровка, не уходят в облако и агентам. В самой встрече съёмку можно выключить.",
                                  "Every \(model.settings.meetingAssist.frameInterval) s Mostik looks at the call window and saves a frame when the slide changes. Other apps are never captured, and a messenger’s window only while the call is in that messenger. Slide text is recognised on the Mac and goes into the meeting summary. “Text only” meetings are never captured; for “This Mac only” meetings frames, like the transcript, never go to the cloud or agents. You can turn it off during a meeting."),
                       warning: slidesBlocked,
                       action: slidesBlocked ? (L("Дать доступ", "Allow access"), { model.onRequestPermission(.screenCapture) }) : nil,
                       isOn: Binding(get: { model.settings.meetingAssist.slides },
                                     set: { on in
                                         var s = model.settings
                                         s.meetingAssist.slides = on
                                         // Включил сам — значит, и звонки в мессенджерах; выключил — согласие снято.
                                         s.meetingAssist.messengerWindow = on
                                         model.onUpdateSettings(s)
                                         if on { model.meetingAssist.onEnableSlides() }
                                     }))
            FormDivider()
            MeetingAssistSettingsSection(model: model)  // П7: подсказки во время встречи
            FormDivider()
            MeetingLiveSettingsSection(model: model, part: .more)  // ⌃⌘M, шум и эхо
        }
    }

    private func bind<T>(_ keyPath: WritableKeyPath<MostikSettings, T>) -> Binding<T> {
        Binding(get: { model.settings[keyPath: keyPath] }, set: { value in update { $0[keyPath: keyPath] = value } })
    }

    private func update(_ change: (inout MostikSettings) -> Void) {
        var s = model.settings
        change(&s)
        model.onUpdateSettings(s)
    }
}

/// Что делать со звуком встречи — одна строка вместо двух переключателей («Убирать в Корзину» и «Только текст»).
/// Живёт в «Приватность и данные → Хранение». «Только текст» — выбор для новых встреч; во вкладке и меню записи
/// переключателя нет (D4), там только строка-состояние.
struct MeetingAudioRow: View {
    @ObservedObject var model: AppModel

    enum Choice: Hashable { case keep, trash, none }

    private var choice: Choice {
        if model.settings.meetingLive.textOnlyDefault { return .none }
        return model.settings.trashAudioAfterSummary ? .trash : .keep
    }

    var body: some View {
        FormRow(title: L("Звук встреч", "Meeting audio"),
                hint: hint,
                details: L("«В Корзину» — когда расшифровка и сводка готовы, звук уходит в Корзину; пока он там, можно вырезать отрывок или распознать заново. «Не хранить» — звук удаляется сразу после расшифровки, без Корзины, даже если расшифровка не удалась. Выбор действует на все новые встречи.",
                           "“To Trash”: once the transcript and summary are ready, audio goes to the Trash; while it’s there you can cut a clip or re-transcribe. “Don’t keep”: audio is deleted right after transcription, bypassing the Trash, even if transcription fails. The choice applies to every new meeting.")) {
            Segmented(options: [(Choice.keep, L("Хранить", "Keep")),
                                (.trash, L("В Корзину", "To Trash")),
                                (.none, L("Не хранить", "Don’t keep"))],
                      selection: Binding(get: { choice }, set: { set($0) }))
        }
    }

    private var hint: String {
        switch choice {
        case .keep: L("Звук остаётся в папке встречи.", "Audio stays in the meeting folder.")
        case .trash: L("Звук уйдёт в Корзину после сводки. Текст остаётся.", "Audio goes to the Trash after the summary. The text stays.")
        case .none: L("Остаётся только текст расшифровки.", "Only the transcript text is kept.")
        }
    }

    private func set(_ value: Choice) {
        var s = model.settings
        s.meetingLive.textOnlyDefault = value == .none
        s.trashAudioAfterSummary = value == .trash
        model.onUpdateSettings(s)
    }
}

/// Свои скрипты — в «Встречи → Для разработчиков»: после встречи и вместо календаря. Лимит времени (60 с) и повтор после сводки —
/// умолчания без контрола (решение автора); подробности — в «i».
struct MeetingHookRows: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let hook = model.settings.meetingHook
        VStack(alignment: .leading, spacing: 0) {
            FormToggle(title: L("Запускать свой скрипт после встречи", "Run your script after a meeting"),
                       hint: L("Скрипт получит папку встречи и может, например, переложить заметки в Obsidian.", "The script gets the meeting folder and can, for example, copy notes to Obsidian."),
                       details: L("Ваша команда получит папку встречи в $1 и MOSTIK_MEETING_DIR — после расшифровки и ещё раз после сводки. Встречи «только на этом Mac» не передаются. Запуск — /bin/zsh без ~/.zprofile и ~/.zshrc, программы вне /usr/bin — по полному пути. Вывод — в ~/Library/Logs/Mostik/meeting-hooks.log.",
                                  "Your command gets the meeting folder as $1 and MOSTIK_MEETING_DIR — after the transcript and again after the summary. “This Mac only” meetings are skipped. It runs in /bin/zsh without ~/.zprofile or ~/.zshrc, so use full paths for programs outside /usr/bin. Output goes to ~/Library/Logs/Mostik/meeting-hooks.log."),
                       isOn: bind(\.meetingHook.enabled))
            if hook.enabled {
                MostikTextField(placeholder: L("например: ~/bin/to-obsidian.sh \"$1\"", "e.g. ~/bin/to-obsidian.sh \"$1\""),
                                text: bind(\.meetingHook.command), leadingSymbol: "terminal", monospaced: true)
                    .padding(.bottom, DS.Space.s)
            }
        }
    }

    private func bind<T>(_ keyPath: WritableKeyPath<MostikSettings, T>) -> Binding<T> {
        Binding(get: { model.settings[keyPath: keyPath] },
                set: { value in
                    var s = model.settings
                    s[keyPath: keyPath] = value
                    model.onUpdateSettings(s)
                })
    }
}

/// Внешний календарь — команда (docs/external-calendar.md): для календаря, которого нет в Календаре macOS.
struct ExternalCalendarRow: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let path = model.settings.calendarCommand
        FormRow(title: L("Календарь из своего скрипта", "Calendar from your script"),
                hint: path == nil
                    ? L("Если вашего календаря нет в macOS: скрипт отдаёт Mostik список встреч.", "For a calendar that isn’t in macOS: the script gives Mostik the list of meetings.")
                    : model.externalCalendarStatus ?? (path! as NSString).lastPathComponent,
                details: L("Mostik раз в 5 минут запускает выбранный файл с аргументами --from и --to и читает из него события в JSON: название, время, участников, ссылку на звонок. Файл запускается без оболочки и без ключей Mostik. Формат — docs/external-calendar.md.",
                           "Every 5 minutes Mostik runs the chosen file with --from and --to and reads events as JSON: title, time, attendees, call link. It runs without a shell and without Mostik’s keys. Format: docs/external-calendar.md."),
                warning: model.externalCalendarStatus?.hasPrefix(L("Ошибка", "Error")) == true) {
            if path == nil {
                Button(L("Выбрать файл…", "Choose File…")) { model.onChooseCalendarCommand() }
                    .buttonStyle(.mostik(.secondary, compact: true))
            } else {
                Button(L("Обновить", "Refresh")) { model.onRefreshCalendarCommand() }
                    .buttonStyle(.mostik(.quiet, compact: true))
                Button(L("Отключить", "Disconnect")) { model.onClearCalendarCommand() }
                    .buttonStyle(.mostik(.quiet, compact: true))
            }
        }
    }
}
