import AppKit
import Combine
import Darwin
import Foundation
import MostikCore
import MostikKit
import MostikUI
import SwiftUI

/// Папка встречи и всё, что вокруг неё (M10–M13, W2, W9, W11, W13, W14). Решения — в MostikCore
/// (`MeetingFolder`, `MeetingWatchdog`, `MeetingHook`, …), здесь только платформа: файлы, процессы, таймеры.
@MainActor
final class MeetingFolderController {
    private let model: AppModel
    private let paths: MostikPaths
    private let engine: () -> EngineClient
    private var extras: MeetingExtrasModel { model.meetingExtras }

    /// Перечитать список встреч с диска (`AppController.loadMeetings`).
    var reloadMeetings: () -> Void = {}
    /// Начать и остановить запись (`AppController.startMeeting` / `stopMeeting`).
    var startMeeting: (_ sensitive: Bool) -> Void = { _ in }
    var stopMeeting: () -> Void = {}
    var activeRecordingID: () -> String? = { nil }
    /// Пометка M1 в текущую секунду записи.
    var addMark: (String) -> Void = { _ in }
    /// Секунды записи без пауз и пауза сейчас — часы встречи живут в `AppController`.
    var recordingClock: () -> (elapsed: Double, paused: Bool) = { (0, false) }
    /// Поставить брошенную встречу в очередь расшифровки (M12).
    var enqueue: (_ folder: URL, _ title: String?) -> Void = { _, _ in }

    // Запись.
    private var recorder: MeetingRecorder?
    private var lastRecordingStart: Date?

    private var suppressRecordingPrompts: Bool {
        MeetingReminder.suppressPrompt(recording: activeRecordingID() != nil || recorder != nil,
                                      lastStart: lastRecordingStart, now: Date())
    }
    private var folder: URL?
    private var watchdog: MeetingWatchdog?
    /// Звук каждой дорожки на всей встрече (REC-3) и когда его последний раз кормили.
    private var levelWatch: MeetingLevelWatch?
    private var levelFedAt: Double = 0
    /// Bundle id звонка с последнего опроса детектора (`MeetingDetector.currentCallBundleID`).
    var callBundle: () -> String? = { nil }
    private var autoStop = MeetingAutoStop()
    /// Время события календаря, по которому идёт запись: по нему видно, подходит ли встреча к концу.
    private var eventTime: (start: Date, end: Date)?
    // Надёжность записи (ревью 2026-12-21): GAP-4, два звонка, VKS-2 после старта, REC-6.
    private var reminders = RecordingReminders()
    private var disk = DiskSpacePolicy()
    private var diskCheckedAt: Double = 0
    private var multiCalls = CallConcurrency.Watch()
    /// Сколько звонков держат микрофон (`MeetingDetector.currentCallCount`).
    var callCount: () -> Int = { 0 }
    /// Повторное сопоставление с календарём первые пять минут; nil — не нужно (продолжение, комната) или
    /// человек уже решил сам. `priors` — прежние записи того же дня (`CalendarRepeat`), `callIDs` — коды
    /// звонка, увиденные за запись (`call_ids` манифеста).
    private var rematch: (state: CalendarRematch.State, lastProbe: Double?, probing: Bool,
                          priors: [CalendarRepeat.Prior], callIDs: Set<String>)?
    /// Событие идущей записи сменилось (`AppController.meetingEvent`): nil — снято. `settled` — решено
    /// человеком или исправлено: при остановке событие по времени заново не подбирается.
    var onCalendarEventChanged: (_ event: CalendarEvent?, _ settled: Bool) -> Void = { _, _ in }
    /// Название или событие встречи поменялись — движок обновит `meeting.md` и название в `transcript.json`.
    var titleChanged: (_ folder: URL) -> Void = { _ in }
    /// Коды звонка идущей записи — защита от чужого события при остановке (`AppController.stopMeeting`).
    private(set) var currentCallIDs: Set<CalendarMatch.CallID> = []
    /// События дня для «Выбрать событие…», по id встречи.
    private var eventChoices: [String: [CalendarEvent]] = [:]
    /// Продолжить встречу в той же папке (W16, `AppController.startMeeting(continuing:)`).
    var continueMeeting: (AppModel.MeetingItem) -> Void = { _ in }
    /// Звонок держит микрофон прямо сейчас (синхронный опрос детектора) — для REC-6 при запуске.
    var callActiveNow: () -> Bool = { false }
    /// Упавшая посреди звонка запись, которую предложили продолжить (REC-6). `accepted` — нажали
    /// «Продолжить запись», но запись ещё не началась: состояние живёт до `recordingStarted` этой папки,
    /// а не начавшийся старт ведёт к отказу (`resumeStartFailed`, `MeetingResume.startTimeout`).
    private var pendingResume: (folder: URL, title: String?, accepted: Bool)?
    private var tickTimer: Timer?
    private var restarting: Set<MeetingWatchdog.Track> = []
    // Предложение записать (W14).
    private var call = CallSuggestion()
    private var callTimer: Timer?
    private var telemostWatch: Task<Void, Never>?
    // Календарь (M13, W2).
    private let calendar = CalendarSource.shared
    private var calendarTimer: Timer?
    private var remindersShown: Set<String> = []
    // Встречи, по которым уже прочитаны манифест и метрики.
    private var known: [String: AppModel.MeetingState] = [:]
    private var metricsLoaded: Set<String> = []
    private var recovered = false
    private var panel: NSPanel?
    private var cancellables: Set<AnyCancellable> = []

    /// Отпечаток команды хука (П10 С3): связка ключей, служба `app.mostik.mac.hooks`.
    let hookStore: HookDigestStore
    /// Дописать отложенное сохранение Настроек и отпечаток команды хука до проверки доверия.
    var flushSettings: () -> Void = {}
    /// Узнали что-то о разрешении на звук системы — обновить «Доступ» и «Проверку».
    var permissionsChanged: () -> Void = {}

    init(model: AppModel, paths: MostikPaths, engine: @escaping () -> EngineClient, hookStore: HookDigestStore) {
        self.model = model
        self.paths = paths
        self.engine = engine
        self.hookStore = hookStore
        extras.prep = Self.loadPrep(prepURL)
        extras.telemostSummaryHabit = UserDefaults.standard.bool(forKey: Self.telemostHabitKey)
        wireIntents()
        model.$meetings
            .receive(on: DispatchQueue.main)
            .sink { [weak self] meetings in self?.meetingsChanged(meetings) }
            .store(in: &cancellables)
        extras.$prompt
            .receive(on: DispatchQueue.main)
            .sink { [weak self] prompt in self?.showPanel(prompt != nil) }
            .store(in: &cancellables)
        calendarTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.calendarTick() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated { self?.calendarTick() }
        }
    }

    private var prepURL: URL { paths.root.appendingPathComponent("meeting-prep.json") }
    /// П10 р5 Р5-3л: журнал хука — в `~/Library/Logs/Mostik/` с ротацией (`MeetingHookLog`).
    private var hookLog: URL { MostikLogPaths.standard.meetingHooks }

    private func appendHookLog(_ entry: String) {
        MeetingHookLog.append(entry, to: hookLog, legacy: paths.legacyLogs.appendingPathComponent("meeting-hooks.log"))
    }
    private var language: String { L10n.isRussian ? "ru" : "en" }

    private func wireIntents() {
        extras.onRecordNow = { [weak self] in
            self?.extras.prompt = nil
            self?.startMeeting(false)
        }
        extras.onRecordLocal = { [weak self] in
            self?.extras.prompt = nil
            self?.startMeeting(true)
        }
        extras.onDismissPrompt = { [weak self] in self?.dismissPrompt() }
        extras.onResumeRecording = { [weak self] in self?.acceptResume() }
        extras.onOpenSystemAudio = { Permissions.requestSystemAudio() }
        extras.onOpenScreenSettings = { Permissions.openScreenCapture() }
        extras.onCancelAutoStop = { [weak self] in
            self?.autoStop.cancel()
            self?.extras.prompt = nil
        }
        // Тот же путь, что автоостановка по истечении отсчёта и «Завершить» в меню: `AppController.stopMeeting`.
        extras.onFinishNow = { [weak self] in
            self?.extras.prompt = nil
            self?.stopMeeting()
        }
        extras.onJoin = { [weak self] link in
            guard let url = URL(string: link), ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { return }
            NSWorkspace.shared.open(url)
            // Подключился — напоминание своё отработало и уходит.
            if case .reminder? = self?.extras.prompt { self?.dismissPrompt() }
        }
        extras.onUseAgendaItem = { [weak self] item in
            self?.addMark(item)
            self?.extras.agendaUsed.insert(item)
        }
        extras.onSetPrep = { [weak self] id, text in self?.setPrep(id, text) }
        extras.onSetSensitive = { [weak self] id, value in self?.setSensitive(id, value) }
        extras.onExportClip = { [weak self] id, lines in self?.exportClip(id, lines) }
        extras.onRevealClip = { url in NSWorkspace.shared.activateFileViewerSelecting([url]) }
        extras.onRenameMeeting = { [weak self] id, title in self?.renameMeeting(id, title) }
        extras.onAnswerCalendarSuggestion = { [weak self] id, accept in self?.answerSuggestion(id, accept: accept) }
        extras.onDetachCalendarEvent = { [weak self] id in self?.detachEvent(id) }
        extras.onLoadEventChoices = { [weak self] id in self?.loadEventChoices(id) }
        extras.onChooseCalendarEvent = { [weak self] id, eventID in self?.attachEvent(id, eventID: eventID) }
    }

    // MARK: M10 — миграция старых встреч, M12 — восстановление

    /// На каждом запуске движка: старые папки получают манифест и `meeting.md`, затем список перечитывается.
    /// Первый раз за запуск приложения — ещё и дорасшифровка брошенных встреч (M12).
    func migrate() async {
        do {
            let reply = try await engine().meetingsMigrate(root: paths.meetings)
            if (reply["migrated"]?.doubleValue ?? 0) > 0 { reloadMeetings() }
        } catch {
            NSLog("Mostik meetings_migrate: \(LogLine.diagnostic(error.localizedDescription))")
        }
        if !recovered {
            recovered = true
            await recover()
        }
    }

    /// Встречи, которые приложение бросило (упало посреди записи или до конца расшифровки), — в очередь.
    private func recover() async {
        let root = paths.meetings
        let current = activeRecordingID()
        let scan = await Task.detached(priority: .utility) { () -> ([(URL, MeetingRecovery.Decision, String?)], [MeetingResume.Candidate]) in
            let fm = FileManager.default
            let folders = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
            var candidates: [MeetingResume.Candidate] = []
            let plans = folders.compactMap { folder -> (URL, MeetingRecovery.Decision, String?)? in
                let summary = MeetingFolder.summary(folder)
                var lastWrite = Date.distantPast
                let hasAudio = MeetingFolder.audioFiles(folder).contains { name in
                    let attributes = try? fm.attributesOfItem(atPath: folder.appendingPathComponent(name).path)
                    if let modified = attributes?[.modificationDate] as? Date { lastWrite = max(lastWrite, modified) }
                    return (attributes?[.size] as? Int ?? 0) > 44
                }
                // REC-6: когда звук писался последний раз — по самому свежему файлу дорожки.
                if let summary {
                    let room = MeetingFolder.readManifest(folder)?["capture_mode"] as? String == "room"
                    candidates.append(.init(id: folder.lastPathComponent, crashed: summary.recording == "recording",
                                            hasAudio: hasAudio, audioKept: summary.audioKept, inRoom: room, lastWrite: lastWrite))
                }
                let hasTranscript = fm.fileExists(atPath: folder.appendingPathComponent("transcript.json").path)
                let decision = MeetingRecovery.decide(summary: summary, hasAudio: hasAudio, hasTranscript: hasTranscript,
                                                      isRecordingNow: folder.lastPathComponent == current)
                return decision == .none ? nil : (folder, decision, summary?.title)
            }
            return (plans, candidates)
        }.value
        let plans = scan.0
        // REC-6: упала посреди звонка, а звонок ещё идёт — спросить «Продолжить запись?» вместо расшифровки.
        let resumeID = MeetingResume.pick(scan.1, callActive: callActiveNow(), recordingNow: activeRecordingID() != nil, now: Date())
        for (folder, decision, title) in plans {
            guard folder.lastPathComponent != activeRecordingID() else { continue }
            if folder.lastPathComponent == resumeID, case .transcribe(markIncomplete: true) = decision {
                offerResume(folder: folder, title: title)
                continue
            }
            switch decision {
            case .none:
                break
            case let .transcribe(markIncomplete):
                if markIncomplete { MeetingFolder.update(folder, ["recording": ["status": "incomplete"]]) }
                extras.recordingStatus[folder.lastPathComponent] = markIncomplete ? "incomplete" : nil
                enqueue(folder, title)
            case let .giveUp(markIncomplete):
                var patch: [String: Any] = [:]
                if markIncomplete { patch["recording"] = ["status": "incomplete"] }
                let transcript = MeetingFolder.summary(folder)?.transcript
                if transcript != "done" {
                    patch["transcript"] = ["status": "failed", "error": L("Не удалось дорасшифровать после сбоя",
                                                                         "Could not finish transcribing after a crash")]
                }
                if !patch.isEmpty { MeetingFolder.update(folder, patch) }
                if markIncomplete { extras.recordingStatus[folder.lastPathComponent] = "incomplete" }
            }
        }
        // П10 С7: «только текст» — звук стирается и после окончательного сбоя расшифровки (giveUp),
        // и у встреч, где до этого не дошло (упали между расшифровкой и обнулением). Те, что
        // поставлены в очередь, обнулятся после расшифровки — звук ей ещё нужен.
        let queued = Set(plans.compactMap { plan -> String? in
            if case .transcribe = plan.1 { return plan.0.lastPathComponent } else { return nil }
        })  // упавшая запись, которую предложили продолжить, тоже «transcribe» — её звук не трогаем
        await Task.detached(priority: .utility) {
            let fm = FileManager.default
            let folders = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
            for folder in folders where folder.lastPathComponent != current && !queued.contains(folder.lastPathComponent) {
                if TextOnlyAudio.needsPurge(MeetingFolder.readManifest(folder)) { TextOnlyAudio.purge(folder) }
            }
        }.value
    }

    // MARK: запись (M12, M13, W2)

    /// `sensitive` — запись начата кнопкой «Локально»: флаг уходит в манифест первой же записью,
    /// до кадров, хуков и расшифровки. Ложь флаг не снимает (продолжение помеченной встречи).
    func recordingStarted(folder: URL, recorder: MeetingRecorder, calendar: CalendarRematch.State = .none, started: Date,
                          sensitive: Bool = false, callIDs: Set<CalendarMatch.CallID> = [],
                          priors: [CalendarRepeat.Prior] = [], rematch: Bool = false) {
        self.recorder = recorder
        reminders = RecordingReminders()
        disk = DiskSpacePolicy()
        diskCheckedAt = 0
        multiCalls = CallConcurrency.Watch()
        currentCallIDs = callIDs
        let callKeys = Set(CalendarRepeat.keys(callIDs))
        self.rematch = rematch && !recorder.inRoom ? (calendar, nil, false, priors, callKeys) : nil
        // Событие ставится, только если выбор уверен; вопрос «Это …?» ничего от события не пишет.
        let event: CalendarEvent? = { if case let .attached(event, _) = calendar { return event } else { return nil } }()
        let match = calendar.method
        if let pending = pendingResume, pending.folder == folder {
            // REC-6: продолжение началось — только теперь упавшая встреча считается продолженной.
            pendingResume = nil
            MeetingFolder.update(folder, ["recording": ["resumed_after_crash": true]])
        }

        lastRecordingStart = started
        self.folder = folder
        watchdog = MeetingWatchdog(startedAt: started.timeIntervalSince1970, tracks: recorder.tracks)
        levelWatch = MeetingLevelWatch(tracks: recorder.tracks)
        levelFedAt = started.timeIntervalSince1970
        extras.trackAlerts = [:]
        // Tap на процессы звонка не собрался — дорожка уже глобальная: записать в манифест.
        recorder.onSystemCaptureChanged = { [weak self, weak recorder] in
            MainActor.assumeIsolated {
                guard let self, let recorder, self.recorder === recorder, let folder = self.folder else { return }
                AppLog.shared.event("meeting", "system capture: \(recorder.systemCapture.mode.rawValue) (\(recorder.systemCapture.reason?.rawValue ?? "-"))")
                MeetingFolder.update(folder, ["recording": ["system_capture": Self.captureValue(recorder)]])
            }
        }
        autoStop = MeetingAutoStop()
        eventTime = event.map { ($0.start, $0.end) }
        let upcoming = event.map(UpcomingMeeting.init(event:))
        extras.agenda = upcoming?.agenda ?? []
        extras.agendaUsed = []
        if case .autoStop? = extras.prompt {} else { extras.prompt = nil }
        model.meetingSuggestion = nil
        if let event { remindersShown.insert(event.id) }

        var patch: [String: Any] = [
            "started": MeetingFolder.iso(started),
            "recording": ["status": "recording", "started_at": MeetingFolder.iso(started),
                          "segments": recorder.segments.map(\.manifestValue)],
        ]
        if !recorder.inRoom, let app = call.app { patch["app"] = app }
        if !recorder.inRoom {
            patch["recording"] = (patch["recording"] as? [String: Any] ?? [:])
                .merging(["system_capture": Self.captureValue(recorder)]) { $1 }
            AppLog.shared.event("meeting", "system capture: \(recorder.systemCapture.mode.rawValue) (\(recorder.systemCapture.reason?.rawValue ?? "-"))")
        }
        if sensitive {
            patch["sensitive"] = true
            extras.sensitive.insert(folder.lastPathComponent)
        }
        if let event {
            if !event.title.isEmpty { patch["title"] = event.title; patch["title_source"] = "calendar" }
            patch["calendar"] = CalendarRematch.calendarValue(event, match: match)
            if !event.others.isEmpty { patch["attendees"] = event.others.map { ["name": $0, "self": false] } }
            if let upcoming, !upcoming.agenda.isEmpty { patch["agenda"] = upcoming.agenda }
            extras.links[folder.lastPathComponent] = event.link
        }
        if case let .suggested(suggested) = calendar {
            patch["calendar_suggestion"] = CalendarRematch.suggestionValue(suggested)
            AppLog.shared.event("meeting", "calendar: event already recorded earlier today, asking instead of applying")
        }
        if !callKeys.isEmpty { patch["call_ids"] = callKeys.sorted() }
        writeCalendarPatch(folder, patch)
        // W2: заметка до встречи и повестка — в `notes.md` до первого слова.
        let prep = event.flatMap { extras.prep[$0.id] } ?? ""
        let title = event?.title.isEmpty == false ? event!.title : L("Встреча", "Meeting")
        Self.writeNotesIfEmpty(folder.appendingPathComponent("notes.md"),
                               MeetingNotes.render(title: title, agenda: upcoming?.agenda ?? [], prep: prep, language: language))
        if let event, extras.prep[event.id] != nil { setPrep(event.id, "") }

        tickTimer?.invalidate()
        tickTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    /// Мак засыпает: сторож не считает сон остановкой дорожек (иначе после пробуждения он
    /// перезапустил бы обе и списал попытки из лимита на всю встречу).
    private var sleeping = false

    func systemWillSleep() { sleeping = true }

    /// Сколько секунд после пробуждения дорожкам дают вернуться без перезапуска: устройства
    /// и снятие паузы (1,5 с в `AppController`) приходят не сразу, а обычный срок сторожа короче.
    static let wakeGrace: Double = 12

    /// После пробуждения у дорожек новый срок на первый буфер; не вернутся — обычный перезапуск.
    func systemDidWake() {
        sleeping = false
        guard let recorder, var watchdog else { return }
        let now = Date().timeIntervalSince1970 + Self.wakeGrace
        for track in recorder.tracks { watchdog.restarted(track, at: now) }
        self.watchdog = watchdog
    }

    /// Раз в секунду: сторож дорожек и автоостановка.
    private func tick() {
        guard !sleeping, let recorder, let folder, var watchdog else { return }
        let now = Date().timeIntervalSince1970
        let polled = recorder.poll()
        let heardBefore = watchdog.systemHeard
        for (track, at) in polled.lastBuffer { watchdog.buffer(track, at: at, level: polled.peaks[track] ?? 0) }
        if watchdog.systemHeard, !heardBefore {
            // Собеседников слышно — разрешение на звук системы точно есть.
            Permissions.systemAudioGranted = true
            Permissions.systemAudioSilent = false
            if case .systemAudioMissing? = extras.prompt { extras.prompt = nil }
            permissionsChanged()
        }
        let clock = recordingClock()
        // Звука системы ждём, пока он ни разу не подтверждался, и на любом звонке.
        let actions = watchdog.tick(at: now, paused: clock.paused,
                                    systemExpected: !Permissions.systemAudioGranted || call.app != nil,
                                    restarting: restarting)
        for action in actions {
            switch action {
            case let .restart(track, attempt):
                restarting.insert(track)
                let offset = clock.elapsed
                Task {
                    await Task.detached(priority: .userInitiated) {
                        do {
                            try recorder.restart(track, offset: offset)
                            NSLog("Mostik meeting: \(track.rawValue) restarted (\(attempt))")
                        } catch {
                            NSLog("Mostik meeting: \(track.rawValue) restart failed: \(LogLine.diagnostic(error.localizedDescription))")
                        }
                    }.value
                    guard self.recorder === recorder, self.tickTimer != nil else { return }
                    self.restarting.remove(track)
                    self.watchdog?.restarted(track, at: Date().timeIntervalSince1970)
                    var recording = self.watchdog?.manifestRestarts ?? [:]
                    recording["segments"] = recorder.segments.map(\.manifestValue)
                    MeetingFolder.update(folder, ["recording": recording])
                }
            case let .giveUp(track):
                MeetingFolder.update(folder, ["recording": ["gave_up": watchdog.gaveUp.map(\.rawValue).sorted()]])
                warn(L("Дорожка «\(Self.trackName(track))» не пишется", "The \(Self.trackName(track)) track is not recording"),
                     L("Mostik перезапускал её трижды — не помогло. Остальное записывается; встреча будет помечена неполной.",
                       "Restarted it three times without luck. The rest keeps recording; the meeting will be marked incomplete."))
            case .warnSystemSilent:
                MeetingFolder.update(folder, ["recording": ["warnings": ["system_silent"]]])
                Permissions.systemAudioSilent = true
                permissionsChanged()
                if case .autoStop? = extras.prompt { break }
                extras.prompt = .systemAudioMissing
            case .warnNoAudio:
                MeetingFolder.update(folder, ["recording": ["warnings": ["no_audio"]]])
                warn(L("Не слышно звука", "No sound"),
                     L("За 10 секунд ни микрофон, ни звук звонка ничего не уловили. Проверьте устройство ввода и громкость.",
                       "Neither the microphone nor the call audio picked anything up in 10 seconds. Check the input device and volume."))
            }
        }
        self.watchdog = watchdog
        watchLevels(recorder: recorder, folder: folder, stats: polled.stats, now: now, paused: clock.paused, elapsed: clock.elapsed)
        guardRecording(recorder: recorder, folder: folder, now: now, elapsed: clock.elapsed)
        guard self.recorder === recorder, !recorder.inRoom else { return }
        switch autoStop.update(now: now, eventStart: eventTime?.start.timeIntervalSince1970,
                               eventEnd: eventTime?.end.timeIntervalSince1970, callActive: call.app != nil) {
        case .none: break
        case let .started(deadline): extras.prompt = .autoStop(deadline: Date(timeIntervalSince1970: deadline))
        case .resumed: if case .autoStop? = extras.prompt { extras.prompt = nil }
        case .stop:
            extras.prompt = nil
            stopMeeting()
        }
    }

    /// REC-3: звук каждой дорожки — предупреждение посреди встречи и снятие, когда звук вернулся;
    /// REC-5: tap на процессы звонка молчит — переход на глобальный.
    private func watchLevels(recorder: MeetingRecorder, folder: URL, stats: [MeetingWatchdog.Track: TrackLevelStats],
                             now: Double, paused: Bool, elapsed: Double) {
        let seconds = min(5, max(0, now - levelFedAt))
        levelFedAt = now
        guard !paused, var watch = levelWatch else { return }
        let callActive = call.app != nil
        let events = watch.feed(stats, seconds: seconds, callActive: callActive)
        levelWatch = watch
        for event in events {
            switch event {
            case let .alert(track, alert):
                AppLog.shared.event("meeting", "level alert: \(track.rawValue) \(alert.rawValue)")
                // REC-3: в манифест сразу — итог `quality` пишется только при остановке, а запись может упасть.
                MeetingFolder.update(folder, MeetingAlertLog.patch(manifest: MeetingFolder.readManifest(folder), track: track,
                                                                   name: alert.rawValue, at: elapsed))
                extras.trackAlerts[track] = alert
                warn(MeetingLevelText.title(alert), MeetingLevelText.detail(alert))
            case let .recovered(track, alert):
                AppLog.shared.event("meeting", "level recovered: \(track.rawValue) \(alert.rawValue)")
                extras.trackAlerts[track] = nil
                if case .warning(let title, _)? = extras.prompt, title == MeetingLevelText.title(alert) { extras.prompt = nil }
            }
        }
        guard !recorder.inRoom, !restarting.contains(.system) else { return }
        var capture = recorder.systemCapture
        guard capture.mode == .process else { return }
        // Звонок перешёл в другое приложение — tap на прежнее слышит не тот звонок, а его звук не даст
        // сработать переходу по тишине: сразу на глобальный.
        if let changed = recorder.captureSwitchForCallChange(currentBundle: callBundle()) {
            capture = changed.fallback
            AppLog.shared.event("meeting", "call moved to another app, switching to the global tap")
        } else if multiCalls.feed(count: callCount(), at: now), let multi = recorder.captureSwitchForMultipleCalls() {
            capture = multi.fallback
            AppLog.shared.event("meeting", "second call detected, switching to the global tap")
        } else if capture.shouldSwitch(elapsed: watch.clock, heard: watch.heard(.system),
                                       quietFor: watch.secondsSinceAudible(.system) ?? watch.clock, callActive: callActive) {
            AppLog.shared.event("meeting", "call process tap silent, switching to the global tap")
        } else {
            return
        }
        restarting.insert(.system)
        Task {
            await Task.detached(priority: .userInitiated) {
                do { try recorder.switchSystemToGlobal(capture, offset: elapsed) }
                catch { NSLog("Mostik meeting: global tap switch failed: \(LogLine.diagnostic(error.localizedDescription))") }
            }.value
            guard self.recorder === recorder, self.tickTimer != nil else { return }
            self.restarting.remove(.system)
            self.watchdog?.restarted(.system, at: Date().timeIntervalSince1970)
            self.watchdog?.rearmSystemSilent()
            MeetingFolder.update(folder, ["recording": ["system_capture": Self.captureValue(recorder),
                                                        "segments": recorder.segments.map(\.manifestValue)]])
        }
    }

    /// `recording.system_capture`: tap на процессы звонка или глобальный, почему и на какие процессы.
    private static func captureValue(_ recorder: MeetingRecorder) -> [String: Any] {
        let capture = recorder.systemCapture
        let processes = recorder.systemCaptureProcesses
        return CallAudioScope.manifestValue(mode: capture.mode, reason: capture.reason, family: processes.family,
                                            processes: capture.mode == .process || capture.switchedAt != nil ? processes.bundles : [],
                                            switchedAt: capture.switchedAt)
    }

    private func warn(_ title: String, _ detail: String) {
        if case .autoStop? = extras.prompt { return }
        extras.prompt = .warning(title: title, detail: detail)
    }

    private static func trackName(_ track: MeetingWatchdog.Track) -> String {
        switch track {
        case .mic: return L("микрофон", "microphone")
        case .system: return L("звук звонка", "call audio")
        }
    }

    func stopWatchingTracks() {
        tickTimer?.invalidate()
        tickTimer = nil
        restarting.removeAll()
    }

    /// Запись остановлена: итог сторожа, конец и длительность — в манифест до команды движку.
    func recordingStopped(folder: URL, ended: Date, duration: Double) {
        stopWatchingTracks()
        // REC-6: продолжение упавшей записи — между падением и продолжением звука нет: «incomplete».
        let status = MeetingResume.stoppedStatus(watchdog: watchdog?.status,
                                                 recording: MeetingFolder.readManifest(folder)?["recording"] as? [String: Any])
        var recording = watchdog?.manifestRestarts ?? [:]
        recording["status"] = status
        recording["ended_at"] = MeetingFolder.iso(ended)
        if let recorder { recording["segments"] = recorder.segments.map(\.manifestValue) }
        // REC-3: у продолженной встречи итог прежних частей не затирается, а складывается с этой.
        if let levelWatch {
            let previous = (MeetingFolder.readManifest(folder)?["recording"] as? [String: Any])?["quality"] as? [String: Any]
            recording["quality"] = MeetingQualityHistory.combine(previous: previous, current: levelWatch.manifestValue)
        }
        if let drops = recorder?.writeDrops, !drops.isEmpty { recording["write_drops"] = drops }
        if let recorder, !recorder.inRoom { recording["system_capture"] = Self.captureValue(recorder) }
        MeetingFolder.update(folder, ["recording": recording, "ended": MeetingFolder.iso(ended),
                                      "duration_seconds": (duration * 10).rounded() / 10,
                                      "transcript": ["status": "pending"]])
        if status != "complete" { extras.recordingStatus[folder.lastPathComponent] = status }
        recorder = nil
        self.folder = nil
        watchdog = nil
        levelWatch = nil
        rematch = nil
        currentCallIDs = []
        extras.trackAlerts = [:]
        eventTime = nil
        extras.agenda = []
        extras.agendaUsed = []
        switch extras.prompt {
        case .autoStop?, .warning?, .systemAudioMissing?: extras.prompt = nil
        default: break
        }
    }

    // MARK: GAP-4, VKS-2 — напоминания, место на диске, событие календаря после старта

    /// Раз в тик записи: напоминания о долгой записи и тишине, место на диске раз в минуту,
    /// повторное сопоставление с календарём первые пять минут.
    private func guardRecording(recorder: MeetingRecorder, folder: URL, now: Double, elapsed: Double) {
        if let levelWatch {
            for event in reminders.update(elapsed: elapsed, quietFor: levelWatch.allQuietFor) {
                AppLog.shared.event("meeting", "reminder: \(event)")
                warn(RecordingLimitText.title(event), RecordingLimitText.detail(event))
            }
        }
        if now - diskCheckedAt >= DiskSpacePolicy.checkEvery {
            diskCheckedAt = now
            let tracks = recorder.tracks.count
            Task { [weak self] in
                let free = await Task.detached(priority: .utility) { Self.freeSpace(folder) }.value
                guard let self, self.recorder === recorder else { return }
                self.diskChecked(free: free, tracks: tracks, folder: folder, drops: recorder.writeDrops)
            }
        }
        rematchCalendar(recorder: recorder, folder: folder, elapsed: elapsed)
    }

    nonisolated static func freeSpace(_ folder: URL) -> Int64? { DiskSpacePolicy.freeSpace(atPath: folder.path) }

    private func diskChecked(free: Int64?, tracks: Int, folder: URL, drops: [String: Any]) {
        // Отброшенное на полной очереди — в манифест раз в минуту, чтобы пережило и падение.
        if !drops.isEmpty { MeetingFolder.update(folder, ["recording": ["write_drops": drops]]) }
        switch disk.check(free: free, tracks: tracks) {
        case .none:
            break
        case let .warn(minutes):
            AppLog.shared.event("meeting", "low disk space: about \(minutes) min left")
            warn(RecordingLimitText.diskLowTitle(), RecordingLimitText.diskLowDetail(minutesLeft: minutes))
        case .stop:
            AppLog.shared.error("meeting", "disk space below the floor, stopping the recording")
            MeetingFolder.update(folder, ["recording": ["stopped_reason": "disk_full"]])
            stopMeeting()
            model.meetingRecordingError = RecordingLimitText.diskStopped()
        }
    }

    /// VKS-2: код звонка и заголовок окна появляются после старта — смотреть ещё раз и менять событие,
    /// если способ стал надёжнее или код звонка противоречит выбранному (`CalendarRematch.next`).
    private func rematchCalendar(recorder: MeetingRecorder, folder: URL, elapsed: Double) {
        guard var state = rematch, !state.probing, model.settings.calendarEnabled, calendar.isReady,
              CalendarRematch.due(elapsed: elapsed, lastProbe: state.lastProbe, current: state.state.method),
              let started = lastRecordingStart else { return }
        state.lastProbe = elapsed
        state.probing = true
        rematch = state
        let bundle = callBundle()
        Task { [weak self] in
            let call = await Task.detached(priority: .utility) { CallIdentityProbe.current(bundle: bundle) }.value
            self?.rematchProbed(call, recorder: recorder, folder: folder, started: started)
        }
    }

    private func rematchProbed(_ call: CalendarMatch.Call, recorder: MeetingRecorder, folder: URL, started: Date) {
        guard self.recorder === recorder, var state = rematch else { return }
        state.probing = false
        rematch = state
        // Коды звонка копятся: вкладка звонка могла уйти из фокуса, а снятое по коду чужое событие не должно
        // вернуться по времени при следующем опросе без кода.
        currentCallIDs.formUnion(CalendarMatch.callIDs(call))
        let keys = state.callIDs.union(CalendarRepeat.keys(currentCallIDs))
        let selection = CalendarRepeat.select(calendar.meetings(around: started, days: 1), at: started, call: call,
                                              known: currentCallIDs, priors: state.priors,
                                              currentID: folder.lastPathComponent, started: started)
        let report = selection.report
        let next = CalendarRematch.next(current: state.state, desired: selection.state, callIDs: currentCallIDs)
        let source = MeetingFolder.readManifest(folder)?["title_source"] as? String
        var patch = CalendarRematch.patch(from: state.state, to: next, titleSource: source) ?? [:]
        if keys != state.callIDs { patch["call_ids"] = keys.sorted() }
        guard !patch.isEmpty else { return }
        if next != state.state {
            if let line = report.logLine { AppLog.shared.event("meeting", line) }
            AppLog.shared.event("meeting", "calendar rematch: \(Self.describe(state.state)) -> \(Self.describe(next))")
        }
        let changedEvent = next.event?.id != state.state.event?.id || next.method != state.state.method
        state.state = next
        state.callIDs = keys
        rematch = state
        writeCalendarPatch(folder, patch)
        guard changedEvent else { return }
        let attached: CalendarEvent? = { if case let .attached(event, _) = next { return event } else { return nil } }()
        liveEventChanged(attached, folder: folder, settled: attached == nil || next.method != .time)
    }

    /// Для журнала: способ без названия события.
    private static func describe(_ state: CalendarRematch.State) -> String {
        switch state {
        case .none: return "none"
        case let .attached(_, method): return method.rawValue
        case .suggested: return "suggestion"
        }
    }

    /// Событие идущей записи сменилось: повестка, ссылка, автоостановка и `AppController.meetingEvent`.
    private func liveEventChanged(_ event: CalendarEvent?, folder: URL, settled: Bool, agenda: [String]? = nil) {
        extras.links[folder.lastPathComponent] = event?.link
        extras.agenda = agenda ?? event.map { UpcomingMeeting(event: $0).agenda } ?? []
        extras.agendaUsed = []
        eventTime = event.map { ($0.start, $0.end) }
        if let event { remindersShown.insert(event.id) }
        onCalendarEventChanged(event, settled)
    }

    // MARK: название и событие встречи — правка человеком

    /// Единственное место, где правки календаря и названия пишутся в манифест: патч ложится в журнал папки
    /// и уходит движку командой `manifest_patch` (ARCH-2, `MeetingFolder.update`), сам `manifest.json` пишет
    /// движок. Возвращает манифест, как его видит чтение сразу после патча (файл плюс ждущий журнал).
    @discardableResult
    private func writeCalendarPatch(_ folder: URL, _ patch: [String: Any]) -> [String: Any] {
        let merged = MeetingFolder.update(folder, patch)
        showCalendarState(folder.lastPathComponent, merged)
        // Название в списке: из манифеста, иначе «Встреча · …» по времени начала.
        let touchesTitle = patch["title"] != nil
        if touchesTitle, let index = model.meetings.firstIndex(where: { $0.id == folder.lastPathComponent }) {
            let title = (merged["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            model.meetings[index].title = title.isEmpty ? AppController.meetingTitle(model.meetings[index].startedAt) : title
        }
        return merged
    }

    /// Плашка события и вопрос «Это …?» в окне встречи — из манифеста.
    private func showCalendarState(_ id: String, _ manifest: [String: Any]) {
        let info = MeetingExtrasModel.CalendarInfo(manifest: manifest)
        if extras.calendar[id] != info { extras.calendar[id] = info }
    }

    private func meetingItem(_ id: String) -> AppModel.MeetingItem? { model.meetings.first { $0.id == id } }

    private var liveFolderID: String? { folder?.lastPathComponent }

    /// Человек решил сам — повторное сопоставление этой записи больше ничего не меняет.
    private func settleLive(_ id: String, event: CalendarEvent?, folder: URL, agenda: [String]? = nil) {
        guard id == liveFolderID else { return }
        rematch = nil
        liveEventChanged(event, folder: folder, settled: true, agenda: agenda)
    }

    /// Событие, найденное при остановке записи (встречу начали раньше времени в календаре).
    func attachFound(_ event: CalendarEvent, method: CalendarMatch.Method, folder: URL) {
        let source = MeetingFolder.readManifest(folder)?["title_source"] as? String
        AppLog.shared.event("meeting", "calendar event matched by \(method.rawValue) at stop")
        writeCalendarPatch(folder, CalendarRematch.patch(found: event, method: method, sameEvent: false, titleSource: source))
    }

    private func renameMeeting(_ id: String, _ text: String) {
        guard let meeting = meetingItem(id), let patch = MeetingTitleSource.renamePatch(text) else { return }
        AppLog.shared.event("meeting", "meeting renamed by user")
        writeCalendarPatch(meeting.folder, patch)
        titleChanged(meeting.folder)
    }

    private func answerSuggestion(_ id: String, accept: Bool) {
        guard let meeting = meetingItem(id) else { return }
        let manifest = MeetingFolder.readManifest(meeting.folder)
        if accept, let patch = CalendarRematch.acceptPatch(manifest) {
            AppLog.shared.event("meeting", "calendar suggestion accepted")
            let merged = writeCalendarPatch(meeting.folder, patch)
            settleLive(id, event: CalendarRematch.suggestedEvent(manifest), folder: meeting.folder,
                       agenda: merged["agenda"] as? [String])
        } else {
            AppLog.shared.event("meeting", "calendar suggestion dismissed")
            writeCalendarPatch(meeting.folder, ["calendar_suggestion": NSNull(), "calendar_detached": true])
            settleLive(id, event: nil, folder: meeting.folder)
        }
        titleChanged(meeting.folder)
    }

    private func detachEvent(_ id: String) {
        guard let meeting = meetingItem(id) else { return }
        let source = MeetingFolder.readManifest(meeting.folder)?["title_source"] as? String
        AppLog.shared.event("meeting", "calendar event detached by user")
        writeCalendarPatch(meeting.folder, CalendarRematch.detachPatch(titleSource: source))
        settleLive(id, event: nil, folder: meeting.folder)
        titleChanged(meeting.folder)
    }

    /// «Выбрать событие…»: встречи календаря того же дня, что и запись.
    private func loadEventChoices(_ id: String) {
        guard let meeting = meetingItem(id), model.settings.calendarEnabled, calendar.isReady else {
            extras.eventChoices[id] = []
            return
        }
        let day = meeting.startedAt
        let events = calendar.meetings(around: day, days: 1)
            .filter { Calendar.current.isDate($0.start, inSameDayAs: day) }
            .sorted { $0.start < $1.start }
        eventChoices[id] = events
        extras.eventChoices[id] = events.map(UpcomingMeeting.init(event:))
    }

    private func attachEvent(_ id: String, eventID: String) {
        guard let meeting = meetingItem(id), let event = eventChoices[id]?.first(where: { $0.id == eventID }) else { return }
        let source = MeetingFolder.readManifest(meeting.folder)?["title_source"] as? String
        AppLog.shared.event("meeting", "calendar event chosen by user")
        writeCalendarPatch(meeting.folder, CalendarRematch.choosePatch(event, titleSource: source))
        settleLive(id, event: event, folder: meeting.folder)
        titleChanged(meeting.folder)
    }

    // MARK: REC-6 — «Продолжить запись?» после падения

    private func offerResume(folder: URL, title: String?) {
        pendingResume = (folder, title, false)
        AppLog.shared.event("meeting", "offering to resume a recording that crashed mid-call")
        extras.prompt = .resumeRecording(title: title ?? L("Встреча", "Meeting"))
        // Не ответили за окно продолжения — как раньше: в расшифровку неполной.
        DispatchQueue.main.asyncAfter(deadline: .now() + MeetingResume.window) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let pending = self.pendingResume, pending.folder == folder, !pending.accepted else { return }
                self.declineResume()
            }
        }
    }

    private func acceptResume() {
        guard var pending = pendingResume, !pending.accepted else { return }
        pending.accepted = true
        pendingResume = pending
        if case .resumeRecording? = extras.prompt { extras.prompt = nil }
        let folder = pending.folder
        let id = folder.lastPathComponent
        AppLog.shared.event("meeting", "resuming a crashed recording in the same folder")
        let item = model.meetings.first { $0.id == id }
            ?? AppModel.MeetingItem(id: id, title: pending.title ?? L("Встреча", "Meeting"),
                                    startedAt: MeetingFolder.folderDate(id) ?? Date(), duration: 0, state: .done, folder: folder)
        continueMeeting(item)
        // Старт мог не случиться молча (занят звук, идёт другая запись): не повиснуть с «recording».
        DispatchQueue.main.asyncAfter(deadline: .now() + MeetingResume.startTimeout) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.pendingResume?.folder == folder else { return }
                AppLog.shared.event("meeting", "resume did not start in time, transcribing the crashed recording")
                self.declineResume()
            }
        }
    }

    /// Запись встречи не началась (`AppController.meetingStartFailed`): если это было продолжение
    /// упавшей записи — она уходит в расшифровку неполной, как при отказе.
    func resumeStartFailed() {
        guard pendingResume?.accepted == true else { return }
        AppLog.shared.event("meeting", "resume failed to start, transcribing the crashed recording")
        declineResume()
    }

    private func declineResume() {
        guard let pending = pendingResume else { return }
        let id = pending.folder.lastPathComponent
        // Продолжение уже стартует в эту папку — решит `recordingStarted` или `resumeStartFailed`.
        guard id != activeRecordingID() else { return }
        pendingResume = nil
        if case .resumeRecording? = extras.prompt { extras.prompt = nil }
        MeetingFolder.update(pending.folder, ["recording": ["status": "incomplete"]])
        extras.recordingStatus[id] = "incomplete"
        enqueue(pending.folder, pending.title)
    }

    // MARK: W14 — предложение записать

    /// Приложение звонка, которое сейчас держит микрофон (имя от `MeetingDetector`), или nil.
    var callApp: String? { call.app }

    /// Детектор звонка: приложение начало или перестало держать микрофон.
    func callAppChanged(_ app: String?) {
        // REC-6: звонок кончился, пока висел вопрос «Продолжить запись?», — как раньше, в расшифровку.
        if app == nil, pendingResume != nil { declineResume() }
        call.appChanged(app, at: Date().timeIntervalSince1970)
        scheduleCallEvaluation()
    }

    /// Настройка меняется и во время разговора, когда нового события Core Audio не будет.
    func scheduleCallEvaluation() {
        callTimer?.invalidate()
        callTimer = nil
        telemostWatch?.cancel()
        telemostWatch = nil
        if !model.settings.meetingSuggest || call.app == nil || model.meetingSuggestion != call.app {
            model.meetingSuggestion = nil
            if case .callSuggestion? = extras.prompt { extras.prompt = nil }
        }
        guard model.settings.meetingSuggest, let since = call.since else { return }
        let remaining = since + CallSuggestion.delay - Date().timeIntervalSince1970
        if remaining <= 0 { evaluateCall(); return }
        callTimer = Timer.scheduledTimer(withTimeInterval: remaining + 0.2, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.evaluateCall() }
        }
    }

    private func evaluateCall() {
        // Автостарта нет (решение автора): звонок только предлагают записать, начинает человек.
        guard let app = call.suggestion(at: Date().timeIntervalSince1970, recording: suppressRecordingPrompts,
                                        enabled: model.settings.meetingSuggest) else { return }
        // Конспект проверяем только у десктопного Телемоста: веб-Телемост теперь тоже зовётся «Телемост» (VKS-8).
        guard Self.telemostNames.contains(app), callBundle()?.hasPrefix(TelemostDesktop.bundleID) ?? true else {
            showCallSuggestion(app); return
        }
        watchTelemost(app)
    }

    /// Телемост: следим за кнопкой конспекта, пока звонок идёт без записи (`TelemostSummary.Gate`).
    /// Конспект идёт — не предлагаем; включился после предложения — убираем его.
    private func watchTelemost(_ app: String) {
        telemostWatch?.cancel()
        telemostWatch = Task { [weak self] in
            var gate = TelemostSummary.Gate()
            var shown = false
            // Не дольше десяти минут: дальше предложение либо принято, либо скрыто.
            for _ in 0..<Int(600 / TelemostSummary.Gate.interval) {
                let summary = await Task.detached(priority: .utility) { TelemostSummaryProbe.isOn() }.value
                guard let self, !Task.isCancelled else { return }
                let now = Date().timeIntervalSince1970
                guard self.call.suggestion(at: now, recording: self.suppressRecordingPrompts,
                                           enabled: self.model.settings.meetingSuggest) == app else { return }
                if summary == true {
                    self.setTelemostHabit(true)
                    AppLog.shared.event("meeting", shown ? "suggestion withdrawn: Telemost summary turned on"
                                                         : "suggestion skipped: Telemost summary is on")
                    if shown { self.dismissCall() }
                    return
                }
                if !shown, gate.feed(summary, at: now) == .show {
                    if summary == false { self.setTelemostHabit(false) }
                    AppLog.shared.event("meeting", "suggestion shown: Telemost summary \(summary == nil ? "not found" : "is off")")
                    self.showCallSuggestion(app)
                    shown = true
                }
                try? await Task.sleep(nanoseconds: UInt64(TelemostSummary.Gate.interval * 1_000_000_000))
            }
        }
    }

    private static let telemostHabitKey = "telemost.summaryHabit"

    private func setTelemostHabit(_ on: Bool) {
        guard extras.telemostSummaryHabit != on else { return }
        extras.telemostSummaryHabit = on
        UserDefaults.standard.set(on, forKey: Self.telemostHabitKey)
    }

    private static let telemostNames: Set<String> = ["Телемост", "Telemost"]  // l10n-guard: имя от MeetingDetector, обе формы

    private func showCallSuggestion(_ app: String) {
        model.meetingSuggestion = app
        if extras.prompt == nil { extras.prompt = .callSuggestion(app: app) }
    }

    /// «Нет» / «Не сейчас» — до конца этого звонка.
    func dismissCall() {
        call.dismiss()
        model.meetingSuggestion = nil
        if case .callSuggestion? = extras.prompt { extras.prompt = nil }
    }

    private func dismissPrompt() {
        switch extras.prompt {
        case .callSuggestion?: dismissCall()
        case .resumeRecording?: declineResume()
        default:
            let pending = call.suggestion(at: Date().timeIntervalSince1970, recording: suppressRecordingPrompts,
                                          enabled: model.settings.meetingSuggest)
            if let pending, pending == model.meetingSuggestion {
                extras.prompt = .callSuggestion(app: pending)
            } else {
                extras.prompt = nil
            }
        }
    }

    // MARK: M13, W2 — календарь

    private func calendarTick() {
        guard model.settings.calendarEnabled, calendar.isReady else {
            extras.upcoming = nil
            return
        }
        let now = Date()
        let events = calendar.meetings(around: now, days: 1)
        extras.upcoming = MeetingReminder.upcoming(events, now: now).map(UpcomingMeeting.init(event:))
        guard model.settings.meetingReminder, !suppressRecordingPrompts, extras.prompt == nil,
              let due = MeetingReminder.due(events, now: now, lead: TimeInterval(model.settings.meetingReminderMinutes * 60),
                                            shown: remindersShown) else { return }
        remindersShown.insert(due.id)
        extras.prompt = .reminder(UpcomingMeeting(event: due))
    }

    private func setPrep(_ id: String, _ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { extras.prep.removeValue(forKey: id) } else { extras.prep[id] = text }
        let data = try? JSONSerialization.data(withJSONObject: extras.prep, options: [.prettyPrinted, .sortedKeys])
        try? data?.write(to: prepURL, options: .atomic)
    }

    private static func loadPrep(_ url: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: String]) ?? [:]
    }

    /// `notes.md` создаётся под тем же flock, что и заметки MCP-агента (`meeting_store.append_note`);
    /// уже начатый файл не трогаем.
    nonisolated static func writeNotesIfEmpty(_ url: URL, _ text: String) {
        let fd = Darwin.open(url.path, O_RDWR | O_CREAT | O_APPEND, 0o644)
        guard fd >= 0 else { return }
        defer { Darwin.close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { return }
        defer { flock(fd, LOCK_UN) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_size == 0 else { return }
        let data = Data(text.utf8)
        _ = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
    }

    // MARK: после расшифровки и сводки (M11, W11, W13)

    /// Движок прислал `meeting_done`.
    func transcriptDone(meeting id: String, folder: URL) {
        known[id] = .done
        load(id, folder: folder)
        if metricsLoaded.contains(id) { loadMetrics(id, folder: folder) }
        runHook(folder, event: .transcript)
    }

    /// Сводка ИИ записана (`MeetingAIController`): хук `summary`, потом — если включено — аудио в Корзину.
    func summaryDone(meeting id: String) {
        guard let meeting = model.meetings.first(where: { $0.id == id }) else { return }
        let folder = meeting.folder
        let summaryStatus = (MeetingFolder.readManifest(folder)?["summary"] as? [String: Any])?["status"] as? String
        guard summaryStatus == "done" else { return }
        hookStarted(folder)
        Task {
            await self.runHookNow(folder, event: .summary)
            self.hookEnded(folder)
            self.trashAudioIfAsked(id, folder: folder, summaryStatus: summaryStatus)
        }
    }

    private func runHook(_ folder: URL, event: MeetingHook.Event) {
        hookStarted(folder)
        Task {
            await self.runHookNow(folder, event: event)
            self.hookEnded(folder)
        }
    }

    /// REC-8: хуки по папке — считаются с момента вызова, а не со старта задачи: сжатие звука, начатое в том же
    /// обработчике `meeting_done`, уже видит хук и ждёт его (скрипт получает дорожки такими, как при расшифровке).
    private var runningHooks: [String: Int] = [:]

    private func hookStarted(_ folder: URL) { runningHooks[folder.standardizedFileURL.path, default: 0] += 1 }

    private func hookEnded(_ folder: URL) {
        let key = folder.standardizedFileURL.path
        let left = (runningHooks[key] ?? 1) - 1
        runningHooks[key] = left > 0 ? left : nil
    }

    var anyHookRunning: Bool { !runningHooks.isEmpty }
    func hookRunning(_ folder: URL) -> Bool { runningHooks[folder.standardizedFileURL.path] != nil }

    /// Дождаться хуков папки. Хук ограничен своим таймаутом (`MeetingHook.timeout`), так что ожидание конечно.
    func hooksFinished(_ folder: URL) async {
        while hookRunning(folder) {
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    private func runHookNow(_ folder: URL, event: MeetingHook.Event) async {
        flushSettings()  // отпечаток команды из Настроек пишется с задержкой (шаг 2, п. 10) — сначала дописать
        let settings = model.settings.meetingHook
        let sensitive = MeetingFolder.isSensitive(folder)
        let trusted = MeetingHookTrust.isTrusted(settings, store: hookStore)
        switch MeetingHook.decide(settings, event: event, sensitive: sensitive, trusted: trusted,
                                   nothingLeaves: model.settings.sendNothing) {
        case .skip("untrusted"):
            // П10 С3: команду меняли не в Mostik — хук выключаем и спрашиваем, не запуская.
            var s = model.settings
            s.meetingHook.enabled = false
            model.onUpdateSettings(s)
            appendHookLog("[\(MeetingFolder.iso(Date()))] \(folder.lastPathComponent) \(event.rawValue) — skipped: untrusted\n")
            confirmHook(command: settings.command)
        case .skip(let reason):
            // Выключенный хук молчит; пропуск чувствительной встречи и «Ничего не отправлять» видны в манифесте и логе.
            guard reason == "sensitive" || reason == "send_nothing" else { return }
            MeetingFolder.update(folder, MeetingHook.manifestPatch(date: Date(), exitCode: nil, timedOut: false, skipped: reason))
            appendHookLog("[\(MeetingFolder.iso(Date()))] \(folder.lastPathComponent) \(event.rawValue) — skipped: \(reason)\n")
        case .run:
            let started = Date()
            let result = await MeetingHookRunner.run(command: settings.command, folder: folder, event: event,
                                                     timeout: MeetingHook.timeout(settings))
            appendHookLog(MeetingHook.logEntry(date: started, folder: folder, event: event, exitCode: result.exitCode,
                                               timedOut: result.timedOut, seconds: result.seconds, output: result.output))
            MeetingFolder.update(folder, MeetingHook.manifestPatch(date: started, exitCode: result.exitCode,
                                                                   timedOut: result.timedOut, skipped: nil))
        }
    }

    /// Команда хука изменилась вне Mostik (П10 С3): показать её и спросить. По умолчанию — «Не запускать».
    func confirmHook(command: String) {
        let ru = L10n.isRussian
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = ru ? "Команда после встречи изменилась не в Mostik" : "The after-meeting command was changed outside Mostik"
        // Команда — в поле с прокруткой моноширинным шрифтом, невидимые знаки показаны: хвост не спрятать (П10, низкий).
        let notes = MeetingHookPrompt.notes(command)
        alert.informativeText = (ru ? "Mostik выключил её и не запускал. Запускать эту команду после встреч?"
                                    : "Mostik turned it off and didn’t run it. Run this command after meetings?")
            + (notes.isEmpty ? "" : "\n\n" + notes.joined(separator: "\n"))
        alert.accessoryView = Self.commandView(MeetingHookPrompt.visible(command))
        alert.addButton(withTitle: ru ? "Не запускать" : "Don’t run")
        alert.addButton(withTitle: ru ? "Разрешить" : "Allow")
        MenuBarPanel.activateApp()
        let allow = alert.runModal() == .alertSecondButtonReturn
        var s = model.settings
        s.meetingHook.command = command
        flushSettings()  // отложенный отпечаток не должен перезаписать ответ (шаг 2, п. 10)
        s.meetingHook = MeetingHookTrust.answer(allow, settings: s.meetingHook, store: hookStore)
        model.onUpdateSettings(s)
    }

    /// Команда целиком: только чтение, выделяется, перенос по словам, прокрутка.
    private static func commandView(_ text: String) -> NSView {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: 140))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let view = NSTextView(frame: scroll.contentView.bounds)
        view.isEditable = false
        view.isSelectable = true
        view.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        view.string = text
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        scroll.documentView = view
        return scroll
    }

    private func trashAudioIfAsked(_ id: String, folder: URL, summaryStatus: String?) {
        let summary = MeetingFolder.summary(folder)
        let hasTranscript = FileManager.default.fileExists(atPath: folder.appendingPathComponent("transcript.json").path)
        guard AudioRetention.shouldTrash(enabled: model.settings.trashAudioAfterSummary, summaryStatus: summaryStatus,
                                         hasTranscript: hasTranscript, audioKept: summary?.audioKept ?? true) else { return }
        trashAudio(id, folder: folder)
    }

    /// Звук встречи — в Корзину, с пометкой в манифесте; расшифровка остаётся.
    func trashAudio(_ id: String, folder: URL) {
        var trashed: [String] = []
        for name in MeetingFolder.audioFiles(folder) {
            do {
                try FileManager.default.trashItem(at: folder.appendingPathComponent(name), resultingItemURL: nil)
                trashed.append(name)
            } catch {
                NSLog("Mostik trash \(name): \(LogLine.diagnostic(error.localizedDescription))")
            }
        }
        guard !trashed.isEmpty else { return }
        MeetingFolder.update(folder, ["audio": ["kept": false, "trashed_at": MeetingFolder.iso(Date()), "trashed": trashed]])
        extras.audioTrashed.insert(id)
    }

    // MARK: сведения о встречах (M12, M13, W11, W13)

    private func meetingsChanged(_ meetings: [AppModel.MeetingItem]) {
        for meeting in meetings where known[meeting.id] != meeting.state {
            let previous = known[meeting.id]
            known[meeting.id] = meeting.state
            if meeting.state == .done || previous == nil { load(meeting.id, folder: meeting.folder) }
        }
    }

    /// Манифест и метрики говорения — в фоне: `transcript.json` долгой встречи весит мегабайты.
    private func load(_ id: String, folder: URL) {
        Task.detached(priority: .utility) {
            let manifest = MeetingFolder.readManifest(folder)
            let summary = MeetingFolder.summary(folder)
            let textOnlyRemoved = ((manifest?["audio"] as? [String: Any])?["reason"] as? String) == "text_only"
            let calendarInfo = manifest.map(MeetingExtrasModel.CalendarInfo.init(manifest:))
            await MainActor.run {
                let extras = self.extras
                if let calendarInfo, extras.calendar[id] != calendarInfo { extras.calendar[id] = calendarInfo }
                if summary?.sensitive == true { extras.sensitive.insert(id) } else { extras.sensitive.remove(id) }
                if let status = summary?.recording, ["recovered", "incomplete"].contains(status) {
                    extras.recordingStatus[id] = status
                }
                if let link = summary?.link { extras.links[id] = link }
                // «Только текст» удаляет звук насовсем — это не «аудио в Корзине».
                if summary?.audioKept == false, !textOnlyRemoved { extras.audioTrashed.insert(id) }
            }
        }
    }

    func showMetrics(_ meeting: AppModel.MeetingItem) {
        if metricsLoaded.insert(meeting.id).inserted { loadMetrics(meeting.id, folder: meeting.folder) }
    }

    private func loadMetrics(_ id: String, folder: URL) {
        Task.detached(priority: .utility) {
            let turns = (try? Data(contentsOf: folder.appendingPathComponent("transcript.json"))).map(SpeechTurn.parse) ?? []
            let metrics = SpeakingMetrics.compute(turns)
            await MainActor.run { self.extras.metrics[id] = metrics }
        }
    }

    private func setSensitive(_ id: String, _ value: Bool) {
        guard let meeting = model.meetings.first(where: { $0.id == id }) else { return }
        // Кадры остаются: облаку и агентам их текст не отдаёт движок, как и расшифровку.
        MeetingFolder.setSensitive(meeting.folder, value)
        if value { extras.sensitive.insert(id) } else { extras.sensitive.remove(id) }
    }

    // MARK: W9 — фрагмент

    private func exportClip(_ id: String, _ lines: [AppModel.TranscriptLine]) {
        guard let meeting = model.meetings.first(where: { $0.id == id }), !lines.isEmpty else { return }
        let folder = meeting.folder
        let title = meeting.title
        let duration = meeting.duration
        let language = language
        let selected = lines.sorted { $0.start < $1.start }.map { (speaker: $0.speaker, start: $0.start, text: $0.text) }
        Task.detached(priority: .userInitiated) {
            let turns = (try? Data(contentsOf: folder.appendingPathComponent("transcript.json"))).map(SpeechTurn.parse) ?? []
            var segments = MeetingSegment.fromManifest(MeetingFolder.readManifest(folder))
            if segments.isEmpty {
                segments = MeetingWatchdog.Track.allCases.map { MeetingSegment(track: $0, file: "\($0.rawValue).wav", offset: 0) }
            }
            let result: MeetingExtrasModel.ClipResult
            if let draft = MeetingClipPlan.make(selected: selected, turns: turns, title: title,
                                                date: MeetingFolder.folderDate(folder.lastPathComponent),
                                                duration: duration, audioFile: nil, language: language),
               let plan = MeetingClipPlan.make(selected: selected, turns: turns, title: title,
                                               date: MeetingFolder.folderDate(folder.lastPathComponent),
                                               duration: duration, audioFile: draft.stem + ".m4a", language: language) {
                do {
                    let saved = try MeetingClipExporter.export(folder: folder, plan: plan, segments: segments)
                    let name = saved.audio == nil ? saved.text.lastPathComponent
                        : saved.text.deletingPathExtension().lastPathComponent + ".m4a + .md"
                    result = .init(meeting: id, folder: saved.audio ?? saved.text,
                                   message: (saved.audio == nil ? L("Аудио нет — сохранён текст: ", "No audio — saved text: ")
                                                                : L("Отрывок сохранён: ", "Clip saved: ")) + name, ok: true)
                } catch {
                    result = .init(meeting: id, folder: nil, message: error.localizedDescription, ok: false)
                }
            } else {
                result = .init(meeting: id, folder: nil, message: L("Не удалось сохранить отрывок", "Could not save the clip"), ok: false)
            }
            await MainActor.run { self.extras.clipResult = result }
        }
    }

    // MARK: плавающая карточка

    private func showPanel(_ visible: Bool) {
        guard visible else {
            panel?.orderOut(nil)
            return
        }
        var panel = self.panel ?? makePanel()
        self.panel = panel
        let screens = NSScreen.screens
        guard let index = HUDPosition.screenIndex(mouse: NSEvent.mouseLocation, screens: screens.map(\.frame)),
              let hosting = panel.contentView else { return }
        let screen = screens[index]
        let size = hosting.fittingSize
        let frame = screen.visibleFrame
        panel.setFrame(NSRect(x: frame.maxX - size.width - 8, y: frame.maxY - size.height - 8,
                              width: size.width, height: size.height), display: true)
        panel.orderFrontRegardless()
        if !panel.isOnActiveSpace {
            let replaced = panel
            panel = makePanel()
            panel.setFrame(replaced.frame, display: true)
            replaced.orderOut(nil)
            replaced.contentView = nil
            self.panel = panel
            panel.orderFrontRegardless()
        }
        // Высота карточки меняется вместе с видом подсказки — подогнать после раскладки.
        DispatchQueue.main.async { [weak panel] in
            guard let panel, let hosting = panel.contentView else { return }
            let fitted = hosting.fittingSize
            panel.setFrame(NSRect(x: frame.maxX - fitted.width - 8, y: frame.maxY - fitted.height - 8,
                                  width: fitted.width, height: fitted.height), display: true)
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 140),
                            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: MeetingPromptView(extras: extras).tint(Palette.accent))
        return panel
    }
}

private func L(_ ru: String, _ en: String) -> String { L10n.isRussian ? ru : en }
