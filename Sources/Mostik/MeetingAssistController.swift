import AppKit
import Combine
import Foundation
import MostikCore
import MostikKit
import MostikUI

/// П7: вопросы по ходу встречи (M19), подсказки (M9), кадры окна звонка (W26).
/// Решения — в MostikCore (`MeetingAssist.swift`), платформа — `MeetingFrameCapture`, движок —
/// `meeting_questions.py` и `meeting_hints.py`. Здесь связка: строки живой расшифровки → движок,
/// ответ → журнал и карточка; таймер кадров. В `AppController` встаёт тремя строками, запись
/// встречи узнаёт сам — по `model.meetings`.
@MainActor
final class MeetingAssistController {
    private let model: AppModel
    private let engine: () -> EngineClient
    private var assist: MeetingAssistModel { model.meetingAssist }
    private var cancellables: Set<AnyCancellable> = []

    // Идущая запись.
    private var meetingID: String?
    private var session: UUID?
    private var folder: URL?
    private var seenLines: Set<Int> = []
    private var throttle = HintThrottle()
    private var delta = FrameDelta()
    private var frameTimer: Timer?
    private var capturing = false
    /// Приложение и окно, которые уже снимали в этой встрече (`CallWindow`).
    private var callApp: String?
    private var callWindow: CGWindowID?
    /// Итог съёмки встречи для журнала: сколько раз смотрели и почему не снялось.
    private var looks = (captured: 0, noWindow: 0, failed: 0)
    /// Сколько взглядов пропало и почему — для строки на странице встречи (`SlidesMissed`).
    private var missed: [CallWindow.Missing: Int] = [:]
    private var lookInterval: TimeInterval = 0
    /// Мессенджер, из чьего окна сохранён хотя бы один кадр.
    private var chatApp: String?
    /// Слайды включили посреди этой встречи: выбор явный, но только на неё.
    private var chatsThisMeeting = false
    private var chatsAllowed: Bool { model.settings.meetingAssist.messengerWindow || chatsThisMeeting }
    /// Остановленные встречи, чей журнал пересчитать по готовой расшифровке.
    private var awaitingTranscript: Set<String> = []

    init(model: AppModel, engine: @escaping () -> EngineClient) {
        self.model = model
        self.engine = engine
        wireIntents()
        // Обе модели изолированы MainActor. Сохраняем порядок старта, реплик и остановки одной записи.
        model.meetingLive.$transcript
            .sink { [weak self] transcript in self?.transcriptChanged(transcript) }
            .store(in: &cancellables)
        model.$meetings
            .sink { [weak self] meetings in self?.meetingsChanged(meetings) }
            .store(in: &cancellables)
    }

    func start() { meetingsChanged(model.meetings) }

    func stop() {
        frameTimer?.invalidate()
        frameTimer = nil
    }

    private func wireIntents() {
        assist.onToggleFrames = { [weak self] in self?.toggleFrames() }
        assist.onDismissHint = { [weak self] in self?.assist.hint = nil }
        assist.onOpenHint = { [weak self] hint in self?.open(hint) }
        assist.onOpenScreenSettings = { MeetingFrameCapture.openPermissionSettings() }
        assist.onEnableSlides = { if !MeetingFrameCapture.permissionGranted { Permissions.openScreenCapture() } }
        assist.onOpenCheckup = { [weak self] in self?.model.openSettings(.fullCheckup) }
        assist.onLoadJournal = { [weak self] id in self?.loadJournal(id) }
        assist.onLoadSlides = { [weak self] id in self?.loadSlides(id) }
        assist.onAllowMessenger = { [weak self] in
            guard let self else { return }
            var settings = model.settings
            settings.meetingAssist.messengerWindow = true
            model.onUpdateSettings(settings)
            frameTick()
        }
        assist.onDeleteSlide = { [weak self] id, slide in self?.deleteSlide(slide, meeting: id) }
        assist.onOpenFrames = { [weak self] in
            guard let folder = self?.folder else { return }
            NSWorkspace.shared.open(folder.appendingPathComponent(FrameDelta.folderName, isDirectory: true))
        }
    }

    // MARK: начало и конец записи

    private func meetingsChanged(_ meetings: [AppModel.MeetingItem]) {
        let recording = meetings.first { $0.state == .recording }
        if recording?.id != meetingID {
            if let id = meetingID, let folder { recordingStopped(id, folder: folder) }
            if let recording { recordingStarted(recording) }
        }
        for meeting in meetings where meeting.state == .done && awaitingTranscript.contains(meeting.id) {
            awaitingTranscript.remove(meeting.id)
            finalize(meeting.id, folder: meeting.folder, closePending: false)
        }
    }

    private func recordingStarted(_ meeting: AppModel.MeetingItem) {
        meetingID = meeting.id
        session = model.meetingLive.transcript.session
        folder = meeting.folder
        seenLines = []
        throttle = HintThrottle()
        delta = FrameDelta()
        assist.questions = []
        assist.hint = nil
        assist.judgeNote = nil
        assist.framesCount = 0
        callApp = nil
        callWindow = nil
        looks = (0, 0, 0)
        missed = [:]
        chatApp = nil
        chatsThisMeeting = false
        assist.framesChatApp = nil
        // Слайды — из Настроек; выключенные посреди встречи снова включатся в следующей.
        assist.framesConsent = model.settings.meetingAssist.slides
        assist.framesState = assist.framesConsent ? .watching : .off
        frameTimer?.invalidate()
        let interval = TimeInterval(model.settings.meetingAssist.frameInterval)
        lookInterval = interval
        frameTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.frameTick() }
        }
    }

    private func recordingStopped(_ id: String, folder: URL) {
        frameTimer?.invalidate()
        frameTimer = nil
        if looks != (0, 0, 0) {
            AppLog.shared.event("frames", "done: saved=\(delta.count) looks=\(looks.captured) no window=\(looks.noWindow) failed=\(looks.failed)")
        }
        if let note = SlidesMissed(tally: missed, interval: lookInterval) {
            MeetingFolder.update(folder, [SlidesMissed.manifestKey: note.manifestValue], replacing: [SlidesMissed.manifestKey])
        }
        if let chatApp { MeetingFolder.update(folder, [SlidesMissed.chatKey: chatApp]) }
        meetingID = nil
        session = nil
        self.folder = nil
        assist.hint = nil
        // Выключение посреди встречи не запоминается: следующая начнётся по Настройкам.
        assist.framesConsent = false
        assist.framesState = .off
        if !seenLines.isEmpty {
            assist.journals[id] = assist.questions
            awaitingTranscript.insert(id)
            finalize(id, folder: folder, closePending: true)
        }
    }

    // MARK: M19 — вопросы

    private func transcriptChanged(_ transcript: LiveTranscript) {
        guard let session, transcript.session == session, let folder, model.settings.meetingAssist.questions else { return }
        for line in transcript.lines where !seenLines.contains(line.id) {
            seenLines.insert(line.id)
            let client = engine()
            Task { [weak self] in
                guard let reply = try? await client.meetingQuestion(folder: folder, track: line.track, at: line.start,
                                                                    text: line.text, speaker: transcript.inRoom
                                                                        ? transcript.displayName(line, russian: L10n.isRussian)
                                                                        : line.name) else { return }
                guard self?.session == session else { return }
                self?.questionsArrived(reply, folder: folder)
            }
        }
    }

    private func questionsArrived(_ reply: EngineClient.QuestionReply, folder: URL) {
        guard folder == self.folder else { return }
        assist.questions = MeetingQuestion.merge(assist.questions, reply.added + reply.updated)
        assist.judgeNote = reply.judgeAvailable ? nil : judgeNote(reply.judgeReason)
        for question in reply.added
        where HintPolicy.wants(question, settings: model.settings.meetingAssist, recording: true) {
            requestHint(question, folder: folder)
        }
    }

    private func judgeNote(_ reason: String?) -> String? {
        switch reason {
        case "not_loaded": return L10n.isRussian ? "Вопросы ловят правила: локальная модель не загружена." : "Rules catch questions: the local model isn’t loaded."
        case "memory": return L10n.isRussian ? "Вопросы ловят правила: модели не хватает памяти в бюджете 6 ГБ." : "Rules catch questions: the 6 GB memory budget is used up."
        default: return nil
        }
    }

    private func finalize(_ id: String, folder: URL, closePending: Bool) {
        let client = engine()
        Task { [weak self] in
            guard let items = try? await client.meetingQuestionsFinalize(folder: folder, closePending: closePending) else { return }
            self?.assist.journals[id] = items
        }
    }

    private func loadJournal(_ id: String) {
        guard assist.journals[id] == nil, let folder = model.meetings.first(where: { $0.id == id })?.folder else { return }
        Task.detached(priority: .utility) {
            let items = MeetingQuestion.load(folder: folder)
            await MainActor.run { self.assist.journals[id] = items }
        }
    }

    /// Слайды встречи для ленты. Каждый раз с диска: файлы могли удалить в Finder.
    private func loadSlides(_ id: String) {
        guard let folder = model.meetings.first(where: { $0.id == id })?.folder else { return }
        Task.detached(priority: .userInitiated) {
            let slides = MeetingSlides.load(folder: folder)
            let manifest = MeetingFolder.readManifest(folder)
            let missed = SlidesMissed(manifest: manifest), chat = manifest?[SlidesMissed.chatKey] as? String
            await MainActor.run {
                if self.assist.slidesChatApp[id] != chat { self.assist.slidesChatApp[id] = chat }
                if self.assist.slidesMissed[id] != missed { self.assist.slidesMissed[id] = missed }
                if self.assist.slides[id] ?? [] != slides { self.assist.slides[id] = slides }
            }
        }
    }

    /// Слайд и его текст — в Корзину: передумать можно, а из поиска текст уйдёт со следующим обновлением индекса.
    private func deleteSlide(_ slide: MeetingSlide, meeting id: String) {
        do {
            for file in MeetingSlides.files(slide) { try FileManager.default.trashItem(at: file, resultingItemURL: nil) }
        } catch {
            AppLog.shared.event("frames", "delete failed: \(error.localizedDescription)")
            NSSound.beep()
            loadSlides(id)
            return
        }
        // Лента обновляется сразу: пока диск перечитывается, удалённый слайд не должен мелькать.
        assist.slides[id]?.removeAll { $0.url == slide.url }
    }

    // MARK: M9 — подсказки

    private func requestHint(_ question: MeetingQuestion, folder: URL) {
        guard let session, throttle.allows(at: Date().timeIntervalSince1970) else { return }
        let settings = model.settings
        let client = engine()
        Task { [weak self] in
            guard let hint = try? await client.meetingHint(question: question, folder: folder,
                                                           sources: HintSources.roots(settings: settings),
                                                           project: self?.model.currentProject,
                                                           consent: settings.meetingAIConsent) else { return }
            guard self?.session == session else { return }
            self?.show(hint, folder: folder)
        }
    }

    private func show(_ hint: MeetingHint?, folder: URL) {
        let now = Date().timeIntervalSince1970
        // Пока искали, встреча могла кончиться, а подсказки — выключиться.
        guard let hint, folder == self.folder, model.settings.meetingAssist.hints, throttle.allows(at: now) else { return }
        throttle.shown(at: now)
        assist.hint = hint
    }

    private func open(_ hint: MeetingHint) {
        switch hint.kind {
        case .meeting:
            guard let meeting = hint.meeting else { return }
            model.meetingFocus = MeetingFocus(meeting: meeting, at: hint.at ?? 0, turn: hint.turn)
            model.selectedTab = .meetings
        case .source, .glossary:
            guard let path = hint.path, FileManager.default.fileExists(atPath: path) else { return }
            NSWorkspace.shared.open(URL(fileURLWithPath: path))
        }
    }

    // MARK: W26 — кадры окна звонка

    private func toggleFrames() {
        assist.framesConsent.toggle()
        chatsThisMeeting = assist.framesConsent
        // Включили без разрешения — сразу вносим Mostik в «Запись экрана», иначе счётчик молча стоит на нуле.
        if assist.framesConsent, !MeetingFrameCapture.permissionGranted { Permissions.openScreenCapture() }
        if meetingID != nil {
            assist.framesState = assist.framesConsent ? .watching : .off
            if assist.framesConsent { frameTick() }
        }
    }

    private func frameTick() {
        guard meetingID != nil, let folder, !model.meetingPaused else { return }
        let decision = FrameDecision.decide(consent: assist.framesConsent, textOnly: model.meetingLive.textOnly,
                                            permission: MeetingFrameCapture.permissionGranted)
        switch decision {
        case .noConsent:
            assist.framesState = .off
            return
        case .capture:
            break
        default:
            if assist.framesState != .blocked(decision) { AppLog.shared.event("frames", "blocked: \(decision)") }
            assist.framesState = .blocked(decision)
            return
        }
        guard !capturing else { return }
        capturing = true
        let at = model.meetingElapsed
        let current = callApp, remembered = callWindow
        Task { [weak self] in
            defer { self?.capturing = false }
            let lookup: MeetingFrameCapture.WindowLookup
            do {
                lookup = try await MeetingFrameCapture.findCallWindow(current: current, remembered: remembered)
            } catch {
                AppLog.shared.event("frames", "window list failed: \(error.localizedDescription)")
                self?.looks.failed += 1
                return
            }
            guard let window = lookup.window, let app = lookup.app else {
                let reason = CallWindow.missing(lookup.app)
                if self?.missed[reason] == nil {  // по разу на причину: полный счёт — в строке «done»
                    AppLog.shared.event("frames", "no call window: app=\(lookup.app?.name ?? "none") windows=\(lookup.candidates)")
                }
                self?.noCallWindow(reason, folder: folder)
                return
            }
            guard !lookup.chats || self?.chatsAllowed == true else {
                self?.noCallWindow(.chats(app: app.name), folder: folder)
                return
            }
            do {
                let image = try await MeetingFrameCapture.capture(window)
                // Пока шёл снимок, в окне браузера могли открыть другую вкладку.
                if app.kind != .meeting {
                    let after = try await MeetingFrameCapture.findCallWindow(current: app.name, remembered: window.windowID)
                    guard after.window?.windowID == window.windowID, after.chats == lookup.chats else {
                        self?.noCallWindow(CallWindow.missing(app), folder: folder)
                        return
                    }
                }
                await self?.frameCaptured(image, at: at, folder: folder, app: app.name, window: window.windowID,
                                          chats: lookup.chats)
            } catch {
                guard self?.folder == folder else { return }
                // Сбой на каждом взгляде журнал не забивает: полный счёт — в строке «done».
                if self?.looks.failed == 0 { AppLog.shared.event("frames", "capture failed: \(error.localizedDescription)") }
                self?.looks.failed += 1
            }
        }
    }

    private func noCallWindow(_ reason: CallWindow.Missing, folder: URL) {
        guard folder == self.folder, assist.framesConsent else { return }
        looks.noWindow += 1
        missed[reason, default: 0] += 1
        // Офлайн-встреча: звонка и не должно быть, жаловаться не на что.
        let expected = reason == .noCall && model.meetingLive.transcript.inRoom
        let state: MeetingAssistModel.FramesState = expected ? .off : .noWindow(reason)
        if assist.framesState != state { assist.framesState = state }
    }

    private func frameCaptured(_ image: CGImage, at: Double, folder: URL, app: String, window: CGWindowID,
                               chats: Bool) async {
        // Встреча кончилась или согласие сняли, пока шёл снимок, — кадр не пишем.
        guard folder == self.folder, assist.framesConsent, meetingID != nil, !chats || chatsAllowed else { return }
        assist.framesState = .watching
        looks.captured += 1
        if callApp != app { AppLog.shared.event("frames", "capturing \(app)") }
        callApp = app
        let warn = chats ? app : nil
        if assist.framesChatApp != warn { assist.framesChatApp = warn }
        callWindow = window
        let verdict = delta.observe(MeetingFrameCapture.thumbnail(image))
        guard verdict != .skip else { return }
        // Текст кадра — локально через Vision; в индекс и сводку идёт только он и путь.
        let text = await Task.detached(priority: .utility) { ImageOCR.recognize(image) }.value
        // Пока распознавали, встреча могла кончиться или согласие снять.
        guard folder == self.folder, assist.framesConsent, !chats || chatsAllowed, delta.accept(verdict, text: text) else { return }
        assist.framesCount = delta.count
        if chats { chatApp = app }
        let url = folder.appendingPathComponent(FrameDelta.folderName, isDirectory: true)
            .appendingPathComponent(FrameDelta.fileName(at: at))
        Task.detached(priority: .utility) {
            FrameStore.save(to: url, write: { MeetingFrameCapture.writeJPEG(image, to: $0) }, ocr: { _ in text })
        }
    }
}
