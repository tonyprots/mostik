import SwiftUI
import MostikCore

/// Страница идущей записи: управление записью, заметка и всё, что Mostik успел поймать.
struct MeetingRecordingPage: View {
    @ObservedObject var model: AppModel
    @ObservedObject var extras: MeetingExtrasModel
    let meeting: AppModel.MeetingItem

    init(model: AppModel, meeting: AppModel.MeetingItem) {
        self.model = model
        self.extras = model.meetingExtras
        self.meeting = meeting
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                RecordingBar(model: model)
                RecordingFacts(model: model)
                // Дорожка молчит, имена не читаются: беда видна и здесь, а не только в строке меню.
                RecordingStatusRows(extras: extras)
            }
            RecordingNoteField(model: model, meeting: meeting)
            // Живая расшифровка (W10) — сразу под заметкой, не в конце страницы.
            MeetingLiveSlot(model: model, meeting: meeting)
            // Пункты повестки из события — пометки в одно нажатие (W2).
            if !extras.agenda.isEmpty { AgendaMarks(extras: extras) }
            if !model.meetingMarks.isEmpty {
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    GroupLabel(text: L("Заметки", "Notes"), trailing: "\(model.meetingMarks.count)")
                    // Новые сверху: только что записанная видна сразу под полем.
                    ForEach(model.meetingMarks.reversed()) { mark in
                        MarkLine(at: mark.at, text: mark.text)
                    }
                }
            }
            // Подсказка, кадры и вопросы по ходу записи (M9, W26, M19).
            MeetingAssistSlot(model: model, meeting: meeting)
        }
    }
}

/// Время, уровень звука, «Пауза» и «Завершить».
private struct RecordingBar: View {
    @ObservedObject var model: AppModel

    var body: some View {
        // В узком окне волна уступает место кнопкам.
        ViewThatFits(in: .horizontal) {
            row(wave: true)
            row(wave: false)
        }
        .padding(.leading, DS.Space.m)
        .padding(.trailing, DS.Space.s)
        .padding(.vertical, DS.Space.s)
        .background(Palette.recordSoft, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        .animation(Motion.spring, value: model.meetingPaused)
    }

    private func row(wave: Bool) -> some View {
        let paused = model.meetingPaused
        return HStack(spacing: DS.Space.s) {
            StatusDot(color: paused ? Palette.inkTertiary : Palette.record, size: 9,
                      label: paused ? L("Запись на паузе", "Recording is paused") : L("Идёт запись", "Recording"))
            ClockReader(model.clock) { clock in
                Text(Fmt.clock(clock.meetingElapsed))
                    .font(TType.figure(20, .semibold))
                    .foregroundStyle(Palette.ink)
            }
            if paused {
                Text(L("На паузе, звук не пишется", "Paused, nothing is captured"))
                    .font(TType.callout).foregroundStyle(Palette.inkSecondary).lineLimit(1)
            } else if wave {
                MeterReader(model.meter) { levels in
                    LevelWave(levels: Array(levels.suffix(24)), color: Palette.record, barWidth: 2.5, spacing: 2.5, height: 24)
                }
                .accessibilityHidden(true)
            }
            Spacer(minLength: DS.Space.s)
            ForEach(MeetingMenu.actions(model.meetingMenuState), id: \.self) { action in
                Button { perform(action) } label: {
                    Label(MeetingMenu.label(action), systemImage: symbol(action))
                }
                .buttonStyle(.mostik(action == .finish ? .primary : .secondary))
                .help(MeetingMenu.help(action))
                .disabled(model.meetingTransition != nil)
                .fixedSize()
            }
        }
    }

    private func symbol(_ action: MeetingMenu.Action) -> String {
        switch action {
        case .pause: "pause.fill"
        case .resume: "play.fill"
        case .finish: "stop.fill"
        }
    }

    private func perform(_ action: MeetingMenu.Action) {
        switch action {
        case .pause, .resume: model.onToggleMeetingPause()
        case .finish: model.onStopMeeting()
        }
    }
}

/// Одной строкой: что будет со звуком, снимаются ли слайды, идёт ли расшифровка. Выключенное включается тут же.
private struct RecordingFacts: View {
    @ObservedObject var model: AppModel
    @ObservedObject var assist: MeetingAssistModel
    @ObservedObject var live: MeetingLiveModel

    init(model: AppModel) {
        self.model = model
        assist = model.meetingAssist
        live = model.meetingLive
    }

    var body: some View {
        FlowLayout(spacing: DS.Space.m) {
            fact(sound)
                .help(L("Задаётся в Настройках → «Приватность и данные» → «Звук встреч».", "Set in Settings → Privacy & Data → Meeting audio."))
            if assist.framesState == .watching {
                fact(L("Слайды: снято \(assist.framesCount)", "Slides: \(assist.framesCount) captured"))
            } else if !assist.framesConsent && !live.textOnly {
                fact(L("Слайды не снимаются", "Slides are off"), turnOn: assist.onToggleFrames,
                     what: L("Снимать слайды этой встречи", "Capture slides of this meeting"))
            }
            if !model.settings.meetingLive.liveTranscript {
                fact(liveOff, turnOn: {
                    var s = model.settings
                    s.meetingLive.liveTranscript = true
                    model.onUpdateSettings(s)
                }, what: L("Показывать черновик текста по ходу этой и следующих встреч",
                           "Show a draft transcript during this and later meetings"))
            }
        }
        .padding(.horizontal, DS.Space.xxs)
    }

    /// Не выбирали сами — значит, её выключило умолчание для Mac с малой памятью: причина рядом.
    private var liveOff: String {
        if model.settings.meetingLive.liveTranscriptChoice == nil, let gb = MemoryProfile.lowGigabytes() {
            return L("Расшифровка по ходу выключена: на \(gb) ГБ памяти она тормозит звонок",
                     "Live transcript is off: with \(gb) GB of memory it slows the call down")
        }
        return L("Расшифровка по ходу выключена", "Live transcript is off")
    }

    private var sound: String {
        if live.textOnly { return L("Звук не сохранится, останется текст", "Audio isn’t kept, only the text") }
        if model.settings.trashAudioAfterSummary { return L("Звук уйдёт в Корзину после сводки", "Audio goes to the Trash after the summary") }
        return L("Звук сохраняется", "Audio is kept")
    }

    private func fact(_ text: String) -> some View {
        Text(text).font(TType.callout).foregroundStyle(Palette.inkSecondary).frame(minHeight: 22)
    }

    private func fact(_ text: String, turnOn: @escaping () -> Void, what: String) -> some View {
        HStack(spacing: 4) {
            Text(text + " ·").font(TType.callout).foregroundStyle(Palette.inkSecondary)
            Button(action: turnOn) {
                Text(L("Включить", "Turn on")).font(TType.calloutStrong).foregroundStyle(Palette.accent)
                    .frame(minHeight: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(what)
            .accessibilityLabel(what)
        }
    }
}

/// Поле заметки: всегда на месте, Enter сохраняет к той секунде, когда заметку начали писать.
/// Пустое занимает одну строку, с текстом растёт вместе с ним.
struct RecordingNoteField: View {
    @ObservedObject var model: AppModel
    let meeting: AppModel.MeetingItem
    @ObservedObject private var notebooks: MeetingNotebookModel
    @ObservedObject private var live: MeetingLiveModel
    @FocusState private var focused: Bool
    @State private var anchoring = false
    @Environment(\.mostikSnapshot) private var snapshot

    init(model: AppModel, meeting: AppModel.MeetingItem) {
        self.model = model
        self.meeting = meeting
        notebooks = model.meetingNotebooks
        live = model.meetingLive
    }

    private var draft: MeetingMarksFile.Note? { notebooks.books[meeting.folder]?.draft }

    private func setAnchor(_ seconds: Double) {
        notebooks.change(.init(at: seconds, text: draft?.text ?? ""), in: meeting.folder)
        anchoring = false
        focused = true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            VStack(alignment: .leading, spacing: DS.Space.xxs) {
                // Поле всегда одно и той же ширины, подсказка лежит поверх пустого: иначе с первой буквой пропал бы
                // фокус, а длинный текст переносился бы по прежней, узкой ширине.
                field
                    .frame(maxWidth: .infinity, minHeight: DS.hit, alignment: .leading)
                    .overlay(alignment: .trailing) { if !hasText { anchor } }
                if hasText {
                    HStack(spacing: DS.Space.s) {
                        Spacer(minLength: 0)
                        anchor
                        Button(L("Сохранить", "Save")) { notebooks.save(meeting, model: model) }
                            .buttonStyle(.mostik(.secondary, compact: true))
                    }
                    .frame(minHeight: DS.hit)
                }
            }
            .padding(.horizontal, DS.Space.m)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .background(Palette.sunken, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                .strokeBorder(focused ? Palette.accent : Palette.edgeStrong, lineWidth: focused ? 1.5 : 1))
            .contentShape(Rectangle())
            .onTapGesture { focused = true }
            if let message = notebooks.errors[meeting.folder] {
                Text(message).font(TType.callout).foregroundStyle(Palette.record)
            }
        }
        .task(id: meeting.folder) {
            guard !snapshot else { return }
            notebooks.open(meeting.folder)
            focused = true
        }
    }

    private var hasText: Bool { !(draft?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    @ViewBuilder private var field: some View {
        let placeholder = L("Напишите заметку…", "Write a note…")
        if snapshot {
            Text(draft?.text ?? placeholder).font(TType.reading).foregroundStyle(hasText ? Palette.ink : Palette.inkTertiary)
        } else {
            TextField(placeholder, text: Binding(
                get: { draft?.text ?? "" },
                set: { text in
                    notebooks.change(text.isEmpty ? nil : .init(at: draft?.at ?? model.clock.meetingElapsed, text: text), in: meeting.folder)
                }
            ), axis: .vertical)
            .textFieldStyle(.plain)
            .font(TType.reading)
            .foregroundStyle(Palette.ink)
            .lineLimit(1...9)
            .focused($focused)
            .onSubmit {
                notebooks.save(meeting, model: model)
                focused = true
            }
            .accessibilityLabel(L("Текст заметки", "Note text"))
            .help(L("Enter — сохранить, Option-Enter — новая строка.", "Return saves, Option-Return adds a line."))
        }
    }

    /// «Enter сохранит её к 12:34». Когда по ходу встречи уже есть строки, время можно сменить на одну из них.
    @ViewBuilder private var anchor: some View {
        let hint = ClockReader(model.clock) { clock in
            Text(L("Enter сохранит её к ", "Return saves it at ") + Fmt.clock(draft?.at ?? clock.meetingElapsed))
                .font(TType.figure(11, .regular))
                .foregroundStyle(Palette.inkSecondary)
        }
        if live.transcript.lines.isEmpty {
            hint
        } else {
            Button { anchoring = true } label: {
                HStack(spacing: 5) {
                    hint
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.inkSecondary)
                }
                .frame(minHeight: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L("Привязать к реплике", "Anchor to a turn"))
            .accessibilityLabel(L("Привязать к реплике", "Anchor to a turn"))
            .popover(isPresented: $anchoring, arrowEdge: .bottom) {
                ScrollView {
                    PopoverActionList(items: anchors)
                }
                .frame(width: 320)
                .frame(maxHeight: 300)
            }
        }
    }

    private var anchors: [PopoverAction] {
        [PopoverAction(id: "now", title: L("Сейчас", "Now"), symbol: "record.circle") { setAnchor(model.clock.meetingElapsed) }]
            + live.transcript.lines.suffix(40).reversed().map { line in
                PopoverAction(id: "\(line.id)", title: String(line.text.prefix(54)), hint: Fmt.clock(line.start), symbol: "pin") {
                    setAnchor(line.start)
                }
            }
    }
}
