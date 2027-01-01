import SwiftUI
import MostikCore
import UniformTypeIdentifiers

/// Вкладка «Встречи»: большая кнопка записи, список встреч, расшифровка по голосам.
struct MeetingsTab: View {
    @ObservedObject var model: AppModel
    @State private var selectedID: String?
    /// Над колонкой встреч держат файлы — подсветить место, куда их отпустить.
    @State private var dropTargeted = false
    @Environment(\.mostikSnapshot) private var snapshot

    init(model: AppModel, initial: String?) {
        self.model = model
        _selectedID = State(initialValue: initial ?? model.meetings.first?.id)
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                // Левая колонка: кнопка записи и одна строка пояснения с согласием (D1–D2).
                RecordPanel(model: model)
                    .padding(.horizontal, DS.Space.m)
                    .padding(.top, DS.Space.m)
                    .padding(.bottom, DS.Space.xxs)
                // Готовая запись с диска: диктофон, звонок, голосовое (импорт).
                MeetingImportRow(model: model)
                    .padding(.horizontal, DS.Space.m)
                    .padding(.bottom, DS.Space.s)
                // Ближайшая встреча календаря: ссылка, повестка, заметка до встречи (M13, W2).
                UpcomingSlot(model: model, extras: model.meetingExtras)
                // Вопрос по всему архиву и лента предложений (решения Антона 2026-12-21).
                VStack(spacing: DS.Space.xs) {
                    AskField(model: model, scope: .archive)
                    ProposalsStrip(model: model)
                }
                .padding(.horizontal, DS.Space.m)
                .padding(.bottom, DS.Space.xs)
                MostikScroll {
                    // Ленивый список (шаг 2, п. 9): за год встреч строки строятся только видимые.
                    LazyVStack(alignment: .leading, spacing: 2) {
                        GroupLabel(text: L("Встречи", "Meetings"), trailing: "\(model.meetings.count)")
                            .padding(.horizontal, DS.Space.s)
                            .padding(.top, DS.Space.xs)
                            .padding(.bottom, DS.Space.xxs)
                        if model.meetings.isEmpty {
                            Text(L("Записей пока нет. Mostik предложит запись сам, когда микрофон займёт Телемост, Zoom или Meet.",
                                   "No recordings yet. Mostik offers to record when Zoom, Meet or Teams takes the mic."))
                                .font(TType.callout)
                                .foregroundStyle(Palette.inkSecondary)
                                .padding(DS.Space.s)
                        }
                        ForEach(model.meetings) { meeting in
                            Button {
                                model.meetingFocus = nil
                                selectedID = meeting.id
                            } label: { MeetingRow(meeting: meeting) }
                                .buttonStyle(RowButtonStyle(selected: meeting.id == selectedID))
                        }
                    }
                    .padding(.horizontal, DS.Space.xs)
                    .padding(.bottom, DS.Space.m)
                }
            }
            .frame(width: 380)
            // Файлы можно бросить на колонку встреч — тот же импорт, что «Открыть запись…».
            // В снимке приёмника нет: ImageRenderer не рисует его и закрывает колонку заглушкой.
            .modifier(MeetingImportDropTarget(enabled: !snapshot, targeted: $dropTargeted) { urls in
                model.onImportMeetingFiles(urls)
            })
            .overlay {
                if dropTargeted {
                    RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous)
                        .strokeBorder(Palette.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        .background(Palette.accentSoft.opacity(0.5),
                                    in: RoundedRectangle(cornerRadius: DS.Radius.card, style: .continuous))
                        .overlay(Text(L("Отпустите — Mostik расшифрует запись", "Drop to transcribe the recording"))
                            .font(TType.bodyStrong).foregroundStyle(Palette.ink))
                        .padding(DS.Space.xs)
                        .allowsHitTesting(false)
                }
            }
            Rectangle().fill(Palette.edge).frame(width: 1)
            Group {
                if let meeting = model.meetings.first(where: { $0.id == selectedID }) {
                    MeetingDetail(model: model, meeting: meeting)
                } else {
                    Text(L("Выберите запись слева", "Select a recording"))
                        .font(TType.body)
                        .foregroundStyle(Palette.inkSecondary)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Palette.surface)
        }
        // Встречу открыли извне (меню «За сутки», архив, подсказка встречи), а вкладка уже на экране.
        .onChange(of: model.meetingFocus) { _, focus in
            if let focus { selectedID = focus.meeting }
        }
        // Выбранную встречу удалили — показать соседнюю.
        .onChange(of: model.meetings.map(\.id)) { _, ids in
            if let id = selectedID, !ids.contains(id) { selectedID = ids.first }
        }
        // Лист согласия ИИ встреч (M5–M7) поверх вкладки.
        .overlay { MeetingAIConsentOverlay(model: model) }
    }
}

/// Запись встречи (отзыв автора, D1–D2): одна строка-кнопка «● Записать встречу», под ней —
/// одна строка пояснения с согласием. Идёт запись — та же кнопка становится «■ Остановить» с таймером.
/// Красный — только у знака записи.
struct RecordPanel: View {
    @State private var choosingTerms = false
    @State private var heardTerm = ""
    @State private var writtenTerm = ""
    @ObservedObject var model: AppModel
    @ObservedObject var assist: MeetingAssistModel

    init(model: AppModel) {
        self.model = model
        self.assist = model.meetingAssist
    }

    var body: some View {
        let recording = model.isMeetingRecording
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            HStack(spacing: DS.Space.xs) {
                Button {
                    recording ? model.onStopMeeting() : model.onStartMeeting()
                } label: {
                    RecordButtonLabel(model: model, recording: recording)
                }
                .buttonStyle(RecordButtonStyle(recording: recording))
                .disabled(model.meetingTransition != nil)
                .help(recording ? L("Остановить запись и расшифровать", "Stop recording and transcribe")
                                : L("Начать запись встречи", "Start recording the meeting"))
                if !recording {
                    Button(L("Встреча в комнате", "In-person meeting"), action: model.onStartRoomMeeting)
                        .buttonStyle(.mostik(.quiet, compact: true))
                        .disabled(model.meetingTransition != nil)
                        .help(L("Записать участников через один микрофон и разделить их по голосам",
                                "Record everyone through one microphone and distinguish their voices"))
                }
            }
            if let error = model.meetingRecordingError {
                Text(error).font(TType.callout).foregroundStyle(Palette.record)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !recording {
                // Согласие (W19, R3a) — частью пояснения, без значка: Mostik участникам ничего не показывает,
                // поэтому строка честно говорит, что подтверждает нажатие.
                Text(note)
                    .font(TType.callout)
                    .lineSpacing(2)
                    .foregroundStyle(Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, DS.Space.xxs)
            }
            if !recording {
                Button {
                    choosingTerms = true
                } label: {
                    Label(model.nextMeetingSpellings.isEmpty ? L("Термины встречи", "Meeting terms")
                          : L("Термины встречи", "Meeting terms") + " · " + String(model.nextMeetingSpellings.count),
                          systemImage: "text.book.closed")
                }
                .buttonStyle(.mostik(.quiet, compact: true))
                .popover(isPresented: $choosingTerms) { termEditor }
            }
        }
    }

    private var termEditor: some View {
        let heard = heardTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        let written = writtenTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: DS.Space.s) {
            Text(L("Для следующей встречи", "For the next meeting")).font(TType.headline)
            MostikTextField(placeholder: L("Как слышится", "Heard as"), text: $heardTerm)
            MostikTextField(placeholder: L("Как пишется", "Spelling"), text: $writtenTerm)
            if !written.isEmpty {
                let matches = model.visibleTerms.lazy.map(\.term).filter {
                    $0.localizedCaseInsensitiveContains(written) && $0 != written
                }.prefix(4)
                ForEach(Array(matches), id: \.self) { term in
                    Button(term) { writtenTerm = term }.buttonStyle(.mostikQuiet)
                }
            }
            Button(L("Закрепить написание", "Pin spelling")) {
                model.nextMeetingSpellings[heard] = written
                heardTerm = ""; writtenTerm = ""
            }
            .disabled(heard.isEmpty || written.isEmpty || heard.count > 120 || written.count > 120)
            if !model.nextMeetingSpellings.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: DS.Space.xs) {
                        ForEach(model.nextMeetingSpellings.keys.sorted(), id: \.self) { key in
                            HStack {
                                Text(key + " → " + (model.nextMeetingSpellings[key] ?? ""))
                                Spacer()
                                Button { model.nextMeetingSpellings.removeValue(forKey: key) } label: {
                                    Image(systemName: "minus.circle")
                                }.accessibilityLabel(L("Убрать", "Remove") + " " + key)
                            }
                        }
                    }
                }.frame(maxHeight: 140)
            }
        }.padding(DS.Space.m).frame(width: 310)
    }

    private var note: String {
        let base = L("Для звонка Mostik запишет микрофон и звук системы, для встречи в комнате — только микрофон. Начиная запись, вы подтверждаете, что участники о ней знают.",
                     "Calls use your mic and system audio. In-person meetings use just the mic. By starting, you confirm everyone knows they’re being recorded.")
        // «Только текст» задаётся в Настройках (D4); здесь — только состояние, без переключателя.
        guard model.settings.meetingLive.textOnlyDefault else { return base }
        return base + " " + L("Звук не сохранится, останется текст.", "Audio isn’t kept, only the text.")
    }
}

/// «Открыть запись…» под кнопкой записи: импорт готового файла; под ней — итог последнего импорта.
struct MeetingImportRow: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xxs) {
            Button { model.onPickMeetingFiles() } label: {
                Label(L("Открыть запись…", "Open recording…"), systemImage: "square.and.arrow.down")
            }
            .buttonStyle(.mostik(.quiet, compact: true))
            .help(L("Аудио или видео с диска: диктофон, запись звонка, голосовое. Файлы можно и перетащить в список встреч.",
                    "Audio or video from disk: a voice memo, a call recording. You can also drop files onto the meetings list."))
            if let note = model.meetingImportNote {
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
                    Text(note)
                        .font(TType.callout)
                        .foregroundStyle(Palette.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button { model.meetingImportNote = nil } label: {
                        Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                            .frame(width: 24, height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Palette.inkTertiary)
                    .help(L("Скрыть", "Dismiss"))
                    .accessibilityLabel(L("Скрыть", "Dismiss"))
                }
                .padding(.horizontal, DS.Space.xxs)
            }
        }
    }
}

/// Приём файлов, брошенных на колонку встреч.
private struct MeetingImportDropTarget: ViewModifier {
    let enabled: Bool
    @Binding var targeted: Bool
    let open: @MainActor ([URL]) -> Void

    func body(content: Content) -> some View {
        if enabled {
            content.onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
                MeetingImportDrop.load(providers, open)
                return !providers.isEmpty
            }
        } else {
            content
        }
    }
}

/// Файлы из перетаскивания: адреса приходят из `NSItemProvider` по одному, собираем все и отдаём разом.
enum MeetingImportDrop {
    static func load(_ providers: [NSItemProvider], _ done: @escaping @MainActor ([URL]) -> Void) {
        let group = DispatchGroup()
        let lock = NSLock()
        var urls: [URL] = []
        for provider in providers where provider.canLoadObject(ofClass: URL.self) {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url, url.isFileURL { lock.withLock { urls.append(url) } }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let found = lock.withLock { urls }
            MainActor.assumeIsolated { if !found.isEmpty { done(found) } }
        }
    }
}

/// Содержимое кнопки записи: знак, подпись, справа таймер идущей записи.
private struct RecordButtonLabel: View {
    @ObservedObject var model: AppModel
    let recording: Bool

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Group {
                if recording {
                    RoundedRectangle(cornerRadius: 2, style: .continuous).fill(Palette.record)
                } else {
                    Circle().fill(Palette.record)
                }
            }
            .frame(width: 10, height: 10)
            Text(model.meetingTransition?.title ?? (recording ? L("Остановить", "Stop") : L("Записать встречу", "Record meeting")))
                .font(TType.bodyStrong)
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
            Spacer(minLength: DS.Space.xs)
            if recording {
                ClockReader(model.clock) { clock in
                    Text(Fmt.clock(clock.meetingElapsed))
                        .font(TType.figure(13, .medium))
                        .monospacedDigit()
                        .foregroundStyle(Palette.inkSecondary)
                }
            }
        }
        .padding(.horizontal, DS.Space.s)
        .frame(maxWidth: .infinity, minHeight: 36)
        .contentShape(Rectangle())
    }
}

/// Кнопка записи: светлая плашка с тонкой рамкой; идёт запись — тон записи вместо рамки.
private struct RecordButtonStyle: ButtonStyle {
    let recording: Bool

    func makeBody(configuration: Configuration) -> some View {
        Inner(configuration: configuration, recording: recording)
    }

    private struct Inner: View {
        let configuration: Configuration
        let recording: Bool
        @State private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous)
            configuration.label
                .background(recording ? Palette.recordSoft : (hovering ? Palette.sunken : Palette.surface), in: shape)
                .overlay(shape.strokeBorder(recording ? Palette.record.opacity(0.25) : Palette.edgeStrong, lineWidth: 1))
                .scaleEffect(configuration.isPressed ? 0.98 : 1)
                .animation(Motion.quick, value: configuration.isPressed)
                .onHover { hovering = $0 }
        }
    }
}

/// Нажатие без подсветки: только сжатие 0.96.
struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(Motion.quick, value: configuration.isPressed)
    }
}

struct MeetingRow: View {
    let meeting: AppModel.MeetingItem

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
                Text(meeting.title)
                    .font(TType.bodyStrong)
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                // Идущая расшифровка — полоса с долей рядом с названием, без строки статуса.
                if case .processing = meeting.state, let share = meeting.progress {
                    Spacer(minLength: DS.Space.xs)
                    ProgressBar(value: share).frame(width: 56)
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                    Text(MeetingProgressText.percent(share))
                        .font(TType.figure(11, .medium))
                        .foregroundStyle(Palette.inkSecondary)
                }
            }
            Text(meta)
                .font(TType.figure(11, .regular))
                .foregroundStyle(Palette.inkSecondary)
                .lineLimit(1)
            if !(meeting.progress != nil && meeting.state.isProcessing) {
                MeetingStateLine(state: meeting.state, cancelled: meeting.transcriptionCancelled)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, DS.Space.s)
        .padding(.vertical, 10)
    }

    private var meta: String {
        var parts = [Fmt.dayAndTime(meeting.startedAt), Fmt.duration(meeting.duration)]
        if meeting.speakers > 0 { parts.append(Fmt.speakers(meeting.speakers)) }
        return parts.joined(separator: "  ·  ")
    }
}

struct MeetingStateLine: View {
    let state: AppModel.MeetingState
    var cancelled = false

    var body: some View {
        switch state {
        case .recording:
            // Красная только точка, подпись — вторичным цветом.
            label(L("Идёт запись", "Recording"), Palette.inkSecondary, dot: true, dotColor: Palette.record)
        case let .processing(stage):
            label(stage.isEmpty ? L("Обработка…", "Processing…") : stage + "…", Palette.accent, dot: false)
        case .done:
            EmptyView()
        case let .failed(why):
            // Отменённая расшифровка — решение человека, не сбой: без красного (решение 6).
            if cancelled {
                label(why, Palette.inkSecondary, dot: false, symbol: "xmark.circle")
            } else {
                label(why, Palette.record, dot: false, symbol: "exclamationmark.circle")
            }
        }
    }

    private func label(_ text: String, _ color: Color, dot: Bool, dotColor: Color? = nil, symbol: String? = nil) -> some View {
        HStack(spacing: 6) {
            if dot { StatusDot(color: dotColor ?? color) }
            if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .medium)) }
            Text(text).font(TType.captionStrong).lineLimit(1)
        }
        .foregroundStyle(color)
        .padding(.top, 2)
    }
}

struct MeetingDetail: View {
    @ObservedObject var model: AppModel
    @ObservedObject var ai: MeetingAIModel
    let meeting: AppModel.MeetingItem
    @Environment(\.mostikSnapshot) private var snapshot
    /// Выбор фрагмента (W9): первая и последняя нажатые реплики.
    @State private var clip: ClipSelection?

    init(model: AppModel, meeting: AppModel.MeetingItem) {
        self.model = model
        self.ai = model.meetingAI
        self.meeting = meeting
    }

    private var lines: [AppModel.TranscriptLine] { model.meetingTranscripts[meeting.id] ?? [] }

    /// Готовая встреча с расшифровкой. Со сводкой у неё два раздела, «Итог» и «Расшифровка»;
    /// без сводки — плашка с причиной и сразу расшифровка.
    private var sectioned: Bool { meeting.state == .done && !lines.isEmpty }

    /// Выбранный раздел; ссылка на реплику без выбора открывает расшифровку.
    private var section: Binding<MeetingSection> {
        Binding(get: { ai.section[meeting.id] ?? (focusLine != nil ? .transcript : .summary) },
                set: { ai.section[meeting.id] = $0 })
    }

    var body: some View {
        ScrollViewReader { proxy in
            MostikScroll {
                // Внешний стек обычный: ленивый внутри ленивого теряет строки расшифровки.
                // Ленивая сама расшифровка (шаг 2, п. 9) — сотни реплик, строятся только видимые.
                VStack(alignment: .leading, spacing: DS.Space.l) {
                    header
                    if sectioned {
                        // «Продолжить запись», если встреча не закончилась (W16).
                        MeetingLiveSlot(model: model, meeting: meeting)
                        if ai.hasSummary(meeting.id) {
                            sectionBar
                            sectionContent
                        } else {
                            MeetingAISection(model: model, meeting: meeting)
                            MeetingNotesBlock(notebooks: model.meetingNotebooks, folder: meeting.folder, count: 0) { EmptyView() }
                            MeetingAssistSlot(model: model, meeting: meeting)
                            askRow { MeetingBlockTitle(L("Расшифровка", "Transcript")) }
                            transcriptSection
                            MeetingMetricsSlot(extras: model.meetingExtras, meeting: meeting.id)
                        }
                    } else {
                        stateBlock
                        if meeting.state == .recording {
                            liveMarks
                        } else {
                            MeetingMarkField(model: model, meeting: meeting)
                        }
                        // Живая расшифровка и «только текст» по ходу записи (W10, W15).
                        MeetingLiveSlot(model: model, meeting: meeting)
                        // Подсказка, кадры и вопросы по ходу записи (M9, W26, M19).
                        MeetingAssistSlot(model: model, meeting: meeting)
                        if meeting.state != .recording { slidesStrip }
                        if !lines.isEmpty { transcript }
                    }
                }
                .frame(maxWidth: 680, alignment: .leading)
                .padding(.horizontal, DS.Space.xl)
                .padding(.vertical, DS.Space.l)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            // Ссылка из заметки или сводки (M5): открыть «Расшифровку» и прокрутить к реплике.
            .background(MeetingAIScrollDriver(ai: model.meetingAI, meeting: meeting.id, lines: lines, proxy: proxy))
            .task(id: meeting.id) {
                model.onShowMeetingDetails(meeting)
                if !snapshot { model.meetingNotebooks.open(meeting.folder) }
            }
            // Запись закончилась, а встреча уже открыта — слайды появляются без повторного выбора.
            .task(id: meeting.id + (meeting.state == .recording ? "-recording" : "")) {
                if meeting.state != .recording { model.meetingAssist.onLoadSlides(meeting.id) }
            }
            // Ссылка на реплику (подсказка встречи, архив): прокрутить к ней.
            // Расшифровка идёт за звуком проигрывателя.
            .background(MeetingPlayerScrollDriver(live: model.meetingLive, meeting: meeting.id, proxy: proxy))
            .onAppear { if let id = focusLine { proxy.scrollTo(id, anchor: .center) } }
            .onChange(of: focusLine) { _, id in if let id { proxy.scrollTo(id, anchor: .center) } }
            .onDisappear { if focusLine != nil { model.meetingFocus = nil } }
        }
        // Проигрыватель встречи: звук целиком, связанный с текстом.
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if meeting.state == .done && !snapshot {
                MeetingPlayerBar(live: model.meetingLive, meeting: meeting.id,
                                 note: sectioned ? MeetingNoteButton(model: model, meeting: meeting) : nil)
            }
        }
        .onAppear { preparePlayer() }
        .onChange(of: meeting.id) { old, _ in
            model.openSlide = nil
            model.meetingLive.onPlayerClose(old)
            preparePlayer()
        }
        .onChange(of: meeting.state) { _, _ in preparePlayer() }
        .onDisappear { model.meetingLive.onPlayerClose(meeting.id) }
    }

    /// Готовая встреча: открыть её звук, чтобы показать полосу и таймкоды-кнопки.
    private func preparePlayer() {
        guard meeting.state == .done, !snapshot else { return }
        model.meetingLive.onPlayerPrepare(meeting.id)
    }

    // MARK: Шапка: название, время и участники; справа «Отправить» и «…»

    private var header: some View {
        HStack(alignment: .top, spacing: DS.Space.s) {
            VStack(alignment: .leading, spacing: DS.Space.xxs) {
                // Переименовать на месте и вопрос «Это …?» по событию календаря — MeetingTitleViews.swift.
                MeetingTitleEditor(extras: model.meetingExtras, meeting: meeting)
                FlowLayout(spacing: DS.Space.s) {
                    Text(when)
                        .font(TType.figure(12, .regular))
                        .foregroundStyle(Palette.inkSecondary)
                    if sectioned { people }
                }
                // Ссылка, статус записи, аудио в Корзине и «никуда, кроме этого Mac» (M12, M13, W13).
                MeetingFacts(extras: model.meetingExtras, meeting: meeting, showToggle: false)
                    .padding(.top, DS.Space.xxs)
            }
            Spacer(minLength: DS.Space.m)
            if sectioned, ai.hasSummary(meeting.id) {
                MeetingSendMenu(ai: ai, extras: model.meetingExtras, meeting: meeting.id)
            }
            MeetingMoreMenu(model: model, meeting: meeting)
        }
    }

    /// Дата не повторяется, если название и есть дата: «Встреча · 12 декабря, 11:00».
    private var when: String {
        let named = meeting.title.hasPrefix(L("Встреча · ", "Meeting · "))
        return (named ? "" : Fmt.dayAndTime(meeting.startedAt) + "  ·  ") + Fmt.duration(meeting.duration)
    }

    /// Голоса встречи по порядку расшифровки: точки тех же цветов, что у реплик. Больше пяти — «и ещё N».
    @ViewBuilder private var people: some View {
        let names = speakerOrder
        ForEach(Array(names.prefix(5).enumerated()), id: \.element) { index, name in
            HStack(spacing: 5) {
                StatusDot(color: Palette.speakers[index % Palette.speakers.count], size: 7)
                Text(Fmt.speakerName(name)).font(TType.callout).foregroundStyle(Palette.inkSecondary).lineLimit(1)
            }
        }
        if names.count > 5 {
            Text(L("и ещё \(names.count - 5)", "and \(names.count - 5) more"))
                .font(TType.callout).foregroundStyle(Palette.inkSecondary)
        }
    }

    private var speakerOrder: [String] {
        Array(NSOrderedSet(array: lines.filter { !$0.isMark }.map(\.speaker))) as? [String] ?? []
    }

    /// Слайды, снятые во время звонка: лента по времени записи — MeetingSlidesViews.swift.
    private var slidesStrip: some View { MeetingSlidesStrip(model: model, meeting: meeting) }

    // MARK: Разделы

    private var sectionBar: some View {
        askRow {
            Segmented(options: [(MeetingSection.summary, L("Итог", "Summary")),
                                (.transcript, L("Расшифровка", "Transcript"))],
                      selection: section)
        }
    }

    /// Слева раздел или его заголовок, справа вопрос по этой встрече.
    private func askRow<Leading: View>(@ViewBuilder _ leading: () -> Leading) -> some View {
        HStack(spacing: DS.Space.s) {
            leading().fixedSize()
            Spacer(minLength: DS.Space.s)
            AskField(model: model, scope: .meeting(meeting.id)).frame(maxWidth: 260)
        }
    }

    @ViewBuilder private var sectionContent: some View {
        switch section.wrappedValue {
        case .summary:
            // ИИ встреч (M5–M7): сводка, задачи, слайды и заметки — MeetingAIViews.swift.
            MeetingAISection(model: model, meeting: meeting)
            // Журнал вопросов (M19).
            MeetingAssistSlot(model: model, meeting: meeting)
        case .transcript:
            transcriptSection
        }
    }

    @ViewBuilder private var transcriptSection: some View {
        slidesStrip
        if meeting.diarizationUnavailable || meeting.diarizationFailed { diarizationNote }
        // Говорящие: имена, подсказки голосовой памяти, метки на проверку (M14, M15).
        MeetingSpeakersSlot(speakers: model.meetingSpeakers, meeting: meeting.id, order: speakerOrder)
        transcript
    }

    private var focusLine: Int? { model.meetingFocus?.line(in: lines, meeting: meeting.id) }

    @ViewBuilder private var stateBlock: some View {
        switch meeting.state {
        case .recording:
            // Красной остаётся только точка: «идёт запись» — сигнал, а пояснение — обычный вторичный текст.
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
                if !model.meetingPaused {
                    StatusDot(color: Palette.record, size: 7)
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
                }
                note(model.meetingPaused
                     ? L("Запись на паузе. Пока она стоит, звук не пишется.", "Recording is paused. Nothing is captured until you resume.")
                     : L("Запись идёт. Расшифровка начнётся, как только вы её остановите.",
                         "Recording. The transcript starts as soon as you stop."),
                     color: Palette.inkSecondary)
            }
        case let .processing(stage):
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                HStack(alignment: .firstTextBaseline) {
                    Text(stage.isEmpty ? L("Обработка", "Processing") : stage)
                        .font(TType.bodyStrong)
                    Spacer(minLength: DS.Space.s)
                    if let share = meeting.progress {
                        Text(MeetingProgressText.percent(share))
                            .font(TType.figure(13, .medium))
                            .foregroundStyle(Palette.inkSecondary)
                    }
                }
                if let share = meeting.progress { ProgressBar(value: share) } else { IndeterminateBar() }
                Text(L("Можно закрыть окно: Mostik закончит в фоне и пришлёт уведомление.",
                       "You can close the window; Mostik finishes in the background."))
                    .font(TType.callout)
                    .foregroundStyle(Palette.inkSecondary)
                if model.cancellableMeetings.contains(meeting.id) {
                    Button { model.onCancelMeetingTranscription(meeting.id) } label: {
                        Label(L("Отменить расшифровку", "Cancel transcription"), systemImage: "xmark.circle")
                    }
                    .buttonStyle(.mostik(.quiet, compact: true))
                }
            }
        case .done:
            // Готовая встреча без расшифровки: открыть расшифровку можно из шапки.
            if meeting.diarizationUnavailable || meeting.diarizationFailed { diarizationNote }
            if model.meetingTranscripts[meeting.id] == nil {
                ProgressView(L("Загружаю расшифровку…", "Loading transcript…")).controlSize(.small)
            } else if lines.isEmpty {
                note(L("В записи нет распознанных реплик.", "No speech was transcribed."), color: Palette.inkSecondary)
            }
        case let .failed(why):
            if meeting.failureCode == EngineErrorText.diarizationMemory {
                MeetingVoiceMemoryFailure(model: model, meeting: meeting, why: why)
            } else if meeting.transcriptionCancelled {
                MeetingCancelledNote(model: model, meeting: meeting)
            } else {
                VStack(alignment: .leading, spacing: DS.Space.xs) {
                    note(why, color: Palette.record)
                    HStack(spacing: DS.Space.xs) {
                        Button { model.onRetryMeeting(meeting.id) } label: {
                            Label(L("Повторить расшифровку", "Retry transcript"), systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(.mostikPrimary)
                        Button { model.onRevealInFinder(meeting.folder) } label: {
                            Label(L("Показать аудио в Finder", "Show audio in Finder"), systemImage: "folder")
                        }
                        .buttonStyle(.mostik(.quiet))
                    }
                }
            }
        }
    }

    /// Нет `fluidaudiocli`: расшифровка есть, собеседники не разделены. Сведение, не ошибка — без красного.
    @ViewBuilder private var diarizationNote: some View {
        if meeting.diarizationFailed {
            note(L("Голоса не разделились: модель голосов дала сбой. Все собеседники подписаны одним именем.",
                   "Voices weren’t split: the voice model failed. Everyone else shares one label."),
                 color: Palette.inkSecondary)
        } else if let row = model.models.rows.first(where: { $0.purpose == "diarization" }) {
            // модели голосов качаются по кнопке, а встреча переделывается без перезаписи.
            VStack(alignment: .leading, spacing: DS.Space.xs) {
                note(row.installed
                     ? L("Модели голосов скачаны — расшифруйте встречу заново, и собеседники разделятся.",
                         "Voice models are installed — transcribe the meeting again to split speakers.")
                     : L("Все собеседники подписаны одним именем: на этом Mac нет моделей разделения по голосам.",
                         "Everyone else shares one label: this Mac has no speaker-separation models."),
                     color: Palette.inkSecondary)
                if row.installed {
                    Button { model.onRetryMeeting(meeting.id) } label: {
                        Label(L("Расшифровать заново", "Transcribe again"), systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.mostik(.secondary, compact: true))
                } else if model.models.scheduled(row.key) {
                    note(L("Скачиваются…", "Downloading…"), color: Palette.inkTertiary)
                } else {
                    Button { model.models.start([row.key]) } label: {
                        Label(L("Скачать · ", "Download · ") + ModelCatalog.size(max(row.missingBytes, 0), russian: L10n.isRussian),
                              systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.mostik(.secondary, compact: true))
                }
            }
        } else {
            note(L("Разделение по голосам недоступно на этом Mac", "Speaker separation isn’t available on this Mac"),
                 color: Palette.inkSecondary)
        }
    }

    private func note(_ text: String, color: Color) -> some View {
        Text(text)
            .font(TType.body)
            .foregroundStyle(color)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Пометки текущей записи (M1): новые снизу, как лягут в расшифровку.
    private var liveMarks: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            // Пункты повестки из события — пометки в одно нажатие (W2).
            AgendaMarks(extras: model.meetingExtras)
                .padding(.bottom, model.meetingExtras.agenda.isEmpty ? 0 : DS.Space.s)
            GroupLabel(text: L("Пометки", "Marks"),
                       trailing: model.meetingMarks.isEmpty ? nil : Fmt.marks(model.meetingMarks.count))
            ForEach(model.meetingMarks) { mark in
                MarkLine(at: mark.at, text: mark.text)
            }
            MeetingMarkField(model: model, meeting: meeting)
                .padding(.top, model.meetingMarks.isEmpty ? 0 : DS.Space.xxs)
        }
    }

    private var transcript: some View {
        let speakers = Array(NSOrderedSet(array: lines.filter { !$0.isMark }.map(\.speaker))) as? [String] ?? []
        let people = MeetingSpeakers.peopleCount(speakers)  // «А + Б» и одно имя в разном регистре — не новые люди
        let marks = lines.filter(\.isMark).count
        return VStack(alignment: .leading, spacing: DS.Space.m) {
            HStack(alignment: .firstTextBaseline) {
                GroupLabel(text: sectioned ? Fmt.speakers(people) + (marks > 0 ? " · " + Fmt.marks(marks) : "")
                                           : L("Расшифровка", "Transcript"),
                           trailing: sectioned ? nil : Fmt.speakers(people) + (marks > 0 ? " · " + Fmt.marks(marks) : ""))
                // Фрагмент для пересылки (W9): отрезок аудио + текст в clips/.
                if meeting.state == .done && clip == nil {
                    Button { clip = ClipSelection() } label: { Label(L("Отрывок", "Clip"), systemImage: "scissors") }
                        .buttonStyle(.mostik(.quiet, compact: true))
                        .help(L("Выбрать реплики и сохранить отрывок: звук и текст", "Pick turns and save a clip: audio and text"))
                }
                if meeting.state == .done && clip == nil {
                    SpeakerUndoButton(speakers: model.meetingSpeakers, meeting: meeting.id)
                }
            }
            if let clip {
                ClipBar(extras: model.meetingExtras, meeting: meeting.id, selected: clip.lines(in: lines)) {
                    self.clip = nil
                }
            }
            // Фильтр по говорящему, прослушивание, итог ремонта (W17, W18).
            if meeting.state == .done { MeetingRepairBar(live: model.meetingLive, meeting: meeting.id, speakers: speakers) }
            // Ленивые только реплики (шаг 2, п. 9): у часовой встречи их сотни, строятся видимые.
            LazyVStack(alignment: .leading, spacing: DS.Space.m) {
                ForEach(lines) { line in
                    if line.isMark {
                        MarkLine(at: line.start, text: line.markText)
                    } else if let current = clip {
                        Button { clip = current.tapped(line.id) } label: {
                            speech(line, speakers: speakers, selectable: false)
                                .padding(DS.Space.xxs)
                                .background(current.contains(line.id) ? Palette.accentSoft : .clear,
                                            in: RoundedRectangle(cornerRadius: DS.Radius.row, style: .continuous))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(line.id)
                    } else {
                        speech(line, speakers: speakers)
                            .meetingFocus(line.id == focusLine)
                            .meetingTurnHighlight(model.meetingAI, meeting: meeting.id, line: line.id)
                            .meetingTurnRepair(model.meetingLive, meeting: meeting.id, line: line)
                            .meetingPlayingLine(model.meetingLive, meeting: meeting.id, line: line.id)
                            .id(line.id)
                    }
                }
            }
        }
    }

    private func speech(_ line: AppModel.TranscriptLine, speakers: [String], selectable: Bool = true) -> some View {
        let index = speakers.firstIndex(of: line.speaker) ?? 0
        return HStack(alignment: .firstTextBaseline, spacing: DS.Space.s) {
            // Таймкоды вкладки — одной колонкой: 12 pt, моноширинные цифры, вторичный цвет (R3a).
            // У готовой встречи со звуком таймкод — «Слушать с …» в проигрывателе.
            MeetingTimecode(live: model.meetingLive, meeting: meeting.id, start: line.start,
                            interactive: !snapshot && selectable && meeting.state == .done)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    StatusDot(color: Palette.speakers[index % Palette.speakers.count], size: 7)
                    // Щелчок по имени — переименовать говорящего (E3).
                    SpeakerNameButton(speakers: model.meetingSpeakers, meeting: meeting.id, name: line.speaker,
                                      interactive: !snapshot && selectable)
                }
                // Метка под вопросом (M15): уверенность и альтернативы.
                SpeakerReviewSlot(speakers: model.meetingSpeakers, meeting: meeting.id, start: line.start, speaker: line.speaker)
                Text(line.text)
                    .font(TType.body)
                    .lineSpacing(3)
                    .foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .selectableText(!snapshot && selectable)
            }
        }
    }
}

/// Сбой на модели голосов (R3a): запись цела, есть путь дальше — повторить без разделения по голосам.
/// Одна главная кнопка; Finder — тихой, как запасной выход.
struct MeetingVoiceMemoryFailure: View {
    @ObservedObject var model: AppModel
    let meeting: AppModel.MeetingItem
    let why: String

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.circle").font(.system(size: 13, weight: .medium))
                Text(why).font(TType.bodyStrong).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Palette.record)
            Text(L("Запись цела. Без разделения по голосам расшифровке нужно меньше памяти: ваши реплики останутся вашими, а все собеседники будут подписаны одним именем. Имена можно расставить потом.",
                   "The recording is intact. Without splitting by voice the transcript needs less memory: your lines stay yours, and everyone else shares one label. You can name people later."))
                .font(TType.body)
                .lineSpacing(2)
                .foregroundStyle(Palette.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: DS.Space.xs) {
                Button { model.onRetryMeetingWithoutVoices(meeting.id) } label: {
                    Label(L("Повторить без разделения по голосам", "Retry without splitting by voice"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(.mostikPrimary)
                Button { model.onRevealInFinder(meeting.folder) } label: {
                    Label(L("Показать аудио в Finder", "Show audio in Finder"), systemImage: "folder")
                }
                .buttonStyle(.mostik(.quiet))
            }
            .padding(.top, DS.Space.xxs)
        }
    }
}

/// Расшифровку отменили (решение 6): не сбой, а решение человека — без красного. Запись цела;
/// после отмены повтора прежняя расшифровка тоже цела, и её можно вернуть одной кнопкой (на случай промаха).
struct MeetingCancelledNote: View {
    @ObservedObject var model: AppModel
    let meeting: AppModel.MeetingItem

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "xmark.circle").font(.system(size: 13, weight: .medium))
                Text(L("Расшифровка отменена", "Transcription cancelled")).font(TType.bodyStrong)
            }
            .foregroundStyle(Palette.ink)
            Text(meeting.hasPreviousTranscript
                 ? L("Запись и прежняя расшифровка на месте. Можно вернуть прежнюю или расшифровать заново.",
                     "The recording and the previous transcript are intact. Bring the previous one back or transcribe again.")
                 : L("Запись на месте — её можно расшифровать снова.",
                     "The recording is intact — you can transcribe it again."))
                .font(TType.body)
                .lineSpacing(2)
                .foregroundStyle(Palette.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: DS.Space.xs) {
                if meeting.hasPreviousTranscript {
                    Button { model.onRestorePreviousTranscript(meeting.id) } label: {
                        Label(L("Вернуть прежнюю расшифровку", "Restore previous transcript"), systemImage: "arrow.uturn.backward")
                    }
                    .buttonStyle(.mostikPrimary)
                    Button { model.onRetryMeeting(meeting.id) } label: {
                        Label(L("Расшифровать снова", "Transcribe again"), systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.mostik(.secondary))
                } else {
                    Button { model.onRetryMeeting(meeting.id) } label: {
                        Label(L("Расшифровать снова", "Transcribe again"), systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.mostikPrimary)
                }
                Button { model.onRevealInFinder(meeting.folder) } label: {
                    Label(L("Показать аудио в Finder", "Show audio in Finder"), systemImage: "folder")
                }
                .buttonStyle(.mostik(.quiet))
            }
            .fixedSize()
            .padding(.top, DS.Space.xxs)
        }
    }
}

/// Подпись хода расшифровки встречи по фазе движка: без дорожек, полных имён моделей и счётчиков окон.
public enum MeetingProgressText {
    public static func label(phase: String, model: String) -> String {
        switch phase {
        case "prepare": return L("Подготовка", "Preparing")
        case "voices": return L("Разделение по голосам", "Splitting by voice")
        case "transcribe":
            let base = L("Расшифровка", "Transcribing")
            return model.isEmpty ? base : base + " · " + model
        case "finish": return L("Сборка расшифровки", "Putting it together")
        default: return phase
        }
    }

    public static func percent(_ share: Double) -> String {
        "\(Int((min(max(share, 0), 1) * 100).rounded(.down)))%"
    }
}

/// Определённый прогресс: заполненная доля дорожки, анимированно.
struct ProgressBar: View {
    let value: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.accentSoft)
                Capsule().fill(Palette.accent)
                    .frame(width: max(4, geo.size.width * min(max(value, 0), 1)))
            }
            .clipShape(Capsule())
            .animation(Motion.quick, value: value)
        }
        .frame(height: 4)
    }
}

/// Неопределённый прогресс: бегущий отрезок со скруглёнными концами.
struct IndeterminateBar: View {
    @Environment(\.mostikSnapshot) private var snapshot

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.accentSoft)
                if snapshot {
                    segment(width: geo.size.width, phase: 0.35)
                } else {
                    TimelineView(.animation) { ctx in
                        let t = ctx.date.timeIntervalSinceReferenceDate
                        segment(width: geo.size.width, phase: t.truncatingRemainder(dividingBy: 1.6) / 1.6)
                    }
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: 4)
    }

    private func segment(width: CGFloat, phase: Double) -> some View {
        let w = width * 0.3
        return Capsule().fill(Palette.accent)
            .frame(width: w)
            .offset(x: -w + (width + w) * phase)
    }
}

/// «Отправить ▾»: письмо, задачи и событие по встрече — вкладки листа «Следующие шаги», всё черновиками.
/// У встречи «только на этом Mac» меню нет: снять замок можно в строке под названием.
struct MeetingSendMenu: View {
    @ObservedObject var ai: MeetingAIModel
    @ObservedObject var extras: MeetingExtrasModel
    let meeting: String

    var body: some View {
        if !extras.sensitive.contains(meeting) {
            ActionList(help: L("Отправить: письмо, задачи и событие черновиками, само ничего не уходит",
                               "Send: email, tasks and an event as drafts, nothing is sent on its own")) {
                item(L("Письмо с итогами…", "Follow-up email…"), "envelope", .email)
                item(L("Задачи…", "Tasks…"), "checklist", .tasks)
                item(L("Событие в календарь…", "Calendar event…"), "calendar.badge.plus", .event)
            } label: { _ in label }
                .buttonStyle(.plain)
                .fixedSize()
        }
    }

    private func item(_ title: String, _ symbol: String, _ tab: MeetingAIModel.NextStepsSheet.Tab) -> some View {
        MoreItem(title, symbol) {
            ai.onOpenNextSteps(meeting)
            ai.nextSteps?.tab = tab
        }
    }

    private var label: some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
        return HStack(spacing: 6) {
            Image(systemName: "paperplane").font(.system(size: 12, weight: .medium))
            Text(L("Отправить", "Send")).font(TType.bodyStrong)
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.inkSecondary)
        }
        .foregroundStyle(Palette.ink)
        .lineLimit(1)
        .padding(.horizontal, 10)
        .frame(minHeight: DS.controlHeight)
        .background(Palette.surface, in: shape)
        .overlay(shape.strokeBorder(Palette.edgeStrong))
        .contentShape(Rectangle())
    }
}

/// «…» в шапке встречи (П9-B; D6): сверху действие «Показать в Finder», ниже отдельным
/// разделом — где встреча доступна. «Только на этом Mac» — выбор состояния, а не кнопка рядом с действием;
/// включённое состояние видно и в шапке строкой с замком (`MeetingFacts`).
struct MeetingMoreMenu: View {
    @ObservedObject var model: AppModel
    @ObservedObject var extras: MeetingExtrasModel
    @ObservedObject var assist: MeetingAssistModel
    let meeting: AppModel.MeetingItem
    @State private var confirmUnlock = false
    @State private var confirmDelete = false
    @State private var choosingEvent = false

    init(model: AppModel, meeting: AppModel.MeetingItem) {
        self.model = model
        self.extras = model.meetingExtras
        self.assist = model.meetingAssist
        self.meeting = meeting
    }

    /// Файлы встречи: расшифровка, свои записи и картинки для сводки (W23).
    @ViewBuilder private var fileItems: some View {
        MoreItem(L("Открыть расшифровку файлом", "Open transcript as a file"), "doc.text") { model.onOpenTranscript(meeting) }
        // Своей схемы ссылок у Mostik нет, поэтому ссылка — `file://` на `transcript.md`: её вставляют агенту,
        // в чат или заметку. У встречи «только на этом Mac» пункта нет: агент прочёл бы файл мимо шлюзов приватности.
        if let url = meeting.transcriptPath, !extras.sensitive.contains(meeting.id) {
            MoreItem(L("Скопировать ссылку на расшифровку", "Copy link to transcript"), "link") { copyToPasteboard(url.absoluteString) }
        }
        Divider()
        MoreItem(L("Мои заметки файлом", "My notes as a file"), "note.text") { model.meetingAI.onOpenNotes(meeting.id) }
        MoreItem(L("Добавить картинку для сводки…", "Add an image for the summary…"), "photo.badge.plus") { model.meetingAI.onAddImages(meeting.id) }
        let useNotes = model.settings.meetingNotes.useMyNotes
        MoreItem(L("Учитывать в сводке мои заметки и картинки", "Use my notes and images in the summary"), "text.badge.checkmark", checked: useNotes) {
            model.meetingAI.onUseNotes(!useNotes)
        }
    }

    private var failed: Bool {
        if case .failed = meeting.state { return true }
        return false
    }

    var body: some View {
        MoreMenu(help: L("Ещё для встречи", "More for this meeting")) {
            MoreItem(failed ? L("Показать аудио в Finder", "Show audio in Finder") : L("Показать в Finder", "Show in Finder"), "folder") {
                model.onRevealInFinder(meeting.folder)
            }
            if meeting.state == .done { fileItems }
            Divider()
            // Смысл приватности: встреча «только на этом Mac» не уходит ни в облако, ни хукам, ни агентам.
            // Закрыть — в один клик, открыть — только через вопрос (заголовок секции
            // в тёмной теме сливался, поэтому пункт один и говорит сам за себя).
            if extras.sensitive.contains(meeting.id) {
                MoreItem(L("Открыть агентам, скриптам и Claude…", "Open to agents, scripts and Claude…"), "lock.open") { confirmUnlock = true }
            } else {
                MoreItem(L("Только на этом Mac", "This Mac only"), "lock") { extras.onSetSensitive(meeting.id, true) }
            }
            // Событие календаря: снять чужое или выбрать нужное из встреч того же дня.
            Divider()
            if extras.calendar[meeting.id]?.hasEvent == true {
                MoreItem(L("Не эта встреча", "Not this meeting"), "calendar.badge.minus") { extras.onDetachCalendarEvent(meeting.id) }
            }
            MoreItem(L("Выбрать событие…", "Choose event…"), "calendar") { choosingEvent = true }
            if meeting.state == .recording {
                Divider()
                MoreItem(MeetingMenu.framesTitle(on: assist.framesConsent, count: assist.framesCount),
                         "photo.on.rectangle", checked: assist.framesConsent) { assist.onToggleFrames() }
            } else {
                Divider()
                MoreItem(L("Удалить встречу…", "Delete meeting…"), "trash", destructive: true) { confirmDelete = true }
            }
        }
        .modifier(MeetingUnlockConfirm(extras: extras, meeting: meeting.id, isPresented: $confirmUnlock))
        .sheet(isPresented: $choosingEvent) {
            MeetingEventPicker(extras: extras, meeting: meeting) { choosingEvent = false }
        }
        .confirmationDialog(L("Удалить встречу «\(meeting.title)»?", "Delete “\(meeting.title)”?"), isPresented: $confirmDelete) {
            Button(L("Удалить", "Delete"), role: .destructive) { model.onDeleteMeeting(meeting) }
        } message: {
            Text(L("Запись, расшифровка и сводка уйдут в Корзину — вернуть можно оттуда.",
                   "The recording, transcript and summary go to the Trash — restore them from there."))
        }
    }
}
