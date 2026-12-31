import SwiftUI
import MostikCore

/// «Ничего не отправлять»: один выключатель поверх остальных. Согласия и выбор моделей не трогает.
struct SendNothingSection: View {
    @ObservedObject var model: AppModel

    private var isOn: Binding<Bool> {
        Binding(get: { model.settings.sendNothing }, set: { on in
            var s = model.settings
            s.sendNothing = on
            model.onUpdateSettings(s)
        })
    }

    var body: some View {
        FormGroup {
            FormToggle(title: L("Ничего не отправлять", "Send nothing"),
                       hint: model.settings.sendNothing
                           ? L("Включено: Claude/Codex, агенты и онлайн-календари на паузе. Ваш выбор сохранён.",
                               "On: Claude/Codex, agents and online calendars are paused. Your choices are kept.")
                           : L("Одним движением поставить на паузу Claude/Codex, агентов и онлайн-календари.",
                               "Pause Claude/Codex, agents and online calendars in one move."),
                       details: L("Пока включено, Mostik не отправляет текст в Claude или Codex, не отдаёт встречи и диктовки агентам через mostik и MCP, не запрашивает Google и Яндекс Календарь и не запускает вашу команду после встречи. Диктовка, расшифровка и модель на этом Mac работают как обычно. Мимо выключателя идут проверка обновлений и загрузка моделей, которую начинаете вы; ваши данные в них не уходят. Программы, у которых есть доступ к вашим файлам, Mostik остановить не может.",
                                  "While on, Mostik sends no text to Claude or Codex, gives agents no meetings or dictations over mostik or MCP, doesn’t query Google or Yandex Calendar and doesn’t run your after-meeting command. Dictation, transcription and the on-device model work as usual. Update checks and model downloads you start still go online; they carry none of your data. Mostik can’t stop programs that have access to your files."),
                       isOn: isOn)
        }
    }
}

/// В «Тексте» и «Встречах»: выбранное облако стоит на паузе. Без этой строки выбор Claude выглядел бы рабочим.
struct SendNothingNotice: View {
    @ObservedObject var model: AppModel

    var body: some View {
        if model.settings.sendNothing {
            FormGroup {
                FormRow(title: L("Включено «Ничего не отправлять»", "“Send nothing” is on"),
                        hint: L("Claude/Codex, агенты и онлайн-календари на паузе.", "Claude/Codex, agents and online calendars are paused."),
                        warning: true) {
                    Button(L("Выключить", "Turn off")) {
                        var s = model.settings
                        s.sendNothing = false
                        model.onUpdateSettings(s)
                    }
                    .buttonStyle(.mostik(.secondary, compact: true))
                    .accessibilityLabel(L("Выключить «Ничего не отправлять»", "Turn off “Send nothing”"))
                }
            }
        }
    }
}

/// Сроки хранения встреч: звук и встреча целиком. По умолчанию — всегда.
struct MeetingKeepRows: View {
    @ObservedObject var model: AppModel

    /// Звук новых встреч и так не хранится — срок для него показывать незачем, пока его не задали.
    private var showsAudio: Bool {
        let s = model.settings
        return s.meetingAudioDays != nil || !(s.meetingLive.textOnlyDefault || s.trashAudioAfterSummary)
    }

    var body: some View {
        if showsAudio {
            FormRow(title: L("Срок хранения звука", "Keep meeting audio for"),
                    hint: model.settings.meetingAudioDays == nil
                        ? L("Звук сам не удаляется.", "Audio is never removed automatically.")
                        : L("Старше — в Корзину. Расшифровка остаётся.", "Older audio goes to the Trash. The transcript stays."),
                    details: L("Звук встречи без расшифровки не удаляется: кроме него от встречи ничего нет.",
                               "Audio of a meeting without a transcript is never removed: there’s nothing else left of it.")) {
                menu(.audio, model.settings.meetingAudioDays, label: L("Срок хранения звука встреч", "How long to keep meeting audio"))
            }
            FormDivider()
        }
        FormRow(title: L("Срок хранения встреч", "Keep meetings for"),
                hint: model.settings.meetingDays == nil
                    ? L("Встречи сами не удаляются.", "Meetings are never removed automatically.")
                    : L("Старше — в Корзину целиком: звук, расшифровка, сводка.", "Older meetings go to the Trash whole: audio, transcript, summary."),
                details: L("Срок считается от начала встречи, у импортированной записи — от дня импорта. Из Корзины встречу можно вернуть, пока вы её не очистили.",
                           "Counted from the start of the meeting, or from the import day for imported recordings. You can restore a meeting from the Trash until you empty it.")) {
            menu(.meeting, model.settings.meetingDays, label: L("Срок хранения встреч", "How long to keep meetings"))
        }
    }

    private func menu(_ kind: AppModel.MeetingKeep, _ days: Int?, label: String) -> some View {
        let options = [(0, L("Всегда", "Forever"))] + MeetingRetention.choices.map { ($0, Self.title($0)) }
        return FormMenu(options: options,
                        selection: Binding(get: { days ?? 0 },
                                           set: { value in model.onChooseMeetingKeep(kind, value == 0 ? nil : value) }),
                        label: label)
    }

    static func title(_ days: Int) -> String {
        days == 365 ? L("Год", "1 year") : L("\(days) дней", "\(days) days")
    }
}

/// Шифрование диска выключено: записи Mostik лежат обычными файлами. Включено или неизвестно — строки нет.
struct FileVaultRow: View {
    @ObservedObject var model: AppModel

    var body: some View {
        if model.fileVaultOn == false {
            FormDivider()
            FormRow(title: L("Шифрование диска выключено", "Disk encryption is off"),
                    hint: L("Включите FileVault, чтобы диктовки и встречи нельзя было прочитать без вашего пароля.",
                            "Turn on FileVault so your dictations and meetings can’t be read without your password."),
                    details: L("Mostik хранит записи обычными файлами в вашей папке пользователя. FileVault шифрует весь диск средствами macOS. Сохраните ключ восстановления, который она предложит: без него и без пароля данные не вернуть.",
                               "Mostik keeps recordings as regular files in your user folder. FileVault encrypts the whole disk with macOS itself. Save the recovery key it offers: without the key or your password the data can’t be recovered."),
                    warning: true) {
                Button(L("Открыть FileVault", "Open FileVault")) { model.onOpenFileVault() }
                    .buttonStyle(.mostik(.secondary, compact: true))
            }
        }
    }
}
