import SwiftUI
import MostikCore

// Встречи этапа A: раздел записи в меню строки меню (M3), пометки по ходу (M1),
// предупреждение о согласии участников (M4).

// MARK: - Пометки в расшифровке

extension AppModel.TranscriptLine {
    /// Строка-пометка: движок пишет её в transcript.md как `> 📌 MM:SS — текст`;
    /// controller может передать её как реплику с говорящим «📌» или с этим текстом.
    public var isMark: Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        return speaker == "📌" || t.hasPrefix("📌") || t.hasPrefix("> 📌")
    }

    /// Текст пометки без `> 📌 MM:SS — `.
    public var markText: String {
        var t = text.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix(">") { t = String(t.dropFirst()).trimmingCharacters(in: .whitespaces) }
        if t.hasPrefix("📌") { t = String(t.dropFirst()).trimmingCharacters(in: .whitespaces) }
        if let range = t.range(of: #"^\d{1,2}:\d{2}(:\d{2})?\s*[—–-]\s*"#, options: .regularExpression) {
            t.removeSubrange(range)
        }
        return t
    }
}

enum ConsentCopy {
    static var title: String { L("Перед записью встречи", "Before you record a meeting") }
    static var body: String {
        L("Mostik запишет звук системы и микрофон и расшифрует запись на этом Mac. Предупредите участников, что встреча записывается, и получите их согласие: за это отвечаете вы.",
          "Mostik records system audio and your mic and transcribes them on this Mac. Tell everyone the meeting is being recorded and get their consent: that part is on you.")
    }
    static var short: String {
        L("Записываете встречу — предупредите участников и получите их согласие.",
          "Recording a meeting? Tell the participants and get their consent.")
    }
}

// MARK: - Запись встречи в меню строки меню (M3)

/// Раздел «Запись встречи · 12:34» сверху меню строки меню (решение автора): окошка внизу
/// экрана больше нет, всё его содержимое здесь — состояние и волна, последние пометки и поле пометки,
/// слайды звонка (если включены в Настройках), пауза и главная кнопка «Завершить». Логика — `MeetingMenu`.
struct MenuMeetingSection: View {
    @ObservedObject var model: AppModel
    @ObservedObject var assist: MeetingAssistModel
    @ObservedObject var extras: MeetingExtrasModel

    init(model: AppModel) {
        self.model = model
        assist = model.meetingAssist
        extras = model.meetingExtras
    }

    var body: some View {
        let state = model.meetingMenuState
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            header(state)
            marks
            if let meeting = model.meetings.first(where: { $0.state == .recording }) {
                MeetingMarkField(model: model, meeting: meeting)
            }
            // «Только текст» здесь не показываем (D4): он задаётся в Настройках, где объяснён.
            // Слайды звонка — на эту запись, включаются и выключаются посреди встречи.
            Toggle(isOn: Binding(get: { assist.framesConsent }, set: { _ in assist.onToggleFrames() })) {
                toggleLabel(MeetingMenu.framesTitle(on: assist.framesConsent, count: assist.framesCount))
            }
            .toggleStyle(MostikToggleStyle())
            // Что с кадрами: без строки здесь тумблер «ничего не делал» — нет окна звонка или разрешения
            // было видно только в главном окне (2026-10-21).
            if assist.framesConsent { FramesStatusRow(assist: assist) }
            RecordingStatusRows(extras: extras)
            MenuLivePauseRow(model: model)  // GAP-5: расшифровка по ходу на паузе
            // Кому доступна запись — переключается посреди встречи, как в «…» у встречи в главном окне.
            if let live = model.meetings.first(where: { $0.state == .recording }) {
                Toggle(isOn: Binding(get: { extras.sensitive.contains(live.id) },
                                     set: { extras.onSetSensitive(live.id, $0) })) {
                    toggleLabel(L("Только на этом Mac — без Claude, агентов и скриптов",
                                  "This Mac only — no Claude, agents or scripts"))
                }
                .toggleStyle(MostikToggleStyle())
            }
            buttons(state)
        }
        .padding(DS.Space.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.recordSoft, in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
        .animation(Motion.spring, value: model.meetingPaused)
    }

    // «● Запись встречи · 12:34» и волна: время перерисовывается раз в секунду только у подписи.
    private func header(_ state: MeetingMenu.State) -> some View {
        let paused = state == .paused
        return HStack(spacing: DS.Space.xs) {
            Circle()
                .fill(paused ? Palette.inkTertiary : Palette.record)
                .frame(width: 8, height: 8)
            ClockReader(model.clock) { clock in
                Text(MeetingMenu.title(state, elapsed: clock.meetingElapsed) ?? "")
                    .font(TType.bodyStrong)
                    .monospacedDigit()
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
            }
            Spacer(minLength: DS.Space.xs)
            MeterReader(model.meter) { levels in
                LevelWave(levels: paused ? Array(repeating: 0, count: 14) : Array(levels.suffix(14)),
                          color: Palette.record, barWidth: 2, spacing: 2, height: 16)
            }
                .frame(width: 54)
                .opacity(paused ? 0.3 : 0.85)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var marks: some View {
        let recent = MeetingMenu.recentMarks(model.meetingMarks)
        if !recent.isEmpty {
            VStack(alignment: .leading, spacing: DS.Space.xxs) {
                ForEach(recent) { mark in
                    HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
                        Text(Fmt.clock(mark.at))
                            .font(TType.figure(11, .regular))
                            .foregroundStyle(Palette.inkSecondary)
                            .frame(width: 38, alignment: .leading)
                        Text(mark.text)
                            .font(TType.callout)
                            .foregroundStyle(Palette.ink)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
            }
        }
    }

    private func toggleLabel(_ title: String) -> some View {
        Text(title)
            .font(TType.callout)
            .foregroundStyle(Palette.ink)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func buttons(_ state: MeetingMenu.State) -> some View {
        HStack(spacing: DS.Space.xs) {
            ForEach(MeetingMenu.actions(state), id: \.self) { action in
                Button { perform(action) } label: {
                    Label(MeetingMenu.label(action), systemImage: symbol(action))
                        .frame(maxWidth: action == .finish ? .infinity : nil)
                }
                .buttonStyle(.mostik(action == .finish ? .primary : .secondary, compact: true))
                .help(MeetingMenu.help(action))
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
        // Тот же путь, что прежняя «Остановить запись встречи»: меню закрывается, встреча сохраняется.
        case .finish:
            MenuWindow.close()
            model.onStopMeeting()
        }
    }
}

// MARK: - Звук дорожек и источник имён (REC-3, VKS-5)

/// Строки под тумблерами плашки записи: предупреждение о дорожке, пока оно висит, и откуда сейчас имена
/// говорящих. Одна строка на пункт, мелким кеглем — плашка остаётся компактной.
struct RecordingStatusRows: View {
    @ObservedObject var extras: MeetingExtrasModel

    var body: some View {
        ForEach(MeetingWatchdog.Track.allCases.filter { extras.trackAlerts[$0] != nil }, id: \.self) { track in
            if let alert = extras.trackAlerts[track] {
                row(symbol: track == .mic ? "mic.slash" : "speaker.slash", text: MeetingLevelText.title(alert),
                    tint: Palette.record, help: MeetingLevelText.detail(alert))
            }
        }
        if let line = extras.nameStatus {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
                Image(systemName: line.action ? "person.crop.circle.badge.questionmark" : "person.crop.circle.badge.checkmark")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.inkTertiary)
                    .accessibilityHidden(true)
                // Кнопка — под текстом: в ряд с ним в ширине меню текст ломался на пять строк.
                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                    Text(line.text)
                        .font(TType.callout)
                        .foregroundStyle(line.action ? Palette.ink : Palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if line.opensScreenSettings {
                        Button(L("Открыть «Запись экрана»…", "Open Screen Recording…")) { extras.onOpenScreenSettings() }
                            .buttonStyle(.mostik(.secondary, compact: true))
                    }
                }
                Spacer(minLength: 0)
            }
        }
    }

    private func row(symbol: String, text: String, tint: Color, help: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text).font(TType.callout).foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .help(help)
        .accessibilityElement(children: .combine)
        .accessibilityHint(help)
    }
}

// MARK: - Поле пометки в окне встречи

@MainActor
final class MeetingNotebookModel: ObservableObject {
    @Published private(set) var books: [URL: MeetingMarksFile.Notebook] = [:]
    @Published private(set) var errors: [URL: String] = [:]

    func open(_ folder: URL) {
        guard books[folder] == nil else { return }
        do {
            books[folder] = try MeetingMarksFile.notebook(in: folder)
            errors[folder] = nil
        } catch { failed(folder) }
    }

    func change(_ draft: MeetingMarksFile.Note?, in folder: URL) {
        open(folder)
        guard books[folder] != nil else { return }
        // Даже при полном диске оставляем введённый текст на экране для копирования / повтора.
        books[folder]?.draft = draft
        do {
            try MeetingMarksFile.updateDraft(draft, in: folder)
            errors[folder] = nil
        } catch { failed(folder) }
    }

    func save(_ meeting: AppModel.MeetingItem, model: AppModel) {
        let folder = meeting.folder
        guard let draft = books[folder]?.draft, !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              model.meetings.contains(where: { $0.id == meeting.id }) else { return }
        let recording = model.meetings.contains { $0.id == meeting.id && $0.state == .recording }
        do {
            try MeetingMarksFile.submit(draft, recording: recording, in: folder)
            books[folder]?.draft = nil
            let note = MeetingMarksFile.Note(at: draft.at, text: draft.text.trimmingCharacters(in: .whitespacesAndNewlines))
            if recording {
                model.meetingMarks.append(AppModel.MeetingMark(at: note.at, text: note.text))
            } else {
                books[folder]?.personalNotes.append(note)
                var info = model.meetingAI.inputs[meeting.id] ?? .init(notesChars: 0, images: [])
                info.notesChars += note.text.count
                model.meetingAI.inputs[meeting.id] = info
            }
            errors[folder] = nil
        } catch { failed(folder) }
    }

    private func failed(_ folder: URL) {
        errors[folder] = L("Не удалось прочитать или сохранить заметку. Проверьте доступ к папке встречи и место на диске.",
                           "Could not read or save the note. Check the meeting folder and available disk space.")
    }
}

struct MeetingMarkField: View {
    @ObservedObject var model: AppModel
    let meeting: AppModel.MeetingItem
    @ObservedObject private var notebooks: MeetingNotebookModel
    @ObservedObject private var live: MeetingLiveModel
    @Environment(\.mostikSnapshot) private var snapshot

    /// Список прежних заметок над полем; в окошке «Заметка» у проигрывателя его нет — он на странице.
    private let listed: Bool
    /// Место в записи, к которому привязать новую заметку: где стоял проигрыватель.
    private let start: Double?

    init(model: AppModel, meeting: AppModel.MeetingItem, listed: Bool = true, start: Double? = nil) {
        self.model = model
        self.meeting = meeting
        self.listed = listed
        self.start = start
        notebooks = model.meetingNotebooks
        live = model.meetingLive
    }

    private var draft: MeetingMarksFile.Note? { notebooks.books[meeting.folder]?.draft }
    private var at: Double { draft?.at ?? start ?? (meeting.state == .recording ? model.clock.meetingElapsed : meeting.duration) }

    /// Реплика, к которой можно привязать заметку: строка черновика или готовой расшифровки.
    private struct AnchorLine: Identifiable {
        let id: String
        let start: Double
        let text: String
    }

    private var anchorLines: [AnchorLine] {
        if meeting.state == .recording {
            return live.transcript.lines.reversed().map { AnchorLine(id: "\($0.id)", start: $0.start, text: $0.text) }
        }
        return (model.meetingTranscripts[meeting.id] ?? []).filter { !$0.isMark }.reversed()
            .map { AnchorLine(id: "\($0.id)", start: $0.start, text: $0.text) }
    }

    private func setAnchor(_ seconds: Double) {
        notebooks.change(.init(at: seconds, text: draft?.text ?? ""), in: meeting.folder)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            if listed && meeting.state != .recording {
                GroupLabel(text: L("Мои заметки", "My notes"))
                let notes = notebooks.books[meeting.folder]?.personalNotes ?? []
                ForEach(notes.indices, id: \.self) { i in MarkLine(at: notes[i].at, text: notes[i].text) }
            }
            if snapshot {
                Text(L("Заметка к ", "Note at ") + Fmt.clock(at)).foregroundStyle(Palette.inkTertiary)
            } else {
                TextField(L("Заметка к встрече", "Meeting note"), text: Binding(
                    get: { draft?.text ?? "" },
                    set: { text in notebooks.change(text.isEmpty ? nil : .init(at: at, text: text), in: meeting.folder) }
                ), axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(1...7)
                .accessibilityLabel(L("Текст заметки", "Note text"))
                .onSubmit { notebooks.save(meeting, model: model) }
                .help(L("Enter — сохранить, Option-Enter — новая строка.", "Return saves, Option-Return adds a line."))
                HStack {
                    if listed {
                        // Реплик бывают сотни: список прокручивается, а не уходит за экран.
                        let lines = anchorLines
                        ActionList(help: L("Привязать к реплике", "Anchor to a turn")) {
                            MoreItem(meeting.state == .recording ? L("Сейчас", "Now") : L("Конец встречи", "End of meeting")) {
                                setAnchor(meeting.state == .recording ? model.clock.meetingElapsed : meeting.duration)
                            }
                            if !lines.isEmpty {
                                ScrollView {
                                    LazyVStack(alignment: .leading, spacing: 2) {
                                        ForEach(lines) { line in
                                            MoreItem(Fmt.clock(line.start) + " · " + String(line.text.prefix(54))) { setAnchor(line.start) }
                                        }
                                    }
                                }
                                .frame(width: 400, height: min(CGFloat(lines.count), 8.5) * (DS.hit + 2))
                            }
                        } label: { _ in
                            HStack(spacing: 5) {
                                Image(systemName: "pin")
                                Text(Fmt.clock(at)).monospacedDigit()
                                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                            }
                            .font(TType.callout)
                            .foregroundStyle(Palette.inkSecondary)
                            .frame(minHeight: DS.hit)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    } else {
                        // Из проигрывателя заметка встаёт на текущее место записи, выбирать нечего.
                        Label(Fmt.clock(at), systemImage: "pin")
                            .font(TType.callout.monospacedDigit())
                            .foregroundStyle(Palette.inkSecondary)
                            .accessibilityLabel(L("Место в записи: ", "Point in the recording: ") + Fmt.clock(at))
                    }
                    Spacer()
                    Button(L("Сохранить", "Save")) { notebooks.save(meeting, model: model) }
                        .buttonStyle(.mostik(.secondary, compact: true))
                        .disabled((draft?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            if let message = notebooks.errors[meeting.folder] {
                Text(message).font(TType.callout).foregroundStyle(Palette.record)
            }
        }
        .task(id: meeting.folder) { if !snapshot { notebooks.open(meeting.folder) } }
    }
}

/// «Заметка» у проигрывателя: окошко с полем, заметка встаёт на то место записи, где стоит проигрыватель.
/// Недописанная остаётся черновиком: булавка закрашена, пока её не сохранили.
struct MeetingNoteButton: View {
    @ObservedObject var model: AppModel
    let meeting: AppModel.MeetingItem
    @ObservedObject private var notebooks: MeetingNotebookModel
    @State private var writing = false
    @State private var start: Double?

    init(model: AppModel, meeting: AppModel.MeetingItem) {
        self.model = model
        self.meeting = meeting
        notebooks = model.meetingNotebooks
    }

    private var drafted: Bool {
        !(notebooks.books[meeting.folder]?.draft?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        Button {
            let live = model.meetingLive
            // Ноль — это начало записи, а не «места нет»: иначе заметка встала бы в конец встречи.
            start = live.player?.meeting == meeting.id ? live.playerClock.position : 0
            writing = true
        } label: {
            Label(L("Заметка", "Note"), systemImage: drafted ? "pin.fill" : "pin")
        }
        .buttonStyle(.mostik(.secondary, compact: true))
        .help(L("Написать заметку к этому месту записи", "Write a note at this point of the recording"))
        .popover(isPresented: $writing, arrowEdge: .top) {
            MeetingMarkField(model: model, meeting: meeting, listed: false, start: start)
                .padding(DS.Space.m)
                .frame(width: 340)
        }
        .onChange(of: notebooks.books[meeting.folder]?.personalNotes.count) { old, new in
            if let old, let new, new > old { writing = false }
        }
    }
}

/// Пометка в списке: время акцентом, булавка, текст полужирным — веха среди реплик
/// без подложки (П9-B: без карточек внутри раздела).
struct MarkLine: View {
    let at: TimeInterval
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            // Один акцент на строку (R3a): булавка акцентом, таймкод — вторичным, как в расшифровке.
            Text(Fmt.clock(at))
                .font(TType.figure(12, .regular))
                .foregroundStyle(Palette.inkSecondary)
                .frame(width: 40, alignment: .trailing)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "pin.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Palette.accent)
                Text(text)
                    .font(TType.bodyStrong)
                    .foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .padding(.trailing, DS.Space.s)
    }
}

// MARK: - Согласие участников (M4)

/// Лист-предупреждение перед первой записью встречи.
/// «Понятно, записывать» → `onAcknowledgeConsent`, «Отмена» снимает флаг.
public struct MeetingConsentSheet: View {
    @ObservedObject var model: AppModel

    public init(model: AppModel) { self.model = model }

    public var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack(alignment: .center, spacing: DS.Space.s) {
                ZStack {
                    Circle().strokeBorder(Palette.record.opacity(0.35), lineWidth: 1.5)
                    Circle().fill(Palette.record).frame(width: 8, height: 8)
                }
                .frame(width: 20, height: 20)
                Text(ConsentCopy.title).font(TType.headline).foregroundStyle(Palette.ink)
            }
            Text(ConsentCopy.body)
                .font(TType.body)
                .lineSpacing(3)
                .foregroundStyle(Palette.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(L("Больше не спросим. Напоминаний во время записи не будет.",
                   "We won’t ask again, and there are no reminders during recording."))
                .font(TType.callout)
                .foregroundStyle(Palette.inkTertiary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: DS.Space.xs) {
                // Текст предупреждения для чата встречи (W19).
                CopyWarningButton(model: model)
                Spacer()
                Button(L("Отмена", "Cancel")) { model.meetingConsentPending = false }
                    .buttonStyle(.mostik(.quiet))
                    .keyboardShortcut(.cancelAction)
                Button(L("Понятно, записывать", "Got it, record")) { model.onAcknowledgeConsent() }
                    .buttonStyle(.mostikPrimary)
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, DS.Space.xxs)
        }
        .padding(DS.Space.l)
        .frame(width: 440)
        // Направленная тень только у подложки, от одного источника сверху:
        // у текста и кнопок внутри своей тени нет.
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.card + 4, style: .continuous)
                .fill(Palette.surface)
                .shadow(color: .black.opacity(0.14), radius: 10, y: 6)
        )
        .overlay(RoundedRectangle(cornerRadius: DS.Radius.card + 4, style: .continuous).strokeBorder(Palette.edgeStrong))
    }
}
