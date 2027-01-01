import AppKit
import Combine
import Foundation
import MostikCore
import MostikKit
import MostikUI

/// Встреча по ходу записи и ремонт после (П6-Б): живая расшифровка (W10), «только текст» (W15),
/// продолжение (W16), ремонт говорящих (W17), прослушивание (W17, W18), черновик письма (W20),
/// ⌃⌘M (W24), шумоподавление (V6), голоса озвучки (A1).
/// Решения — в MostikCore (`MeetingLive.swift`), платформа — в MostikKit (`MeetingLiveKit.swift`), здесь связка.
@MainActor
final class MeetingLiveController {
    private let model: AppModel
    private let engine: () -> EngineClient
    private var live: MeetingLiveModel { model.meetingLive }
    private var cancellables: Set<AnyCancellable> = []
    private var shownMeeting: String?
    private var seen: [String: [AppModel.TranscriptLine]] = [:]

    // Связка с `AppController`.
    var startMeeting: () -> Void = {}
    var stopMeeting: () -> Void = {}
    var continueMeeting: (AppModel.MeetingItem) -> Void = { _ in }
    var isRecording: () -> Bool = { false }
    /// REC-8: встреча в очереди расшифровки — её звук не сжимаем.
    var meetingQueued: (String) -> Bool = { _ in false }
    /// REC-8: хук после встречи по папке — идёт ли и дождаться.
    var hookRunning: (URL) -> Bool = { _ in false }
    var hooksFinished: (URL) async -> Void = { _ in }
    /// Секунды записи без пауз — по часам встречи.
    var recordingClock: () -> Double = { 0 }
    var showMainWindow: () -> Void = {}

    // Идущая запись.
    private weak var recorder: MeetingRecorder?
    private var folder: URL?
    private var textOnly = TextOnlyRanges()
    /// «Только текст» прежних частей встречи (W16): продолжение их не теряет.
    private var previousSpans: [TextOnlyRanges.Span] = []
    private var tails: [LiveTrackTail] = []
    private var liveTimer: Timer?
    private var pending: [(track: String, start: Double, pcm: Data)] = []
    private var inFlight: UUID?
    /// GAP-5: черновик прежних частей встречи (W16) — продолжение дописывает, а не затирает его.
    private var draftPrevious: String?
    private let draftWrite = DispatchQueue(label: "mostik.live-draft", qos: .utility)
    /// REC-8: сжатие звука после расшифровки.
    private lazy var audioStorage: MeetingAudioStorageController = {
        let storage = MeetingAudioStorageController(model: model)
        storage.recordingFolder = { [weak self] in self?.folder }
        storage.meetingQueued = { [weak self] in self?.meetingQueued($0) ?? false }
        storage.hookRunning = { [weak self] in self?.hookRunning($0) ?? false }
        storage.hooksFinished = { [weak self] folder in await self?.hooksFinished(folder) }
        return storage
    }()

    func folderInUse(_ folder: URL) -> Bool { audioStorage.inUse(folder) }

    private lazy var hotkey = MeetingHotkey { [weak self] in self?.hotkeyPressed() }
    private let player = MeetingSnippetPlayer()
    /// Проигрыватель встречи целиком (п. 1 разбора GZ Whisper); с прослушиванием реплики не звучит одновременно.
    private let meetingPlayer = MeetingPlayer()
    private let announcer = AgentAnnouncer()

    init(model: AppModel, engine: @escaping () -> EngineClient) {
        self.model = model
        self.engine = engine
        live.textOnly = model.settings.meetingLive.textOnlyDefault
        player.onFinish = { [weak self] in self?.live.playing = nil }
        wireIntents()
        _ = audioStorage
        wirePlayer()
        // Реплики с id и меткой — для меню ремонта; читаются, когда расшифровка появилась или поменялась.
        model.$meetingTranscripts
            .receive(on: DispatchQueue.main)
            .sink { [weak self] transcripts in self?.transcriptsChanged(transcripts) }
            .store(in: &cancellables)
        model.$meetings
            .receive(on: DispatchQueue.main)
            .sink { [weak self] meetings in
                self?.refreshContinuable(meetings)
                self?.refreshDrafts(meetings)
                self?.audioStorage.meetingsLoaded(meetings)
            }
            .store(in: &cancellables)
    }

    func start() { settingsChanged() }

    func stop() {
        hotkey.stop()
        player.stop()
        meetingPlayer.unload()
    }

    func settingsChanged() {
        if model.settings.meetingLive.hotkey { hotkey.start() } else { hotkey.stop() }
        live.hotkeyActive = hotkey.isActive
        if !isRecording() && folder == nil { live.textOnly = model.settings.meetingLive.textOnlyDefault }
    }

    private func wireIntents() {
        live.onToggleTextOnly = { [weak self] in self?.toggleTextOnly() }
        live.onOpenDraft = { [weak self] id in
            guard let folder = self?.model.meetings.first(where: { $0.id == id })?.folder else { return }
            NSWorkspace.shared.open(folder.appendingPathComponent(LiveDraft.fileName))
        }
        live.onContinue = { [weak self] id in
            guard let self, let item = self.model.meetings.first(where: { $0.id == id }) else { return }
            self.continueMeeting(item)
        }
        live.onPlay = { [weak self] meeting, start, end, track in self?.play(meeting, start: start, end: end, track: track) }
        live.onStopPlaying = { [weak self] in self?.player.stop() }
        live.onReassignTurn = { [weak self] meeting, turn, label in
            self?.edit(meeting) { engine, folder in
                let reply = try await engine.speakerTurn(folder: folder, turn: turn, label: label)
                await self?.noteUndo(meeting, reply)
                let who = reply["speaker"]?.stringValue ?? label
                return L10n.isRussian ? "Реплика перенесена: \(who)." : "Turn moved to \(who)."
            }
        }
        live.onMergeLabel = { [weak self] meeting, source, target in
            self?.edit(meeting) { engine, folder in
                let reply = try await engine.speakerMerge(folder: folder, source: source, target: target)
                await self?.noteUndo(meeting, reply)
                let moved = Int(reply["moved"]?.doubleValue ?? 0)
                let who = reply["speaker"]?.stringValue ?? target
                return L10n.isRussian ? "«\(source)» → \(who): перенесено реплик — \(moved)." : "“\(source)” → \(who): \(moved) turns moved."
            }
        }
        live.onWarnParticipants = { [weak self] meeting in self?.draftWarning(meeting) }
        live.onRefreshVoices = { [weak self] in self?.live.voices = SystemVoices.installed() }
        live.onPreviewVoice = { [weak self] voice, sample in self?.announcer.preview(sample, voice: voice) }
    }

    // MARK: W24 — ⌃⌘M и автостарт

    private func hotkeyPressed() {
        if isRecording() { stopMeeting(); return }
        // Без принятого предупреждения о согласии — показать его в окне, запись начнёт «Понятно».
        if !model.settings.consentAcknowledged { showMainWindow(); model.selectedTab = .meetings }
        startMeeting()
    }

    // MARK: запись

    /// Запись началась (в том числе продолжение): хвосты дорожек, «только текст», цикл живой расшифровки.
    func recordingStarted(folder: URL, recorder: MeetingRecorder, offset: Double) {
        self.recorder = recorder
        self.folder = folder
        previousSpans = offset > 0 ? (TextOnlyRanges.fromManifest(MeetingFolder.readManifest(folder))?.spans ?? []) : []
        textOnly = TextOnlyRanges()
        if live.textOnly { textOnly.set(true, at: offset) }
        live.transcript = LiveTranscript(session: UUID(), inRoom: recorder.inRoom)
        live.liveNote = nil
        live.livePause = PowerMonitor.read().livePause
        let draft = folder.appendingPathComponent(LiveDraft.fileName)
        draftPrevious = offset > 0 ? (try? String(contentsOf: draft, encoding: .utf8)) : nil
        tails = recorder.tracks.map(LiveTrackTail.init(track:))
        pending = []
        liveTimer?.invalidate()
        liveTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.liveTick(final: false) }
        }
    }

    /// Запись остановлена — до команды движку: отрезки «только текст» в манифест.
    func recordingStopped(folder: URL, duration: Double) {
        liveTimer?.invalidate()
        liveTimer = nil
        // Хвост по ходу не дорасшифровываем: движку сейчас важнее полная расшифровка встречи.
        pending = []
        inFlight = nil
        tails = []
        live.livePause = nil
        saveDraft(folder: folder, final: true)
        draftPrevious = nil
        let spans = TextOnlyRanges.normalized(previousSpans + textOnly.closed(at: duration))
        if !spans.isEmpty {
            let whole = TextOnlyRanges.coversWhole(spans, duration: duration)
            MeetingFolder.update(folder, ["text_only": TextOnlyRanges.manifestValue(spans, whole: whole)])
        }
        recorder = nil
        self.folder = nil
        textOnly = TextOnlyRanges()
        previousSpans = []
        live.textOnly = model.settings.meetingLive.textOnlyDefault
    }

    private func toggleTextOnly() {
        guard folder != nil else {
            live.textOnly.toggle()
            return
        }
        let on = !live.textOnly
        textOnly.set(on, at: recordingClock())
        live.textOnly = on
    }

    // MARK: W10 — живая расшифровка

    private func liveTick(final: Bool) {
        guard let recorder, let folder else { return }
        let segments = recorder.segments
        // GAP-5: нагрев, энергосбережение, батарея ниже 20 % — записанное пропускаем, модель не зовём.
        // Расшифровка по ходу выключена — тоже: включат посреди встречи, и черновик пойдёт с этого места.
        if live.livePause != nil || !model.settings.meetingLive.liveTranscript {
            for tail in tails { tail.skip(folder: folder, segments: segments) }
            pending = []
            return
        }
        for tail in tails {
            tail.poll(folder: folder, segments: segments)
            while let chunk = tail.take(final: final) {
                pending.append((tail.track.rawValue, chunk.start, chunk.pcm))
                if final { break }
            }
        }
        // Движок не успевает: старые куски выбрасываем, строка по ходу встречи важнее полноты.
        if pending.count > 4 {
            pending.removeFirst(pending.count - 4)
            live.liveNote = L10n.isRussian ? "Расшифровка по ходу отстаёт — часть кусков пропущена. Полная будет после остановки."
                                           : "The live draft is lagging — some pieces were skipped. The full transcript comes after you stop."
        }
        pump()
    }

    private func pump() {
        guard inFlight == nil, !pending.isEmpty, model.engineStatus == .ready,
              let session = live.transcript.session, recorder != nil else { return }
        let item = pending.removeFirst()
        inFlight = session
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mostik-live-\(UUID().uuidString).wav")
        let settings = model.settings
        Task {
            defer { try? FileManager.default.removeItem(at: url) }
            var text: String?
            if (try? LivePCM.wav(item.pcm).write(to: url)) != nil {
                let result = try? await engine().transcribeLive(path: url.path, language: settings.language,
                                                                 languages: LanguageChoice.request(settings: settings,
                                                                                                   preferred: Locale.preferredLanguages))
                text = result?.rawText.isEmpty == false ? result?.rawText : result?.text
            }
            guard inFlight == session else { return }
            if let text, live.transcript.add(track: item.track, start: item.start, text: text,
                                             end: item.start + Double(item.pcm.count) / 32_000),
               let folder = self.folder {
                saveDraft(folder: folder, final: false)
            }
            inFlight = nil
            pump()
        }
    }

    // MARK: W15 — после расшифровки

    func receiveCaption(_ caption: LiveTranscript.Caption, session: UUID) {
        guard recorder != nil, model.settings.meetingLive.liveTranscript else { return }
        live.transcript.observe(caption, session: session)
    }

    /// Расшифровка готова: звук отрезков «только текст» — тишина; вся встреча такая — аудио
    /// удаляется насовсем, без Корзины (П10 С7, `TextOnlyAudio`). Потом — сжатие звука (REC-8):
    /// только после затирания, потому что затирание пишет нули в WAV на месте.
    /// Черновик по ходу встречи больше не нужен: полная расшифровка его заменяет (GAP-5).
    func transcriptDone(meeting id: String, folder: URL) {
        let purge = TextOnlyRanges.fromManifest(MeetingFolder.readManifest(folder)).map { !$0.spans.isEmpty } ?? false
        let recording = self.folder?.standardizedFileURL == folder.standardizedFileURL
        Task.detached(priority: .utility) {
            if !recording { Self.removeDraft(folder) }
            if purge { TextOnlyAudio.purge(folder) }
            await MainActor.run {
                if purge { self.refreshContinuable(self.model.meetings) }
                self.refreshDrafts(self.model.meetings)
                self.audioStorage.transcriptSettled(folder: folder)
            }
        }
    }

    // MARK: GAP-5 — пауза по питанию и черновик по ходу встречи

    /// Нагрев, энергосбережение или заряд поменялись: живая расшифровка встаёт на паузу или продолжает.
    func powerChanged(_ state: PowerState) {
        let pause = state.livePause
        guard pause != live.livePause else { return }
        live.livePause = pause
        guard recorder != nil, model.settings.meetingLive.liveTranscript else { return }
        AppLog.shared.event("meeting", pause.map { "live draft paused: \($0.rawValue)" } ?? "live draft resumed")
        if pause != nil { pending = [] }
    }

    /// Строки живой расшифровки — в `live-draft.md` папки встречи. `final` — запись остановлена: ещё и в манифест.
    private func saveDraft(folder: URL, final: Bool) {
        let lines = live.transcript.lines.count
        guard lines > 0 || (final && draftPrevious != nil) else { return }
        let text = LiveDraft.markdown(live.transcript, previous: draftPrevious, russian: L10n.isRussian)
        let url = folder.appendingPathComponent(LiveDraft.fileName)
        draftWrite.async {
            guard (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil else { return }
            if final { MeetingFolder.update(folder, ["live_draft": LiveDraft.manifestValue(lines: lines, date: Date())]) }
        }
    }

    nonisolated private static func removeDraft(_ folder: URL) {
        let url = folder.appendingPathComponent(LiveDraft.fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try? FileManager.default.removeItem(at: url)
        MeetingFolder.update(folder, ["live_draft": NSNull()])
    }

    /// Встречи без полной расшифровки, у которых есть черновик, — для «Открыть черновик».
    private func refreshDrafts(_ meetings: [AppModel.MeetingItem]) {
        let failed = meetings.filter { if case .failed = $0.state { return true } else { return false } }
            .map { ($0.id, $0.folder) }
        Task.detached(priority: .utility) {
            let ids = Set(failed.compactMap { id, folder -> String? in
                let exists = FileManager.default.fileExists(atPath: folder.appendingPathComponent(LiveDraft.fileName).path)
                return LiveDraft.isFallback(manifest: MeetingFolder.readManifest(folder), draftExists: exists) ? id : nil
            })
            await MainActor.run { if self.live.drafts != ids { self.live.drafts = ids } }
        }
    }

    // MARK: W16 — продолжить запись

    /// Прежние сегменты встречи и секунда, с которой пойдёт продолжение.
    nonisolated static func continuation(_ folder: URL) -> (segments: [MeetingSegment], offset: Double, started: Any?) {
        let manifest = MeetingFolder.readManifest(folder)
        var segments = MeetingSegment.fromManifest(manifest)
        if segments.isEmpty {
            segments = MeetingWatchdog.Track.allCases
                .map { MeetingSegment(track: $0, file: "\($0.rawValue).wav", offset: 0) }
                .filter { MeetingAudioName.resolve(folder, $0.file) != nil }
        }
        let duration = (manifest?["duration_seconds"] as? Double) ?? (manifest?["duration_seconds"] as? NSNumber)?.doubleValue
        // REC-8: прежние части могли быть сжаты — длительность по файлу в любом формате.
        let offset = MeetingContinuation.baseOffset(segments: segments, seconds: { file in
            MeetingAudioName.resolve(folder, file).flatMap(MeetingAudioReader.seconds)
        }, manifestDuration: duration)
        return (segments, offset, manifest?["started"])
    }

    // MARK: W16 — что можно продолжить

    private func refreshContinuable(_ meetings: [AppModel.MeetingItem]) {
        let recording = isRecording()
        let latest = meetings.max(by: { $0.startedAt < $1.startedAt })?.id
        var result: Set<String> = []
        var expires: Date?
        for meeting in meetings where meeting.state == .done && meeting.id == latest {
            let kept = !model.meetingExtras.audioTrashed.contains(meeting.id)
            let hasAudio = !MeetingFolder.audioFiles(meeting.folder).isEmpty
            let ended = meeting.startedAt.addingTimeInterval(meeting.duration)
            if MeetingContinuation.allowed(recording: recording, audioKept: kept, hasAudio: hasAudio,
                                           latest: true, endedAt: ended) {
                result.insert(meeting.id)
                expires = ended.addingTimeInterval(MeetingContinuation.window)
            }
        }
        if live.continuable != result { live.continuable = result }
        // Окно закрывается само, даже если список встреч больше не меняется.
        if let expires {
            DispatchQueue.main.asyncAfter(deadline: .now() + max(1, expires.timeIntervalSinceNow) + 1) { [weak self] in
                guard let self else { return }
                self.refreshContinuable(self.model.meetings)
            }
        }
    }

    // MARK: W17 — реплики и ремонт

    func showTurns(_ id: String) {
        shownMeeting = id
        transcriptsChanged(model.meetingTranscripts)
    }

    private func transcriptsChanged(_ transcripts: [String: [AppModel.TranscriptLine]]) {
        guard let id = shownMeeting, let lines = transcripts[id], seen[id] != lines,
              let folder = model.meetings.first(where: { $0.id == id })?.folder else { return }
        seen[id] = lines
        let url = folder.appendingPathComponent("transcript.json")
        Task.detached(priority: .utility) {
            let turns = (try? Data(contentsOf: url)).map(TurnRef.parse) ?? []
            await MainActor.run { if self.seen[id] == lines { self.live.turns[id] = turns } }
        }
    }

    /// Ответ правки говорящих несёт глубину отмены — кнопка «Отменить» видна сразу.
    private func noteUndo(_ meeting: String, _ reply: [String: JSONValue]) {
        if let depth = reply["undo"]?.doubleValue { model.meetingSpeakers.undo[meeting] = Int(depth) }
    }

    private func edit(_ meeting: String, _ action: @escaping (EngineClient, URL) async throws -> String) {
        guard let folder = model.meetings.first(where: { $0.id == meeting })?.folder else { return }
        live.repairNote[meeting] = nil
        Task {
            do {
                live.repairNote[meeting] = try await action(engine(), folder)
            } catch {
                live.repairNote[meeting] = error.localizedDescription
            }
            model.meetingTranscripts[meeting] = AppController.parseTranscript(json: folder.appendingPathComponent("transcript.json"))
        }
    }

    // MARK: W17, W18 — прослушать

    private func play(_ meeting: String, start: Double, end: Double, track: String?) {
        guard let folder = model.meetings.first(where: { $0.id == meeting })?.folder else { return }
        let tracks: [MeetingWatchdog.Track] = track.flatMap(MeetingWatchdog.Track.init(rawValue:)).map { [$0] }
            ?? MeetingWatchdog.Track.allCases
        let from = max(0, start - 0.3)
        pauseMeetingPlayer()
        Task.detached(priority: .userInitiated) {
            var segments = MeetingSegment.fromManifest(MeetingFolder.readManifest(folder))
            if segments.isEmpty {
                segments = MeetingWatchdog.Track.allCases.map { MeetingSegment(track: $0, file: "\($0.rawValue).wav", offset: 0) }
            }
            // REC-2: время реплики — на шкале системной дорожки; mic.wav читается по своей шкале.
            let sync = TrackSyncMap.load(folder: folder)
            let parts = tracks.map { track -> Data in
                let map = track == .mic ? sync : nil
                return MeetingAudioFiles.snippet(folder: folder, segments: segments, tracks: [track],
                                                 start: map?.micTime(from) ?? from, end: map?.micTime(end) ?? end)
            }
            let pcm = parts.count == 1 ? parts[0] : LivePCM.mix(parts)
            await MainActor.run {
                if self.player.play(pcm: pcm) {
                    self.live.playing = MeetingLiveModel.Playing(meeting: meeting, start: from, end: end)
                } else {
                    self.live.repairNote[meeting] = L10n.isRussian ? "Звука этого места нет — аудио удалено или в Корзине."
                                                                   : "No audio for this moment — it was deleted or moved to the Trash."
                }
            }
        }
    }

    // MARK: Проигрыватель встречи

    private func wirePlayer() {
        meetingPlayer.onTick = { [weak self] position in self?.playerMoved(position) }
        meetingPlayer.onStop = { [weak self] in self?.syncPlayer() }
        live.onPlayerPrepare = { [weak self] meeting in self?.preparePlayer(meeting) }
        live.onPlayerPlay = { [weak self] meeting, from in self?.playMeeting(meeting, from: from) }
        live.onPlayerPause = { [weak self] in self?.pauseMeetingPlayer() }
        live.onPlayerSkip = { [weak self] seconds in self?.meetingPlayer.skip(by: seconds); self?.syncPlayer() }
        live.onPlayerSeek = { [weak self] seconds in self?.meetingPlayer.seek(to: seconds); self?.syncPlayer() }
        live.onPlayerRate = { [weak self] rate in
            self?.meetingPlayer.rate = rate
            self?.live.player?.rate = rate
        }
        live.onPlayerClose = { [weak self] meeting in
            guard let self, self.live.player?.meeting == meeting else { return }
            self.meetingPlayer.unload()
            self.live.player = nil
            self.live.playerLine = nil
            self.live.playerClock.position = 0
        }
    }

    /// Открыть звук встречи: есть — полоса проигрывателя с позицией 0, нет — `playerAudio` = 0.
    @discardableResult
    private func preparePlayer(_ meeting: String) -> Bool {
        guard let folder = model.meetings.first(where: { $0.id == meeting })?.folder else { return false }
        if live.player?.meeting == meeting, meetingPlayer.folder == folder { return true }
        do {
            let duration = try meetingPlayer.load(folder: folder,
                                                  segments: MeetingSegment.fromManifest(MeetingFolder.readManifest(folder)))
            meetingPlayer.rate = live.player?.rate ?? 1
            live.playerAudio[meeting] = duration
            live.player = MeetingLiveModel.Player(meeting: meeting, duration: duration, playing: false, rate: meetingPlayer.rate)
            live.playerClock.position = 0
            live.playerLine = nil
            return true
        } catch {
            live.playerAudio[meeting] = 0
            if live.player?.meeting == meeting { live.player = nil }
            return false
        }
    }

    private func playMeeting(_ meeting: String, from: Double?) {
        guard preparePlayer(meeting) else { return }
        player.stop()  // прослушивание реплики замолкает
        meetingPlayer.play(from: from)
        syncPlayer()
        playerMoved(meetingPlayer.position)
    }

    private func pauseMeetingPlayer() {
        meetingPlayer.pause()
        syncPlayer()
    }

    private func syncPlayer() {
        guard var state = live.player else { return }
        state.playing = meetingPlayer.isPlaying
        if live.player != state { live.player = state }
        live.playerClock.position = meetingPlayer.position
    }

    private func playerMoved(_ position: Double) {
        live.playerClock.position = position
        guard let meeting = live.player?.meeting else { return }
        let lines = model.meetingTranscripts[meeting] ?? []
        let line = MeetingPlayback.line(at: position, starts: lines.map { ($0.id, $0.isMark ? nil : $0.start) })
        if live.playerLine != line { live.playerLine = line }
    }

    // MARK: W20 — черновик письма

    /// Черновик в почтовом клиенте по умолчанию через `mailto:` — письмо открывается, но не отправляется.
    private func draftWarning(_ meeting: UpcomingMeeting) {
        let shared = ConsentWarning.sharedWithAI(model.settings, agentConnected: model.agentTools.agentAccess)
        let warning = ConsentWarning.text(custom: model.settings.meetingLive.warningText, russian: L10n.isRussian,
                                          sharedWithAI: shared)
        guard let url = ConsentWarning.mailto(emails: meeting.emails, title: meeting.title, start: meeting.start,
                                              warning: warning, russian: L10n.isRussian) else { return }
        NSWorkspace.shared.open(url)
    }
}
