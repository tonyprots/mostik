import SwiftUI
import MostikCore

/// Название встречи в шапке окна встречи: переименовать на месте, вопрос «Это …?» и выбор события.
/// Работает для идущей записи, расшифровки и архива одинаково (`MeetingExtrasModel.onRenameMeeting`).
struct MeetingTitleEditor: View {
    @ObservedObject var extras: MeetingExtrasModel
    let meeting: AppModel.MeetingItem
    @State private var editing = false
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            if editing {
                HStack(spacing: DS.Space.s) {
                    MostikTextField(placeholder: L("Название встречи", "Meeting title"), text: $draft)
                        .onSubmit(save)
                        .onExitCommand { editing = false }
                    Button(L("Отмена", "Cancel")) { editing = false }.buttonStyle(.mostik(.quiet, compact: true))
                    Button(L("Готово", "Done"), action: save).buttonStyle(.mostik(.primary, compact: true))
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
                    Text(meeting.title).font(TType.title)
                        .fixedSize(horizontal: false, vertical: true)
                    Button { draft = meeting.title; editing = true } label: {
                        Image(systemName: "pencil")
                    }
                    .buttonStyle(.mostik(.quiet, compact: true))
                    .help(L("Переименовать встречу", "Rename this meeting"))
                    .accessibilityLabel(L("Переименовать встречу", "Rename this meeting"))
                }
            }
            if let suggestion = extras.calendar[meeting.id]?.suggestion {
                MeetingCalendarQuestion(extras: extras, meeting: meeting.id, title: suggestion)
            }
        }
    }

    private func save() {
        let title = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        editing = false
        guard !title.isEmpty, title != meeting.title else { return }
        extras.onRenameMeeting(meeting.id, title)
    }
}

/// «Это «Синк»?» — небольшой вопрос под названием, без окна поверх: событие найдено только по времени,
/// а его уже записывали сегодня.
struct MeetingCalendarQuestion: View {
    @ObservedObject var extras: MeetingExtrasModel
    let meeting: String
    let title: String

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: "calendar").foregroundStyle(Palette.inkTertiary)
            Text(title.isEmpty ? L("Это встреча из календаря?", "Is this the calendar meeting?")
                               : L("Это «\(title)»?", "Is this “\(title)”?"))
                .font(TType.callout)
                .foregroundStyle(Palette.inkSecondary)
                .lineLimit(2)
            Button(L("Да", "Yes")) { extras.onAnswerCalendarSuggestion(meeting, true) }
                .buttonStyle(.mostik(.secondary, compact: true))
                .help(L("Взять название, участников и повестку из события", "Use the event’s title, attendees and agenda"))
            Button(L("Нет", "No")) { extras.onAnswerCalendarSuggestion(meeting, false) }
                .buttonStyle(.mostik(.quiet, compact: true))
        }
    }
}

/// «Выбрать событие…»: встречи календаря того же дня. Выбранное ставится как выбранное человеком.
struct MeetingEventPicker: View {
    @ObservedObject var extras: MeetingExtrasModel
    let meeting: AppModel.MeetingItem
    var onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            Text(L("Событие календаря для этой встречи", "Calendar event for this meeting"))
                .font(TType.headline)
                .foregroundStyle(Palette.ink)
            if let choices = extras.eventChoices[meeting.id] {
                if choices.isEmpty {
                    Text(L("В календаре нет встреч в этот день.", "No calendar meetings that day."))
                        .font(TType.callout)
                        .foregroundStyle(Palette.inkSecondary)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: DS.Space.xxs) {
                            ForEach(choices) { event in
                                Button {
                                    extras.onChooseCalendarEvent(meeting.id, event.id)
                                    onClose()
                                } label: {
                                    HStack(spacing: DS.Space.s) {
                                        Text(Fmt.time(event.start) + "–" + Fmt.time(event.end))
                                            .font(TType.figure(12, .regular))
                                            .foregroundStyle(Palette.inkSecondary)
                                        Text(event.title.isEmpty ? L("Без названия", "Untitled") : event.title)
                                            .font(TType.body)
                                            .foregroundStyle(Palette.ink)
                                            .lineLimit(1)
                                        Spacer(minLength: 0)
                                    }
                                    .frame(minHeight: 32)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(maxHeight: 320)
                }
            } else {
                IndeterminateBar()
            }
            HStack {
                Spacer()
                Button(L("Отмена", "Cancel"), action: onClose).buttonStyle(.mostik(.quiet, compact: true))
            }
        }
        .padding(DS.Space.l)
        .frame(width: 420)
        .onAppear {
            extras.eventChoices[meeting.id] = nil
            extras.onLoadEventChoices(meeting.id)
        }
    }
}
