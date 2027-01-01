import AppKit
import Foundation
import MostikCore
import MostikKit
import MostikUI

/// Дорогой вызов Core Audio завершается до чтения результата на главной очереди или при выходе.
private final class MeetingAudioChange: Operation, @unchecked Sendable {
    private let work: @Sendable () throws -> Void
    private(set) var failure: Error?

    init(_ work: @escaping @Sendable () throws -> Void) { self.work = work }

    override func main() {
        do { try work() }
        catch { failure = error }
    }
}

/// Связывает платформенный слой с `AppModel`: диктовка, история, словарь,
/// встречи, разрешения, движок. Интерфейс видит только `AppModel`.
@MainActor
final class AppController {
    let model = AppModel()
    let paths: MostikPaths
    let windows: WindowManager

    private var machine = DictationMachine()
    private var recorder = Recorder()
    private var engine: EngineClient
    private let paster = Paster()
    /// Отпечаток команды хука встречи в связке ключей (П10 С3).
    private let hookStore: HookDigestStore = KeychainHookDigestStore()
    /// Команда хука, изменённая вне Mostik: спросить после запуска.
    private var pendingHookQuestion: String?
    private var hotkeys: HotkeyMonitor!
    private let history: AppHistory
    private let inspector = FrontAppInspector()
    private var power: PowerMonitor?
    private var meetingDetector: MeetingDetector?
    private var meetingRecorder: MeetingRecorder?
    private let meetingAudioQueue = OperationQueue()
    private var meetingAudioChange: (operation: MeetingAudioChange, finish: (Error?) -> Void)?
    private var meetingQuitReply: ((Bool) -> Void)?
    private var meetingQuitTimeout: DispatchWorkItem?
    private var stopAfterMeetingStart = false
    private var meetingSession = UUID()
    private var meetingScanGeneration = 0
    private var shownMeetingID: String?
    private var transcriptReads: [String: UUID] = [:]
    private let projectDetector = ProjectDetector()
    private let calendar = CalendarSource.shared
    /// Внешний календарь — команда (docs/external-calendar.md).
    private lazy var externalCalendar = ExternalCalendarController(model: model)
    /// Google, Яндекс, Календарь macOS — по умолчанию ни один (CalendarAccountsController.swift).
    private lazy var calendarAccounts = CalendarAccountsController(model: model)
    /// Автообновление (Sparkle 2, П8-3): создаётся в `start()`, когда приложение уже запущено.
    private var updater: SparkleUpdater?
    private var calendarTimer: Timer?
    /// Проект в `model.currentProject` определён по активному окну, а не взят из настроек.
    private var currentProjectIsAuto = false
    /// Ответы `sources` приходят не по порядку — берём только последний запрос.
    private var sourcesGeneration = 0
    private var meetingClock: MeetingClock?
    /// Имена говорящих из окна Zoom по времени (прототип): лента в папке встречи.
    private var speakerObserver: CallSpeakerObserver?
    /// Событие календаря, которое шло при начале записи встречи.
    private var meetingEvent: CalendarEvent?
    /// Событие записи решено (снято, выбрано человеком, исправлено по коду звонка или висит вопрос
    /// «Это …?»): при остановке событие по времени заново не подбирается.
    private var meetingCalendarSettled = false

    /// Текущая диктовка.
    private struct Session {
        let id: String
        let frontBundleID: String
        let agentAtStart: Bool
        var wav: URL
        let language: String
        /// Проект и источники, с которыми начата сессия, — для повтора по файлу.
        let project: String?
        let sources: [String]
        /// Полировка, решённая на старте по приложению впереди (D3); nil — без неё.
        let polish: PolishRequest?
        var file: RecordingFile?
        var stoppedAt: Date?
        var result: DictationResult?
        /// Поле в фокусе в начале записи (R1).
        var startField: FieldSnapshot? = nil
        /// План П6-А: язык и Enter из сценария, сомнения (polishExtras).
        var polishPlan: DictationPlan? = nil
        /// В полировщик ушёл контекст из приложения (поле, буфер, адрес) — П10, `AutoEnterGuard`.
        var polishContextSent = false
        /// ⌃⌘K: диктовка — голосовая команда-намерение (D6), не текст для поля.
        var command = false
        /// Запись начата пунктом «Записать голос»: куда вставлять (`MenuVoice.target`); nil — с клавиши.
        var menuTarget: MenuPasteTarget? = nil
        /// `start` ушёл в движок (шаг 1, п. 1: план решается после старта записи).
        var started = false
        var retryID: String?
        var processingID: String { retryID ?? id }
    }
    private var session: Session?
    private var closingAudio: (id: String, stop: RecordingStop, secure: Bool)?
    private static var incompleteAudio: String {
        L10n.isRussian ? "Аудиокопия неполная — проверьте место на диске" : "Audio backup incomplete — check free disk space"
    }
    /// Замер текущей диктовки (шаг 0): signpost и строка отрезков в `app.log`.
    private var perf: DictationPerf?
    /// Отложенное сохранение Настроек (шаг 2, п. 10).
    private var settingsSave = Coalescer<MostikSettings>(delay: 0.4)
    private var settingsSaveTask: Task<Void, Never>?
    private var pendingHookOld: MeetingHookSettings?
    private let settingsIO = DispatchQueue(label: "mostik.settings.io", qos: .utility)
    private var lingeringPerf: DictationPerf?
    /// Звук до `start` движку и план текущей записи (шаг 1, п. 1).
    private var startGate: StartGate<Data>?
    /// Вставки, у которых ⌘V уже ушёл, а проверка поля и возврат буфера ещё идут (шаг 1, п. 3).
    private var deliveringIDs: Set<String> = []
    private var planTask: Task<Void, Never>?
    private var droppedAtStart = 0
    private var engineBreakdown = ""
    /// Последнее приложение впереди, кроме Mostik: меню строки меню забирает активность себе.
    private var frontMemory = FrontAppMemory(ownPID: ProcessInfo.processInfo.processIdentifier)
    /// Цель вставки из меню — до того, как `beginRecording` заведёт сессию.
    private var pendingMenuTarget: MenuPasteTarget?
    /// Самопроверка `MOSTIK_SELFTEST=menu-voice`: фокус возвращается, а запись не начинается.
    var menuVoiceDryRun: ((MenuPasteTarget) -> Void)?
    /// Вставка с проверкой, откат, повтор, Esc (R1–R4, H2, H3, A7) — `DeliveryController.swift`.
    private var delivery: DeliveryController!
    /// Расшифровки, брошенные по Esc (H2): их текст уходит в историю как «отменено».
    private var abandonedSessions: Set<String> = []
    /// Отменённые диктовки, чей текст попросили скопировать до конца распознавания, и счётчик буфера в тот момент.
    private var copyWhenReady: [String: Int] = [:]
    /// Сессии, где вместо итога вставлен запасной черновик: их аудио не удаляем.
    private var draftSessions: Set<String> = []
    /// Вставки, отменённые по Esc посреди вставки (A7).
    private var abortedInserts: Set<String> = []

    private var elapsedTimer: Timer?
    private var recordingStartedAt = Date()
    /// Время диктовки без пауз (пауза — точкой в плашке).
    private var dictationClock: MeetingClock?
    private var hudHideTask: Task<Void, Never>?
    private var busyHintTask: Task<Void, Never>?
    private var accessibilityTimer: Timer?
    private var permissionsChecked = false
    private var relaunching = false
    private var permissionTimer: Timer?
    private var pruneTimer: Timer?
    private var meetingTimer: Timer?
    private var meetingStartedAt = Date()
    /// «Локально» нажато до первого согласия (M4): запись начнёт `acknowledgeConsent` — с тем же флагом.
    private var pendingMeetingSensitive = false
    private var pendingRoomMeeting = false
    /// Очередь расшифровки встреч (ARCH-6) — `MostikCore/MeetingPipeline.swift`.
    private var meetingPipeline: MeetingPipeline!
    /// Запись, в которой вход так и не дал звука (`SilentInputWatch.warn`).
    private var silentSession: String?
    /// Отказы диктовать в браузере: на двойное нажатие плашка объясняет причину.
    private var browserRefusals = BrowserHoldGuard.Refusals()
    /// Запуск микрофона (`MicStartWatch`): дошёл ли звук этой записи, показана ли подсказка, ответил ли рекордер.
    private var micHeard = false
    private var micStartShown = false
    private var micStartedAt: Double = 0
    private var micStartTask: Task<Void, Never>?
    private var recorderReady = true
    private var replacingRecorder = false
    private var recorderAttempt = 0
    /// В этой записи пришлось выключить шумоподавление: с ним вход отдавал нули.
    private var droppedVoiceProcessing = false
    private var lastAccessibility = false
    /// Голосовая правка выделенного (D5) — `VoiceEditController.swift`.
    private var voiceEdit: VoiceEditController!
    /// Архив встреч (П6-Г) — `ArchiveController.swift`.
    private var archiveController: ArchiveController!
    /// ИИ встреч (M5–M7) — `MeetingAIController.swift`.
    private var meetingAI: MeetingAIController!
    /// Мышь и гарнитура, приглушение, прогрев, «Проверка» (H5, H6, R6, R7) — `UpkeepController.swift`.
    private var upkeep: UpkeepController!
    /// Голос и агенты: tmux, «отправь», @файлы, обращение по имени, озвучка (G5, G6, A1, A3, A5) — `AgentVoiceController.swift`.
    private var agentVoice: AgentVoiceController!
    /// П6-А: сценарии, правила речи, контекст, стили, потоковая вставка, очередь агенту — `PolishExtrasController.swift`.
    private var polishExtras: PolishExtrasController!
    /// CLI, MCP, скилл и хук для агентов (G1, G2, G4) — `AgentToolsController.swift`.
    private var agentTools: AgentToolsController!
    /// Папка встречи и вокруг неё (M10–M13, W2, W9, W11, W13, W14) — `MeetingFolderController.swift`.
    private var meetingFolders: MeetingFolderController!
    private var meetingTitleLinks: MeetingTitleLinksController!
    /// Говорящие встреч и голосовая память (M14, M15) — `SpeakersController.swift`.
    private var speakersController: SpeakersController!
    /// Личный словарь вокруг вставки: правки, «Запомнить написание», импорт (L1, L2, L6) — `GlossaryLearningController.swift`.
    private var glossaryLearning: GlossaryLearningController!
    /// Встреча по ходу записи и ремонт после (W10, W15–W20, W24, V6, A1) — `MeetingLiveController.swift`.
    private var meetingLive: MeetingLiveController!
    private var meetingImport: MeetingImportController!
    /// Вопросы, подсказки и кадры окна звонка по ходу встречи (M19, M9, W26) — `MeetingAssistController.swift`.
    private var meetingAssist: MeetingAssistController!
    private var meetingRetention: MeetingRetentionController!
    /// Сроки встреч проверяются при первом списке после запуска, дальше — раз в час.
    private var retentionSwept = false
    /// Лента предложений и тихие подсказки (G3+).
    private var proposals: ProposalsController!
    /// Голосовые команды-намерения: ⌃⌘K, карточка, черновики (D6) — `VoiceIntentController.swift`.
    private var voiceIntents: VoiceIntentController!
    /// Перезапуски движка по одному; события старого поколения не трогают новое (П8).
    /// Модели по кнопке: статус, загрузка, «Нужны модели» (П8, пункт 5) — `ModelsController.swift`.
    private var modelsController: ModelsController!
    private var engineGate = EngineRestartGate()
    /// Номер рукопожатия: движок, упавший и поднявшийся посреди него, начинает новое, а прежнее замолкает.
    private var handshakeRun = 0
    /// Встреча, которая сейчас пишется. Состояние в списке — для интерфейса: по нему встречу не ищем (S12).
    private var recordingMeeting: (id: String, folder: URL)?
    /// Падений движка за сеанс — в строку статуса и в «Проверку» (П8, пункт 6).
    private var engineCrashes = 0

    init(paths: MostikPaths = .standard) {
        self.paths = paths
        self.windows = WindowManager()
        self.history = AppHistory(file: paths.history, audio: paths.recordings)
        var settings = MostikSettings.load(from: paths.settings)
        // П10 С3: команда хука, которую не подтверждали в Mostik, выключается до первого запуска.
        let hookCheck = MeetingHookTrust.reconcileOnLoad(settings.meetingHook, store: hookStore)
        if let command = hookCheck.ask {
            settings.meetingHook = hookCheck.settings
            try? settings.save(to: paths.settings)
            pendingHookQuestion = command
        }
        // «Ваше имя» пустое, а себя уже узнавали на звонках — вписываем узнанное.
        if settings.myName.trimmingCharacters(in: .whitespaces).isEmpty,
           let known = ZoomSelfNames.load().first ?? ZoomSelfNames.fromMeetings(paths.meetings) {
            settings.myName = known
            try? settings.save(to: paths.settings)
        }
        EngineClient.ownerName = settings.myName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.engine = EngineClient(config: Self.engineConfig(settings: settings, paths: paths))
        model.settings = settings
        EngineClient.cloudGrants = CloudGrants(settings: settings)  // приватность: поле consent облачных команд
        EngineClient.seedSettings(settings)  // ARCH-3: снимок настроек для первого hello процесса движка
        model.currentProject = settings.codeProjectPath
        machine.doubleTapEnabled = settings.handsFreeDoubleTap
        windows.model = model
        windows.onHUDShown = { [weak self] phase in
            if phase == .recording { self?.perf?.mark(.hudShown) }
        }
        wireRecorder(recorder)
        hotkeys = HotkeyMonitor { [weak self] event, pressedAt in self?.hotkey(event, at: pressedAt) }
        voiceEdit = VoiceEditController(
            model: model, recorder: { [unowned self] in self.recorder }, paster: paster,
            recordings: paths.recordings, engine: { [unowned self] in self.engine },
            isDictationBusy: { [unowned self] in self.machine.currentSession != nil })
        archiveController = ArchiveController(model: model, engine: { [unowned self] in self.engine })
        meetingAI = MeetingAIController(model: model, engine: { [unowned self] in self.engine })
        modelsController = ModelsController(model: model, engine: { [unowned self] in self.engine })
        modelsController.onInstalled = { [weak self] in
            guard let self else { return }
            Task { await self.handshake() }
        }
        // Модели голосов встали — «Проверка» и встречи должны узнать это без перезапуска движка.
        modelsController.onDiarizationInstalled = { [weak self] in
            guard let self else { return }
            Task {
                guard let hello = try? await self.engine.hello(polishCLI: self.model.settings.polish.cli.rawValue),
                      case .object(let diarization)? = hello["diarization"] else { return }
                self.upkeep.diarizationAvailable = diarization["available"]?.boolValue
            }
        }
        meetingPipeline = MeetingPipeline(engine: { [unowned self] in self.engine })
        wireMeetingPipeline()
        upkeep = UpkeepController(
            model: model, paths: paths, engine: { [unowned self] in self.engine },
            isBusy: { [unowned self] in self.machine.currentSession != nil || self.voiceEdit.isActive || !self.meetingPipeline.isEmpty },
            hotkey: { [weak self] event, pressedAt in self?.hotkey(event, at: pressedAt) },
            restartEngine: { [weak self] in self?.restartEngine() },
            relaunch: { [weak self] in self?.relaunch() },
            requestPermission: { [weak self] kind in self?.model.onRequestPermission(kind) })
        upkeep.toggleRegistrationError = { [weak self] in self?.hotkeys.toggleRegistrationError }
        delivery = DeliveryController(model: model, paster: paster)
        agentVoice = AgentVoiceController(model: model, paths: paths)
        polishExtras = PolishExtrasController(model: model, paths: paths, paster: paster, engine: { [unowned self] in self.engine })
        polishExtras.notice = { [weak self] title, detail in self?.delivery.notice(title, detail) }
        delivery.onPolishHotkey = { [weak self] event in self?.polishExtras.hotkey(event) }
        agentTools = AgentToolsController(model: model)
        agentVoice.isBusy = { [unowned self] in self.machine.currentSession != nil || self.voiceEdit.isActive }
        meetingFolders = MeetingFolderController(model: model, paths: paths, engine: { [unowned self] in self.engine },
                                                 hookStore: hookStore)
        meetingTitleLinks = MeetingTitleLinksController(model: model, paths: paths)
        meetingFolders.reloadMeetings = { [weak self] in self?.loadMeetings() }
        meetingFolders.flushSettings = { [weak self] in self?.flushSettingsSave() }
        meetingFolders.permissionsChanged = { [weak self] in self?.refreshPermissions() }
        meetingFolders.startMeeting = { [weak self] sensitive in self?.startMeeting(sensitive: sensitive) }
        meetingFolders.stopMeeting = { [weak self] in self?.stopMeeting() }
        meetingFolders.activeRecordingID = { [weak self] in self?.recordingMeeting?.id }
        meetingFolders.addMark = { [weak self] text in self?.addMeetingMark(text) }
        meetingFolders.recordingClock = { [weak self] in
            guard let clock = self?.meetingClock else { return (0, false) }
            return (clock.elapsed(at: Date().timeIntervalSince1970), clock.isPaused)
        }
        meetingFolders.enqueue = { [weak self] folder, title in self?.enqueueMeeting(folder: folder, title: title) }
        meetingImport = MeetingImportController(model: model, root: paths.meetings)
        meetingImport.enqueue = { [weak self] folder, title in
            self?.enqueueMeeting(folder: folder, title: title, imported: true)
        }
        meetingAI.finished = { [weak self] id in self?.meetingFolders.summaryDone(meeting: id) }
        speakersController = SpeakersController(model: model, engine: { [unowned self] in self.engine })
        glossaryLearning = GlossaryLearningController(model: model, engine: { [unowned self] in self.engine })
        delivery.onInserted = { [weak self] record in self?.glossaryLearning.inserted(record) }
        meetingLive = MeetingLiveController(model: model, engine: { [unowned self] in self.engine })
        meetingLive.startMeeting = { [weak self] in self?.startMeeting() }
        meetingLive.stopMeeting = { [weak self] in self?.stopMeeting() }
        meetingLive.continueMeeting = { [weak self] item in self?.startMeeting(continuing: item) }
        meetingLive.isRecording = { [weak self] in self?.meetingRecorder != nil }
        meetingLive.meetingQueued = { [weak self] in self?.meetingPipeline.contains($0) ?? false }
        meetingLive.hookRunning = { [weak self] in self?.meetingFolders.hookRunning($0) ?? false }
        meetingLive.hooksFinished = { [weak self] folder in await self?.meetingFolders.hooksFinished(folder) }
        meetingLive.recordingClock = { [weak self] in self?.meetingClock?.elapsed(at: Date().timeIntervalSince1970) ?? 0 }
        meetingLive.showMainWindow = { [weak self] in self?.windows.showMain() }
        meetingRetention = MeetingRetentionController(model: model)
        meetingRetention.inUse = { [weak self] item in
            guard let self else { return true }
            switch item.state {
            case .done, .failed: break
            default: return true
            }
            return item.id == self.recordingMeeting?.id || self.meetingPipeline.contains(item.id)
                || self.meetingLive.folderInUse(item.folder)
        }
        meetingRetention.trashAudio = { [weak self] in self?.meetingFolders.trashAudio($0.id, folder: $0.folder) }
        meetingRetention.trashMeetings = { [weak self] in self?.trashMeetings($0) }
        meetingAssist = MeetingAssistController(model: model, engine: { [unowned self] in self.engine })
        proposals = ProposalsController(model: model, paths: paths, engine: { [unowned self] in self.engine })
        proposals.notice = { [weak self] title, detail in self?.delivery.notice(title, detail) }
        voiceIntents = VoiceIntentController(model: model, engine: { [unowned self] in self.engine })
        voiceIntents.notice = { [weak self] title, detail in self?.delivery.notice(title, detail) }
        delivery.onIntentHotkey = { [weak self] in self?.voiceIntents.hotkey() }
        wireDelivery()
        wireIntents()
        trackFrontApp()
        observeSleepForMeetings()
    }

    /// Конфигурация движка: журнал движка и отчёты о сбоях — в `~/Library/Logs/Mostik/` (П8, пункт 6).
    private static func engineConfig(settings: MostikSettings, paths: MostikPaths) -> EngineClient.Config {
        var config = EngineLocator.config(settings: settings, paths: paths)
        let logs = MostikLogPaths.standard
        config.logFile = logs.engine
        config.crashDir = logs.crashes
        return config
    }

    // MARK: запуск

    func start() {
        // П10: данные и журналы — только владельцу (0700); склейки встреч после SIGKILL — прочь.
        StorageHygiene.secure([paths.root, MostikLogPaths.standard.root, MostikLogPaths.standard.crashes])
        StorageHygiene.cleanStaleTemp(in: FileManager.default.temporaryDirectory)
        meetingImport.sweepStale()
        CrashReporter.install()
        AppLog.shared.event("app", "start \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        MeetingFolder.lockLog = { AppLog.shared.error("meeting", $0) }  // ARCH-2: запись манифеста без замка — в лог
        EngineClient.installManifestWriter(current: { [weak self] in self?.engine }) { AppLog.shared.event("meeting", $0) }  // ARCH-2
        // Запуск из .dmg или транслоцированной копии — предложить перенос в «Программы».
        Task { @MainActor in AppMover.offerIfNeeded() }
        // Обновления проверяются, скачиваются и ставятся сами (решение автора); перезапуск ждёт тихого момента.
        updater = SparkleUpdater(isBusy: { [weak self] in self?.updateMustWait ?? false },
                                 obstacle: { [weak self] requested in self.map { $0.updateObstacle(requested: requested) } ?? .work },
                                 onNotice: { [weak self] notice in self?.model.updateNotice = notice })
        updater?.onWillInstall = { [weak self] in
            guard let self, self.windows.isMainVisible else { return }
            UserDefaults.standard.set(true, forKey: Self.reopenAfterUpdateKey)
        }
        model.updatesConfigurable = UpdatePolicy.showsUpdateLedgerLine(updater?.availability ?? .frameworkMissing)
        model.updatesCheckable = updater?.showsCheckItem ?? false
        let info = Bundle.main.infoDictionary
        if let version = info?["CFBundleShortVersionString"] as? String {
            let build = info?["CFBundleVersion"] as? String
            model.appVersion = build.map { "\(version) (\($0))" } ?? version
        }
        try? FileManager.default.createDirectory(at: paths.recordings, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: paths.meetings, withIntermediateDirectories: true)
        prune()
        loadMeetings()
        refreshPermissions()

        hotkeys.holdKey = model.settings.holdKey
        hotkeys.toggleEnabled = model.settings.toggleShortcutEnabled
        hotkeys.latchEnabled = model.settings.holdLatch
        hotkeys.start()
        upkeep.start()
        voiceEdit.start()
        delivery.start()
        agentVoice.start()
        agentTools.start()
        polishExtras.start()
        meetingLive.start()
        meetingAssist.start()

        power = PowerMonitor { [weak self] state in
            DispatchQueue.main.async { self?.powerChanged(state) }
        }
        power?.start()
        updateWarm()

        meetingDetector = MeetingDetector { [weak self] app in
            DispatchQueue.main.async { self?.meetingAppChanged(app) }
        }
        meetingDetector?.start()
        meetingFolders.callBundle = { [weak self] in self?.meetingDetector?.currentCallBundleID }
        // Надёжность записи: два звонка сразу, «Продолжить запись?» после падения (REC-6), событие календаря после старта (VKS-2).
        meetingFolders.callCount = { [weak self] in self?.meetingDetector?.currentCallCount ?? 0 }
        meetingFolders.callActiveNow = { [weak self] in
            self?.meetingDetector?.currentCallBundleID != nil || self?.meetingDetector?.currentMeetingApp() != nil
        }
        meetingFolders.continueMeeting = { [weak self] item in self?.startMeeting(continuing: item) }
        // Название строки списка меняет сам `MeetingFolderController` по манифесту: введённое человеком
        // и взятое из сводки событие не перебивает.
        meetingFolders.onCalendarEventChanged = { [weak self] event, settled in
            guard let self, self.meetingRecorder != nil else { return }
            self.meetingEvent = event
            if settled { self.meetingCalendarSettled = true }
        }
        meetingFolders.titleChanged = { [weak self] folder in
            guard let self else { return }
            Task { [engine = self.engine] in
                do { _ = try await engine.meetingRetitled(folder: folder) } catch {
                    AppLog.shared.error("meeting", "meeting title sync failed: \(LogLine.diagnostic(error.localizedDescription))")
                }
            }
        }

        startEngine()

        pruneTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.prune()
                self?.meetingRetention.sweep()
            }
        }
        // Календарь движку — раз в час (S1); на старте он уходит после рукопожатия.
        calendarTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.model.settings.calendarEnabled else { return }
                Task { await self.sendCalendar(); self.refreshSources(rescan: false) }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshPermissions() }
        }

        // Приложение из строки меню почти не становится активным, поэтому выдачу
        // доступа в Настройках ловим опросом, пока доступа нет.
        accessibilityTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.lastAccessibility || !Permissions.microphoneAuthorized else { return }
                self.refreshPermissions()
            }
        }

        // Обновились из открытого окна — вернуть его, иначе кажется, что Mostik закрылся.
        let reopen = UserDefaults.standard.bool(forKey: Self.reopenAfterUpdateKey)
        UserDefaults.standard.removeObject(forKey: Self.reopenAfterUpdateKey)
        if !model.settings.onboarded { showOnboarding() } else if reopen { windows.showMain() }
        externalCalendar.start { [weak self] in
            guard let self, self.model.settings.calendarEnabled else { return }
            Task { await self.sendCalendar(); self.refreshSources(rescan: false) }
        }
        calendarAccounts.start { [weak self] in
            guard let self, self.model.settings.calendarEnabled else { return }
            Task { await self.sendCalendar(); self.refreshSources(rescan: false) }
        }
        if let command = pendingHookQuestion {
            pendingHookQuestion = nil
            DispatchQueue.main.async { [weak self] in self?.meetingFolders.confirmHook(command: command) }
        }
    }

    func shutdown() {
        AppLog.shared.event("app", "quit")
        flushSettingsSave()
        settingsIO.sync {}
        hotkeys.stop()
        upkeep.stop()
        voiceEdit.stop()
        delivery.stop()
        agentVoice.stop()
        meetingLive.stop()
        meetingAssist.stop()
        meetingDetector?.stop()
        power?.stop()
        // Перед выходом закрыть и активную, и ещё запускающуюся запись; финализация диска предшествует остановке движка.
        finishMeetingAudioOnQuit()
        if meetingRecorder != nil { stopMeeting(); finishMeetingAudioOnQuit() }
        recorder.setWarm(false)
        keepDictationOnQuit()
        history.flush()
        engine.shutdownAndWait()
    }

    /// Выход посреди диктовки: звук и черновик остаются в истории («отменено»), а не пропадают.
    private func keepDictationOnQuit() {
        guard let id = machine.currentSession, !model.history.contains(where: { $0.id == id }) else {
            recorder.discard()
            return
        }
        guard let file = closingAudio?.stop.wait() ?? session?.file ?? recorder.end() else { return }
        if closingAudio?.secure == true || SecureDictation.stopRefusal(
            secureInput: SecureInput.enabled, field: FocusedField.snapshot(readValue: false)) != nil {
            try? FileManager.default.removeItem(at: file.url)
            return
        }
        guard file.seconds >= 0.3 else {
            try? FileManager.default.removeItem(at: file.url)
            return
        }
        let entry = HistoryEntry(id: id, text: model.partialText, language: session?.language ?? model.settings.language,
                                 audioSeconds: file.seconds, audioPath: file.retryPath,
                                 outcome: "cancelled", verifier: "off")
        _ = history.record(entry)
        AppLog.shared.event("app", "quit mid-dictation: audio kept")
    }

    // MARK: обновление

    private static let reopenAfterUpdateKey = "MostikReopenAfterUpdate"

    /// Работа, которую перезапуск оборвал бы: запись, расшифровка с вставкой, встреча со сводкой, загрузка моделей,
    /// своя команда после встречи и любая команда движку без ответа (название встречи, итоги недели, правка голосом).
    private var updateMustWait: Bool {
        if hotkeys.isRecording || machine.currentSession != nil || voiceEdit.isActive { return true }
        if meetingRecorder != nil || meetingAudioChange != nil || model.meetingTransition != nil { return true }
        if !meetingPipeline.isEmpty || meetingImport.active > 0 || !model.recognizingCancelled.isEmpty { return true }
        if model.models.downloading || model.audioStorage.progress != nil || model.agentTools.busy { return true }
        if meetingFolders.anyHookRunning || engine.awaitingReply { return true }
        return model.meetingAI.working || !model.meetingSpeakers.busy.isEmpty
    }

    private func updateObstacle(requested: Bool) -> QuietInstall.Obstacle? {
        if updateMustWait { return .work }
        if requested { return nil }
        guard let any = CGEventType(rawValue: ~0) else { return .person }  // kCGAnyInputEventType
        let locked = (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
        return QuietInstall.obstacle(
            requested: false, busy: false,
            windowOpen: windows.isMainVisible || windows.isOnboardingVisible || model.meetingConsentPending,
            onCall: meetingDetector?.currentCallBundleID != nil || meetingDetector?.currentMeetingApp() != nil,
            away: locked || CGDisplayIsAsleep(CGMainDisplayID()) != 0,
            idle: CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any))
    }

    /// Перезапуск ради обновления, а за миг до него началась диктовка или запись: выход отменяем, обновление подождёт.
    func holdsUpdateRestart() -> Bool {
        guard let updater, updater.isInstalling, updateMustWait else { return false }
        AppLog.shared.event("update", "restart postponed: work started")
        updater.installPostponed()
        return true
    }

    /// Выход посреди записи, расшифровки или импорта встречи — сначала спросить (`QuitGuard`).
    /// Выключение Mac не спрашиваем. Запись в обоих случаях закрывает `mayQuitAfterMeeting`; пока он ждёт
    /// звуковое устройство, повторный ⌘Q второй раз не спрашивает.
    func confirmQuit(systemQuit: Bool) -> Bool {
        guard meetingQuitReply == nil else { return true }
        let decision = QuitGuard.decide(recording: meetingRecorder != nil || meetingAudioChange != nil,
                                        transcribing: meetingPipeline.queue.count,
                                        importing: meetingImport.active, systemQuit: systemQuit)
        guard case let .ask(question) = decision else { return true }
        let copy = QuitGuard.copy(question)
        let alert = NSAlert()
        alert.messageText = copy.title
        alert.informativeText = copy.message
        alert.addButton(withTitle: copy.quit)
        alert.addButton(withTitle: copy.stay).keyEquivalent = "\u{1b}"
        MenuBarPanel.activateApp()
        let quit = alert.runModal() == .alertFirstButtonReturn
        AppLog.shared.event("app", quit ? "quit confirmed" : "quit cancelled")
        return quit
    }

    // MARK: движок

    private func startEngine() {
        model.engineStatus = .starting
        let generation = engineGate.generation
        engine.onStatus = { [weak self] status in
            DispatchQueue.main.async {
                guard let self, self.engineGate.isCurrent(generation) else { return }
                self.engineStatusChanged(status)
            }
        }
        engine.onEvent = { [weak self] event in
            DispatchQueue.main.async {
                guard let self, self.engineGate.isCurrent(generation) else { return }
                self.engineEvent(event)
            }
        }
        do { try engine.start() } catch {
            model.engineStatus = .failed(error.localizedDescription)
        }
    }

    /// Перезапуск по одному: старый процесс сначала останавливается, и только потом
    /// поднимается новый — два Python с моделями одновременно не живут. Запрос во время
    /// перезапуска вливается в него; конфигурация берётся на момент старта нового.
    ///
    /// Новый клиент встаёт на место старого сразу (S7): пока старый процесс останавливается, команды
    /// идут уже новому и ждут в нём запуска. Раньше они уходили умирающему: «запомнить слово» молча
    /// терялось, диктовка стартовала в процессе, которому оставались секунды.
    private func restartEngine() {
        guard engineGate.begin() else { return }
        let old = engine
        old.onStatus = nil
        old.onEvent = nil
        let fresh = EngineClient(config: Self.engineConfig(settings: model.settings, paths: paths))
        fresh.expectStart()
        engine = fresh
        // Перезапуск — наш, а не вина встречи в очереди: её повтор после падения остаётся при ней.
        meetingPipeline.engineRestartPlanned()
        model.engineStatus = .loading(L10n.isRussian ? "Перезапуск распознавания…" : "Restarting recognition…")
        AppLog.shared.event("engine", "restart requested")
        Task { [weak self] in
            await Task.detached { old.shutdownAndWait(timeout: 3) }.value
            guard let self else { return }
            self.engineGate.finish()
            fresh.reconfigure(Self.engineConfig(settings: self.model.settings, paths: self.paths))
            self.startEngine()
        }
    }

    private func engineStatusChanged(_ status: EngineClient.Status) {
        switch status {
        case .starting:
            model.engineStatus = .starting
        case .running:
            meetingPipeline.engineRunning()
            Task { await handshake() }
        case .restarting(let attempt, let delay):
            engineCrashes += 1
            upkeep.engineCrashes = engineCrashes
            AppLog.shared.event("engine", "crashed, restart \(attempt) in \(delay)s, crashes this session \(engineCrashes)")
            model.engineStatus = .loading(EngineRecovery.restarting(attempt: attempt, delay: delay, crashes: engineCrashes,
                                                                    russian: L10n.isRussian))
        case .stopped:
            break
        case .failed(let message):
            AppLog.shared.event("engine", "failed: \(LogLine.diagnostic(message))")
            model.engineStatus = .failed(message)
            meetingPipeline.failAll(message)
            upkeep.engineFailed()
        }
    }

    /// hello → warmup → power → словари.
    private func handshake() async {
        let ru = L10n.isRussian
        var missing: [String] = []
        // Рукопожатие старого поколения после перезапуска замолкает, а не правит новый статус. То же —
        // рукопожатие процесса, который упал и поднялся заново: у нового процесса оно своё.
        let generation = engineGate.generation
        handshakeRun += 1
        let run = handshakeRun
        let current = { [unowned self] in self.engineGate.isCurrent(generation) && run == self.handshakeRun }
        do {
            let hello = try await engine.hello(polishCLI: model.settings.polish.cli.rawValue)
            guard current() else { return }
            if case .object(let models)? = hello["models"] {
                missing = models.filter { $0.value.boolValue == false }.map(\.key).sorted()
                upkeep.missingModels = missing
            }
            model.engineNetworkBlocked = hello["network_blocked"]?.boolValue
            if case .object(let diarization)? = hello["diarization"] {
                upkeep.diarizationAvailable = diarization["available"]?.boolValue
            }
            applyPolishStatus(hello)
        } catch {
            guard current() else { return }
            handshakeFailed(error, message: error.localizedDescription, retry: true)
            return
        }
        // Первый запуск без моделей (и без сети) — не ошибка движка, а экран «Нужны модели» (П8, пункт 5).
        let needed = await modelsController.refresh(language: model.settings.language)
        guard current() else { return }
        if !needed.isEmpty {
            model.engineStatus = .failed(modelsController.blockedText(needed))
            return
        }
        model.engineStatus = .loading(ru ? "Загрузка моделей" : "Loading models")
        do {
            _ = try await engine.warmup(language: model.settings.language,
                                        polishBackend: WarmupPolicy.polishBackendToWarm(model.settings))
            guard current() else { return }
            model.engineStatus = .ready
            AppLog.shared.event("engine", "ready")
            upkeep.warmed()
            refreshFallbackProject()
        } catch {
            guard current() else { return }
            let tail = missing.isEmpty ? "" : (ru ? " · нет моделей: " : " · missing models: ") + missing.joined(separator: ", ")
            handshakeFailed(error, message: error.localizedDescription + tail, retry: false)
        }
        guard current() else { return }
        if let state = power?.current { _ = try? await engine.power(state) }
        await reloadGlossary()
        await glossaryLearning.engineReady()
        await loadProjectTerms()
        await sendCalendar()
        await sendHiddenTerms()
        refreshSources(rescan: false)
        await meetingFolders.migrate()
        await speakersController.engineReady()
        await polishExtras.engineReady()
    }

    /// Рукопожатие не удалось. Процесс умер — клиент перезапускает его сам, и статус ведёт он: «ошибка»
    /// поверх его «перезапуск через…» не ставится. Процесс жив, но `hello` остался без ответа —
    /// перезапустить его может только вторая ступень (S17); раньше статус оставался «ошибка» навсегда.
    private func handshakeFailed(_ error: Error, message: String, retry: Bool) {
        let gone = (error as? EngineError) == .crashed || (error as? EngineError) == .notRunning
        switch EngineRecovery.handshakeFailure(processGone: gone) {
        case .leaveToClient:
            AppLog.shared.event("engine", "handshake interrupted: process gone")
        case .secondStage:
            AppLog.shared.event("engine", "handshake failed")
            model.engineStatus = .failed(message)
            guard retry else { return }
            meetingPipeline.failAll(message)
            upkeep.engineFailed()
        }
    }

    private func engineEvent(_ event: EngineEvent) {
        switch event {
        case .partial(let sid, let text):
            if voiceEdit.partial(session: sid, text: text) { return }
            if polishExtras.partial(session: sid, text: text) { return }
            guard sid == session?.id, !text.isEmpty else { return }
            // Окно может прийти целиком заново или только новым куском.
            if text.hasPrefix(model.partialText) || model.partialText.isEmpty {
                model.partialText = text
            } else {
                model.partialText += " " + text
            }
        case .progress(let task, let stage, let done, let total, let detail, let progressSession, let eta):
            if modelsController.progress(task: task, done: done, total: total) { return }
            // ИИ встречи идёт своей очередью и не трогает состояние расшифровки.
            if task == "meeting_ai" { meetingAI.progress(stage: stage, done: done, total: total); return }
            // Клавишу отпустили: полоса в плашке, а пока ждём вторую модель или причёсывание — и «Вставить сразу».
            if task == "dictation" {
                if let progressSession, progressSession == session?.processingID, model.hud == .transcribing, total > 0 {
                    model.verifyStage = stage
                    let now = Date()
                    model.verifyProgress = (model.verifyProgress ?? DictationProgress(at: now)).expecting(eta, at: now)
                }
                return
            }
            meetingPipeline.progress(task: task, stage: stage, done: done, total: total, detail: detail)
        case .meetingDone(let done):
            meetingPipeline.meetingDone(done)
        case .error(let id, _, let code, let message):
            if !meetingPipeline.engineError(id: id, code: code, message: message) {
                // Не NSLog: системный журнал уезжает в sysdiagnose, а сообщение движка приходит сырым.
                AppLog.shared.error("engine", "error \(code): \(LogLine.diagnostic(message))")
            }
        case .polished(let sid, let text, let polished, let status, let doubts):
            latePolished(sid, text: text, polished: polished, status: status, doubts: doubts)
        case .final, .reply:
            break
        }
    }

    // MARK: причёсывание после вставки

    /// Вставка ушла сырой, причёсанный текст ещё в пути (`polish.late`). `polished` успел раньше
    /// записи в историю — ждёт её здесь же.
    private struct LateFix {
        var replaceable: Bool?
        var arrived: (text: String, polished: Bool, status: String?, doubts: [Doubt]?)?
    }
    private var lateFixes: [String: LateFix] = [:]

    private func lateInserted(_ id: String, replaceable: Bool) {
        var fix = lateFixes[id] ?? LateFix()
        fix.replaceable = replaceable
        lateFixes[id] = fix
        if let arrived = fix.arrived {
            applyLatePolish(id, arrived.text, polished: arrived.polished, status: arrived.status, doubts: arrived.doubts)
        }
    }

    private func latePolished(_ id: String, text: String, polished: Bool, status: String?, doubts: [Doubt]?) {
        var fix = lateFixes[id] ?? LateFix()
        guard fix.replaceable != nil else {
            fix.arrived = (text, polished, status, doubts)
            lateFixes[id] = fix
            // Сессия брошена (Esc, сбой) — записи не будет, ждать нечего.
            if session?.id != id { lateFixes[id] = nil }
            return
        }
        applyLatePolish(id, text, polished: polished, status: status, doubts: doubts)
    }

    /// Что из причёсывания готово на этом Mac: ответ `hello` — в модель.
    private func applyPolishStatus(_ hello: [String: JSONValue]) {
        if case .object(let backends)? = hello["polish"] {
            var available: [String: Bool] = [:]
            var reasons: [String: String] = [:]
            for (name, value) in backends {
                if case .object(let status) = value {
                    available[name] = status["available"]?.boolValue ?? false
                    reasons[name] = status["reason"]?.stringValue
                }
            }
            model.polishAvailable = available
            model.polishReasons = reasons
            if case .object(let cloud)? = backends["claude"] {
                var found: [String: String] = [:]
                if case .object(let map)? = cloud["found"] {
                    for (name, value) in map { found[name] = value.stringValue }
                }
                model.polishCLIFound = found
                model.polishCLIUsing = cloud["using"]?.stringValue
            }
        }
    }

    private func applyLatePolish(_ id: String, _ text: String, polished: Bool, status: String?, doubts: [Doubt]?) {
        let replaceable = lateFixes.removeValue(forKey: id)?.replaceable == true
        let ru = L10n.isRussian
        let backend = PolishBackend.claude.rawValue
        let polishedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard polished, !polishedText.isEmpty else {
            let lasting = status.map(PolishNotice.isLasting) ?? false
            if let status, lasting {
                model.polishAvailable[backend] = false
                if status == "auth" { model.polishReasons[backend] = "login" }
            }
            AppLog.shared.event("polish", "late \(status ?? "nil") — text stays unpolished")
            // Плашку новой записи не перебиваем; итог «причёсываю…» сменяем на причину.
            if let notice = PolishNotice.suffix(status: status, short: false), !lateHUDBusy {
                delivery.notice(ru ? "Текст вставлен как распознан" : "Inserted as recognized", notice)
            }
            return
        }
        model.polishAvailable[backend] = true; model.polishReasons[backend] = nil
        guard var entry = model.history.first(where: { $0.id == id }) else { return }
        // В истории — причёсанный текст, сырой остаётся в `rawText` («Вставить сырой»).
        if entry.rawText == nil { entry.rawText = entry.text }
        entry.text = polishedText
        if let doubts { entry = DoubtResolution.settle(entry, remaining: doubts) }
        replaceEntry(entry)
        AppLog.shared.event("polish", "late done replaceable=\(replaceable)")
        guard replaceable else { return }
        // Отправил или дописал раньше — подмены нет и карточки тоже: причёсанный текст в истории.
        delivery.queueFix(entryID: id, text: polishedText, summary: ru ? "Причёсано" : "Polished", quiet: true)
    }

    /// Идёт новая запись или расшифровка — карточку о прошлой вставке не показываем.
    private var lateHUDBusy: Bool {
        switch model.hud {
        case .recording, .transcribing: true
        default: false
        }
    }

    /// Обработчики и настройки рекордера: при запуске и после замены зависшего (`replaceRecorder`).
    private func wireRecorder(_ recorder: Recorder) {
        recorder.onFirstBuffer = { [weak self] url in
            let at = Perf.now
            DispatchQueue.main.async {
                guard let self, let session = self.session, session.wav == url else { return }
                self.perf?.mark(.firstBuffer, at: at)
                self.micHeard = true
                if self.micStartShown { self.micStartShown = false; self.model.micTrouble = nil }
                self.model.doctor.recordingAttempt?.receivedBuffer(for: session.id)
            }
        }
        recorder.onSilentInput = { [weak self] url, action in
            DispatchQueue.main.async {
                guard let self, self.session?.wav == url else { return }
                self.silentInput(action)
            }
        }
        recorder.onInputTrouble = { [weak self] url, trouble in
            DispatchQueue.main.async {
                guard let self, self.session?.wav == url else { return }
                self.inputTrouble(trouble)
            }
        }
        recorder.onWriteFailure = { [weak self] url in
            DispatchQueue.main.async {
                guard let self, self.session?.wav == url else { return }
                self.model.micTrouble = Self.incompleteAudio
                AppLog.shared.error("dictation", "audio backup write failed")
            }
        }
        recorder.onLevel = { [weak self] level in
            DispatchQueue.main.async { self?.pushLevel(level) }
        }
        recorder.voiceProcessing = model.settings.meetingLive.dictationVoiceProcessing
        recorder.setMicDevice(model.settings.micDeviceUID)
    }

    /// Пока звука нет, плашка об этом говорит, а зависший запуск пробуем заново (`MicStartWatch`).
    private func watchMicStart(_ id: String) {
        micStartTask?.cancel()
        micHeard = false
        micStartShown = false
        micStartedAt = Perf.now
        micStartTask = Task { [weak self] in
            var progress = MicStartWatch.Progress(at: Perf.now)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled, let self, self.session?.id == id, !self.micHeard,
                      case .recording = self.machine.state else { return }
                // На паузе звук и не должен идти.
                if let stage = progress.tick(at: Perf.now, paused: self.model.dictationPaused) { self.micStartStage(stage) }
            }
        }
    }

    private func micStartStage(_ stage: MicStartWatch.Stage) {
        AppLog.shared.event("mic", "no audio yet: \(stage)")
        let ru = L10n.isRussian
        micStartShown = true
        switch stage {
        case .quiet: micStartShown = false
        case .starting: model.micTrouble = ru ? "Включаю микрофон…" : "Turning the mic on…"
        case .restarting:
            model.micTrouble = ru ? "Микрофон не отвечает, пробую ещё раз…" : "The mic isn’t responding, retrying…"
            replaceRecorder()
        case .lost: model.micTrouble = ru ? "Микрофон не отвечает" : "The mic isn’t responding"
        }
    }

    /// Запуск завис внутри Core Audio, и прервать его нельзя: берём новый рекордер, старый закроется сам.
    /// Новый создаём не на главном потоке: Core Audio в этот момент может не отвечать.
    private func replaceRecorder() {
        guard !replacingRecorder else { return }
        replacingRecorder = true
        Task { [weak self] in
            let fresh = await Task.detached(priority: .userInitiated) { Recorder() }.value
            guard let self else { return }
            self.replacingRecorder = false
            // Пока создавали, старый ответил, запись закрывается или микрофон занят голосовой правкой.
            // «Запустился», но звука не дал — тоже меняем.
            var silent = false
            if case .recording = self.machine.state { silent = !self.micHeard }
            guard !self.recorderReady || silent, self.closingAudio == nil, !self.voiceEdit.isActive else { return }
            let stuck = self.recorder
            self.wireRecorder(fresh)
            self.recorder = fresh
            self.recorderReady = true
            stuck.abandon(file: self.session?.wav)
            self.updateWarm()
            AppLog.shared.event("mic", "recorder replaced: start hung")
            guard let current = self.session, let gate = self.startGate, case .recording = self.machine.state else { return }
            let wav = self.paths.recordings.appendingPathComponent("\(current.id)-\(self.recorderAttempt).wav")
            self.session?.wav = wav
            fresh.onPCM = { pcm in gate.push(pcm) }
            self.startRecorder(current.id, wav: wav)
        }
    }

    private func startRecorder(_ id: String, wav: URL) {
        let recorder = self.recorder
        recorderReady = false
        recorderAttempt += 1
        let attempt = recorderAttempt
        recorder.beginAsync(to: wav) { [weak self] error in
            DispatchQueue.main.async {
                // Ответ брошенного рекордера к этой записи уже не относится.
                guard let self, self.recorder === recorder else { return }
                // Опоздавший ответ прошлой записи не значит, что вход готов для этой.
                if self.recorderAttempt == attempt { self.recorderReady = true }
                self.recorderStarted(id, error: error)
            }
        }
    }

    // MARK: хоткеи и машина состояний

    /// `pressedAt` — время самого нажатия: короткий тап при занятом главном потоке остаётся коротким.
    private func hotkey(_ event: HotkeyMonitor.Event, at pressedAt: Double) {
        if event == .holdBegan || event == .togglePressed, MenuVoice.phase(machine.state) != .recording {
            model.doctor.recordingAttempt = RecordingAttempt(event == .holdBegan ? .hold : .toggle)
            if voiceEdit.isActive {
                model.doctor.recordingAttempt?.refusal = L10n.isRussian ? "Идёт голосовая правка." : "A voice edit is in progress."
                return
            }
            if machine.state.isBusy {
                model.doctor.recordingAttempt?.refusal = L10n.isRussian ? "Ещё идёт обработка предыдущей диктовки." : "The previous dictation is still being processed."
            }
        }
        // В браузере удержание без поля ввода — не диктовка (⌘+клик по вкладке, 2026-11-09).
        // Только старт: остановку записи без рук тем же нажатием не трогаем.
        if event == .holdBegan, machine.state == .idle, let front = NSWorkspace.shared.frontmostApplication,
           let bundleID = front.bundleIdentifier, BrowserHoldGuard.browsers.contains(bundleID) {
            let field = FocusedField.snapshot(readValue: false)
            if !BrowserHoldGuard.allowsStart(frontBundleID: bundleID, field: field) {
                model.doctor.recordingAttempt?.refusal = field?.editable == .unknown
                    ? (L10n.isRussian ? "Браузер не подтвердил поле ввода. Можно начать из меню." : "The browser couldn’t confirm the focused field. Start from the menu.")
                    : (L10n.isRussian ? "Курсор вне текстового поля. Можно начать из меню." : "Focus is outside a text field. Start from the menu.")
                AppLog.shared.event("keys", "holdBegan ignored: browser focus \(field?.editable == .unknown ? "unconfirmed" : "not editable")")
                hotkeys.holdIgnored()
                let quiet = min(CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown),
                                CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown))
                // Клик и клавиши меряются от «сейчас», а нажатие — от своего времени.
                if browserRefusals.refused(at: pressedAt, quietFor: quiet - (Perf.now - pressedAt)) {
                    delivery.notice(L10n.isRussian ? "Запись не началась" : "Recording didn’t start",
                                    field?.editable == .unknown
                                        ? (L10n.isRussian ? "Не вижу поля ввода. Начните из меню" : "No text field found. Start from the menu")
                                        : (L10n.isRussian ? "Поставьте курсор в поле ввода" : "Click into a text field first"))
                }
                return
            }
        }
        let lag = Int((Perf.now - pressedAt) * 1000)
        let input: DictationInput
        switch event {
        case .holdBegan: input = .holdBegan(at: pressedAt)
        case .holdEnded: input = .holdEnded(at: pressedAt)
        case .togglePressed: input = .togglePressed(at: pressedAt)
        case .cancel: input = .cancel
        case .latch: input = .latch
        }
        let before = machine.state
        let effects = machine.handle(input)
        // Диагностика: клавиши диктовки и что с ними сделала машина. Без текста диктовки.
        AppLog.shared.event("keys", "\(event) state=\(before) effects=\(effects) meeting=\(meetingRecorder != nil)"
            + (lag >= 50 ? " lag=\(lag) ms" : ""))
        apply(effects)
        if effects.isEmpty, event == .holdBegan || event == .togglePressed, before.isBusy { nudgeBusy() }
    }

    /// Нажатие пришло в расшифровку или вставку и пропало (`droppedPresses`): раньше — молча.
    /// Теперь плашка пару секунд говорит, что новая запись начнётся после вставки.
    private func nudgeBusy() {
        guard model.hud == .transcribing else { return }
        model.busyHint = true
        busyHintTask?.cancel()
        busyHintTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            self?.model.busyHint = false
        }
    }

    private func apply(_ effects: [DictationEffect]) {
        for effect in effects {
            switch effect {
            case .startRecording(let id): beginRecording(id)
            case .stopRecording(let id): endRecording(id)
            case .discardRecording(let id): discardRecording(id, linger: machine.doubleTapEnabled)
            case .cancelRecording(let id): cancelRecording(id)
            case .insertResult(let id): Task { await insert(id) }
            case .showError(let message): showError(message)
            case .abandonTranscription(let id): abandonTranscription(id)
            case .abortInsertion(let id): abortedInserts.insert(id)
            }
        }
        let menuPhase = MenuVoice.phase(machine.state)
        if model.menuVoicePhase != menuPhase { model.menuVoicePhase = menuPhase }
        // Подсказка в плашке: держат клавишу или уже без рук. Только отображение.
        if case let .recording(_, _, toggled) = machine.state, model.recordingHandsFree != toggled {
            model.recordingHandsFree = toggled
        }
        // Esc ловится вне записи, пока идёт расшифровка или вставка (H2).
        rearmEscape()
    }

    private func beginRecording(_ id: String) {
        let ru = L10n.isRussian
        guard Permissions.microphoneAuthorized else {
            model.doctor.recordingAttempt?.refusal = ru ? "Нет доступа к микрофону." : "Microphone access is unavailable."
            AppLog.shared.event("keys", "start ignored: microphone access unavailable")
            // Отказ сообщаем один раз, а не на каждое нажатие; подробности — в «Диагностике» (R7).
            if upkeep.shouldReportMicrophoneDenied() {
                model.beginHUDSession(id)
                apply(machine.handle(.failure(ru ? "Нет доступа к микрофону. Настройки → Приватность и данные → Доступ"
                                                 : "No microphone access. Settings → Privacy & Data → Access")))
            } else {
                apply(machine.handle(.reset))
            }
            return
        }
        model.beginHUDSession(id)
        // П10 р4 Р4-4л: в поле пароля не записываем вовсе — ни причёсывания, ни истории, ни агентов.
        if let refusal = SecureDictation.refusal(secureInput: SecureInput.enabled, field: nil) {
            model.doctor.recordingAttempt?.refusal = refusal
            logSecureRefusal("hold", field: nil)
            apply(machine.handle(.failure(refusal))); return
        }
        let settings = model.settings
        model.doctor.recordingAttempt?.session = id
        if perf?.session != id {
            // Прошлая диктовка ещё проверяет вставку (машина свободна после ⌘V) — её строку допишем позже.
            if let old = perf, old.session != id { lingeringPerf = old }
            perf = DictationPerf(session: id)
            droppedAtStart = machine.droppedPresses
        }
        let wav = paths.recordings.appendingPathComponent("\(id).wav")
        let frontApp = NSWorkspace.shared.frontmostApplication
        let bundleID = frontApp?.bundleIdentifier ?? ""

        // Шаг 1, п. 1–2: сначала запись и плашка. Микрофон стартует на своей очереди (холодный
        // `AVAudioEngine` — до секунды на Bluetooth), звук копится в шлюзе до `start` движку.
        let gate = StartGate<Data>()
        startGate = gate
        recorder.onPCM = { pcm in gate.push(pcm) }
        session = Session(id: id, frontBundleID: bundleID, agentAtStart: false, wav: wav, language: settings.language, project: nil,
                          sources: settings.extraSources, polish: nil)
        model.recordingLanguage = settings.language
        session?.menuTarget = pendingMenuTarget
        pendingMenuTarget = nil
        perf?.begin("recorder.start")
        startRecorder(id, wav: wav)
        watchMicStart(id)
        delivery.recordingBegan()
        hotkeys.isRecording = true
        upkeep.recordingStarted(meetingRecording: meetingRecorder != nil)
        hudHideTask?.cancel()
        model.partialText = ""
        model.micTrouble = nil
        silentSession = nil
        droppedVoiceProcessing = false
        model.levels = Array(repeating: 0, count: model.levels.count)
        model.elapsed = 0
        model.hud = .recording
        recordingStartedAt = Date()
        dictationClock = MeetingClock(startedAt: recordingStartedAt.timeIntervalSince1970)
        model.dictationPaused = false
        elapsedTimer?.invalidate()
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let clock = self.dictationClock else { return }
                LiveFeed.tickElapsed(clock.elapsed(at: Date().timeIntervalSince1970), model: self.model)
            }
        }

        // Потом план: заголовок окна, агенты, проект и домен страницы — вне главного потока.
        let name = frontApp?.localizedName ?? ""
        let pid = frontApp?.processIdentifier ?? 0
        let bundlePath = frontApp?.bundleURL?.path
        let ownApp = pid == ProcessInfo.processInfo.processIdentifier
        let agentCLIs = settings.agentPolicy.agentCLIs
        let autoProject = settings.codeAutoProject && frontApp != nil && !ownApp
        let inspector = self.inspector
        let detector = self.projectDetector
        perf?.begin("plan")
        planTask = Task { [weak self] in
            let scan = await Task.detached(priority: .userInitiated) {
                let front = inspector.describe(bundleID: bundleID, name: name, pid: pid, agentCLIs: agentCLIs)
                let detected = autoProject ? detector.detect(pid: pid, bundlePath: bundlePath,
                                                             windowTitle: front.windowTitle, agentNames: agentCLIs) : nil
                let host = pid > 0 ? PolishContextReader.host(bundleID: bundleID, pid: pid) : nil
                return StartScan(front: front, detected: detected, host: host)
            }.value
            self?.planRecording(id, scan: scan, gate: gate)
        }
    }

    /// Что выяснили о приложении впереди вне главного потока (шаг 1, п. 1).
    private struct StartScan: Sendable {
        let front: FrontApp
        let detected: String?
        let host: String?
    }

    /// План диктовки по приложению впереди и `start` движку; копившийся звук уходит следом.
    private func planRecording(_ id: String, scan: StartScan, gate: StartGate<Data>) {
        // Запись успели отменить (Esc, короткое нажатие) — движок о ней не узнаёт.
        guard var current = session, current.id == id, startGate === gate else { gate.close(); return }
        perf?.end("plan")
        var settings = model.settings
        settings.language = current.language
        let front = scan.front
        let agent = settings.agentPolicy.isAgent(front)
        let project = resolveProject(detected: scan.detected)
        // В агентных приложениях полировка по умолчанию выключена — независимо от блока сомнений (§6 решений).
        // Сценарий по приложению и сайту, разовый режим ⌃⌘E/⌃⌘J (П6-А, polishExtras).
        var polishPlan = polishExtras.plan(front: front, isAgent: settings.agentPolicy.isAgent(front), host: scan.host)
        // ⌃⌘K (D6): команду разбирает движок по тексту как сказано — без причёсывания.
        let command = voiceIntents.consumeArmed()
        if command { polishPlan.polish = nil }
        // Причёсывание после вставки (2026-10-21): сырой текст — сразу, причёсанный подменяет его следом.
        if let request = polishPlan.polish,
           PolishRequest.allowsLate(request, autoEnter: polishPlan.autoEnter, command: command) {
            polishPlan.polish?.late = true
        }
        let polish = polishPlan.polish
        // Снимок поля — после старта записи (R1), но до `start` движку: звук ждёт в шлюзе.
        let startField = FocusedField.snapshot()
        // П10 р4 Р4-4л: AX-роль поля — до контекста поля и причёсывания (поле пароля без защищённого ввода).
        // Движок о такой записи не узнаёт вовсе.
        if let refusal = SecureDictation.refusal(secureInput: SecureInput.enabled, field: startField) {
            model.doctor.recordingAttempt?.refusal = refusal
            logSecureRefusal("start", field: startField)
            discardRecording(id); apply(machine.handle(.failure(refusal))); return
        }

        // Движок слушает stdin по порядку: `start` уходит раньше первого `audio` — шлюз открываем после.
        let engine = self.engine
        let language = polishPlan.language ?? current.language
        model.recordingLanguage = language
        engine.startSession(id, language: language, project: project,
                            verify: settings.verify, agent: agent, sources: settings.extraSources, polish: polish,
                            languages: polishPlan.language != nil ? [] : LanguageChoice.request(settings: settings, preferred: Locale.preferredLanguages),
                            extra: polishExtras.startFields())
        gate.open { pcm in engine.sendAudio(session: id, pcm: pcm) }
        current = Session(id: id, frontBundleID: front.bundleID, agentAtStart: agent, wav: current.wav, language: language,
                          project: project, sources: current.sources, polish: polish,
                          file: current.file, stoppedAt: current.stoppedAt, menuTarget: current.menuTarget)
        current.started = true
        current.startField = startField
        current.polishPlan = polishPlan
        current.command = command
        session = current
        let contextSent = polishExtras.recordingStarted(session: id, plan: polishPlan, field: current.startField,
                                                        bundleID: front.bundleID)
        session?.polishContextSent = contextSent
        agentVoice.recordingBegan(project: project)
    }

    /// Микрофон запустился (или нет) на своей очереди.
    private func recorderStarted(_ id: String, error: Error?) {
        guard session?.id == id else { return }
        perf?.end("recorder.start")
        AppLog.shared.event("keys", "recorder started error=\(error.map { String(describing: $0) } ?? "nil")")
        guard let error else {
            upkeep.gate.succeeded("recorder")
            if model.dictationPaused { recorder.isPaused = true }  // паузу нажали, пока вход запускался
            // Микрофон «запустился», но звука нет — так выглядит залипший после смены устройств вход.
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self, self.session?.id == id, self.perf?.session == id, self.perf?.hasFirstBuffer == false else { return }
                AppLog.shared.event("keys", "no audio buffers 2 s after start")
            }
            return
        }
        startGate?.close()
        startGate = nil
        planTask?.cancel()
        if session?.started == true { engine.cancel(session: id) }
        session = nil
        stopRecordingUI()
        // Микрофон занят или ещё не проснулся — повтор с паузой, пока клавиша держится (R7).
        if case .recording = machine.state, case .retry(let after) = upkeep.gate.transient("recorder") {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(after * 1_000_000_000))
                guard let self, case .recording(let active, _, _) = self.machine.state,
                      active == id, self.session == nil else { return }
                self.beginRecording(id)
            }
            return
        }
        upkeep.gate.succeeded("recorder")
        model.doctor.recordingAttempt?.refusal = error.localizedDescription
        apply(machine.handle(.failure(error.localizedDescription)))
    }

    /// Залипший микрофон (`SilentInputWatch`): запись идёт, Recorder переподключает вход — говорим, что происходит.
    /// Вход не запустился посреди записи (сменилось устройство): рекордер повторяет сам, плашка говорит, что происходит.
    private func inputTrouble(_ trouble: Recorder.InputTrouble) {
        AppLog.shared.event("mic", "input trouble: \(trouble)")
        let ru = L10n.isRussian
        switch trouble {
        case .retrying: model.micTrouble = ru ? "Переподключаю микрофон…" : "Reconnecting the mic…"
        case .lost: model.micTrouble = ru ? "Микрофон не отвечает" : "The mic isn’t responding"
        case .recovered: model.micTrouble = nil
        }
    }

    private func silentInput(_ action: SilentInputWatch.Action) {
        AppLog.shared.event("mic", "silent input: \(action)")
        let ru = L10n.isRussian
        switch action {
        case .none:
            return
        case .dropVoiceProcessing:
            model.micTrouble = ru ? "Без шумоподавления…" : "Turning off noise suppression…"
            // С обработкой голоса вход отдавал нули — выключаем её и в Настройках, иначе следующая запись повторит.
            var settings = model.settings
            settings.meetingLive.dictationVoiceProcessing = false
            applySettings(settings)
            droppedVoiceProcessing = true
        case .reconnect:
            model.micTrouble = ru ? "Переподключаю микрофон…" : "Reconnecting the mic…"
        case .warn:
            model.micTrouble = ru ? "Микрофон молчит" : "The mic is silent"
            silentSession = session?.id
        case .recovered:
            silentSession = nil  // звук пошёл: пустой итог уже не про вход
            // Шумоподавление уже выключено и в Настройках; помнить об этом всю запись незачем — только в журнале.
            model.micTrouble = nil
        }
    }

    /// Удаление диктовки из карточки: запись и звук уходят из истории, в памяти — то же, что в файле.
    private func deleteEntry(_ entry: HistoryEntry) {
        model.history.removeAll { $0.id == entry.id }
        history.remove(id: entry.id) { [weak self] in self?.prune() }
    }

    /// Пауза диктовки из плашки: звук не идёт движку, таймер стоит.
    private func toggleDictationPause() {
        guard model.hud == .recording, var clock = dictationClock else { return }
        let now = Date().timeIntervalSince1970
        // Пауза при удержании: дальше запись идёт без рук, иначе отпускание клавиши тут же отправит текст.
        if !clock.isPaused, case .recording(_, _, false) = machine.state {
            apply(machine.handle(.latch))
        }
        if clock.isPaused { clock.resume(at: now) } else { clock.pause(at: now) }
        dictationClock = clock
        recorder.isPaused = clock.isPaused
        model.dictationPaused = clock.isPaused
        AppLog.shared.event("dictation", clock.isPaused ? "paused" : "resumed")
    }

    private func stopRecordingUI() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        dictationClock = nil
        model.dictationPaused = false
        hotkeys.isRecording = false
        upkeep.recordingStopped()
    }

    private func endRecording(_ id: String) {
        perf?.mark(.release)
        stopRecordingUI()
        guard session?.id == id else {
            apply(machine.handle(.failure(L10n.isRussian ? "Запись не сохранилась" : "Recording was not saved")))
            return
        }
        let waited = Perf.now - micStartedAt
        if MicStartWatch.failsStop(heard: micHeard, after: waited) {
            // Звука не было вовсе: не ждём зависший запуск и не распознаём пустоту.
            AppLog.shared.event("mic", "stopped without audio after \(Int(waited * 1000)) ms")
            discardRecording(id)
            apply(machine.handle(.failure(L10n.isRussian ? "Микрофон не включился, звука нет. Попробуйте ещё раз"
                                                         : "The mic didn’t start, no audio. Try again")))
            if !recorderReady { replaceRecorder() }
            return
        }
        let stop = recorder.endAsync()
        let field = FocusedField.snapshot(readValue: false)
        let refusal = SecureDictation.stopRefusal(secureInput: SecureInput.enabled, field: field)
        closingAudio = (id, stop, refusal != nil)
        if refusal != nil {
            logSecureRefusal("stop", field: field)
            startGate?.close()
            startGate = nil
            planTask?.cancel()
        }
        session?.stoppedAt = Date()
        model.hud = .transcribing
        var settings = model.settings
        let engine = self.engine
        let plan = planTask
        let perf = self.perf
        perf?.begin("engine.final")
        Task {
            let closed = await stop.value()
            defer {
                if self.closingAudio?.id == id { self.closingAudio = nil }
            }
            guard self.session?.id == id else { return }
            guard let file = closed else {
                self.discardRecording(id)
                self.apply(self.machine.handle(.failure(L10n.isRussian ? "Запись не сохранилась" : "Recording was not saved")))
                return
            }
            if let refusal {
                self.dropSecureRecording(id, file: file, refusal: refusal)
                return
            }
            self.session?.file = file
            // План решается после старта записи; короткая фраза может закончиться раньше него.
            await plan?.value
            guard let planned = self.session, planned.id == id else { return }
            guard planned.started else {
                self.recordFailure(id: id, file: file, message: L10n.isRussian
                    ? "Не удалось запустить расшифровку" : "Transcription could not start")
                return
            }
            let current = planned
            settings.language = current.language
            if current.polishPlan?.language != nil { settings.autoLanguage = false }
            let wait = current.agentAtStart ? 5000 : 0
            // Потоковый черновик — последний запасной текст, если не удастся ни stop, ни повтор по файлу (D2).
            let partial = self.model.partialText
            self.closingAudio = nil
            var result: DictationResult
            do {
                result = try await engine.stop(session: id, waitVerifierMs: wait, audioSeconds: file.seconds,
                                               polishing: current.polish != nil)
                perf?.mark(.engineFinal)
                perf?.end("engine.final", result.timings.breakdown)
                if self.perf?.session == id { self.engineBreakdown = result.timings.breakdown }
            } catch is CancellationError {
                return
            } catch {
                // Движок упал или не ответил — WAV на диске, распознаём его целиком (§6).
                do {
                    guard file.complete else { throw EngineError.engine(code: "audio_write", message: Self.incompleteAudio) }
                    let retryID = "retry-" + id
                    if self.session?.id == id { self.session?.retryID = retryID }
                    result = try await self.retryFile(file.url, sessionID: retryID, settings: settings, project: current.project,
                                                      sources: current.sources, polish: current.polish)
                } catch {
                    guard let fallback = DictationResult.rawFallback(session: id, partial: partial,
                                                                     language: settings.language) else {
                        // Брошенная по Esc уже в истории с аудио — ошибку не показываем.
                        if self.abandonedSessions.remove(id) != nil { self.finishCancelled(id, result: nil, keepAudio: true); return }
                        self.recordFailure(id: id, file: file, message: error.localizedDescription)
                        return
                    }
                    result = fallback
                    self.draftSessions.insert(id)  // текст — только черновик: аудио для повтора сохраняем
                }
            }
            if self.abandonedSessions.remove(id) != nil {
                // Вместо итога — черновик: полный текст ещё можно получить по звуку, поэтому он остаётся.
                let draftOnly = self.draftSessions.remove(id) != nil
                self.finishCancelled(id, result: result, keepAudio: draftOnly || self.model.settings.keepAudio)
                return
            }
            guard self.machine.currentSession == id else { return }
            self.session?.result = result
            // Текст готов: полоса добегает до конца, пока идёт вставка (DictationProgress).
            self.model.verifyProgress = self.model.verifyProgress?.finished(at: Date())
            self.apply(self.machine.handle(.resultReady))
        }
    }

    /// Повтор по файлу; если движок перезапускается — ждём его до 20 с.
    private func retryFile(_ url: URL, sessionID: String, settings: MostikSettings, project: String?, sources: [String],
                           polish: PolishRequest?) async throws -> DictationResult {
        // Движок окончательно не запустился — ждать нечего, сразу ошибка вместо 20 с «расшифровки».
        if case .failed = model.engineStatus, !engine.isRunning { throw EngineError.notRunning }
        for _ in 0..<40 where !engine.isRunning { try await Task.sleep(nanoseconds: 500_000_000) }
        return try await engine.transcribeFile(path: url.path, language: settings.language, project: project, sessionID: sessionID,
                                               sources: sources, polish: polish,
                                               languages: LanguageChoice.request(settings: settings,
                                                                                 preferred: Locale.preferredLanguages))
    }

    /// П10 р5: запись в поле пароля — без звука, расшифровки и истории; причина в плашке.
    /// Отказ по защищённому вводу — в лог с причиной: флаг общий на систему, и без держателя застрявший
    /// `loginwindow` неотличим от настоящего поля пароля.
    private func logSecureRefusal(_ stage: String, field: FieldSnapshot?) {
        let flag = SecureInput.enabled
        AppLog.shared.event("secure", SecureDictation.diagnostic(stage: stage, secureInput: flag,
                                                                 holder: flag ? SecureInput.holder : nil, field: field))
    }

    private func dropSecureRecording(_ id: String, file: RecordingFile, refusal: String) {
        try? FileManager.default.removeItem(at: file.url)
        startGate?.close()
        startGate = nil
        planTask?.cancel()
        // План ещё не отправил `start` — движку отменять нечего, а `planRecording` увидит пустую сессию.
        if session?.id != id || session?.started == true { engine.cancel(session: id) }
        polishExtras.cancelStream(session: id)
        if session?.id == id { session = nil }
        model.partialText = ""
        apply(machine.handle(.failure(refusal)))
    }

    /// `linger` — короткий тап: за ним может прийти второй, вход закрываем чуть позже.
    private func discardRecording(_ id: String, linger: Bool = false) {
        stopRecordingUI()
        if let current = session, current.id == id {
            recorder.discardAsync(file: current.wav, linger: linger)
        }
        startGate?.close()
        startGate = nil
        planTask?.cancel()
        // `start` ещё не ушёл — движку отменять нечего.
        if session?.id != id || session?.started == true { engine.cancel(session: id) }
        polishExtras.cancelStream(session: id)
        if session?.id == id { session = nil }
        model.partialText = ""
        model.hud = .hidden
    }

    /// Решение 6: отмена идущей записи (Esc, «Отмена», ⌥+буква) не теряет сказанное — запись уходит в историю
    /// «отменено» с черновиком, а полный текст дописывает `recognizeCancelled`.
    /// Случайное нажатие (`CancelledDictation.keeps`), `start` ещё не ушёл или в фокусе поле пароля —
    /// запись выбрасывается, как раньше.
    private func cancelRecording(_ id: String) {
        let draft = model.partialText
        let seconds = dictationClock?.elapsed(at: Date().timeIntervalSince1970) ?? 0
        guard let current = session, current.id == id, current.started,
              CancelledDictation.keeps(draft: draft, seconds: seconds),
              SecureDictation.stopRefusal(secureInput: SecureInput.enabled,
                                          field: FocusedField.snapshot(readValue: false)) == nil else {
            discardRecording(id)
            return
        }
        stopRecordingUI()
        let stop = recorder.endAsync()
        startGate?.close()
        startGate = nil
        planTask?.cancel()
        engine.cancel(session: id)
        polishExtras.cancelStream(session: id)
        session = nil
        model.partialText = ""
        let hasDraft = !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let entry = HistoryEntry(id: id, text: draft, language: current.language, outcome: HistoryEntry.cancelledOutcome, verifier: "off")
        delivery.notice(L10n.isRussian ? "Отменено" : "Cancelled", hasDraft ? Self.cancelledKept : Self.cancelledRecognizing,
                        session: id, copy: id)
        let keepAudio = model.settings.keepAudio
        // Звук нужен до конца распознавания; не хранить его (Настройки) — дело `recognizeCancelled`.
        history.recordCancelled(entry, after: stop) { [weak self] saved, _ in
            guard let self else { return }
            guard let saved else {
                let wanted = self.copyWhenReady.removeValue(forKey: id) != nil
                if self.ownsHUD(id), !hasDraft || wanted { self.cancelledNotice(L10n.isRussian ? "Запись не сохранилась" : "Recording was not saved", id) }
                return
            }
            self.insertCancelled(saved)
            self.recognizeCancelled(saved, session: current, keepAudio: keepAudio)
        }
        AppLog.shared.event("dictation", "cancelled while recording: kept, draft=\(hasDraft)")
    }

    private static var cancelledKept: String {
        L10n.isRussian ? "Текст в истории" : "Text is in History"
    }
    private static var cancelledRecognizing: String {
        L10n.isRussian ? "Распознаю текст для истории…" : "Transcribing it for History…"
    }

    /// `copy` — на плашке есть «Скопировать»: текст уже есть или вот-вот будет.
    private func cancelledNotice(_ detail: String, _ id: String, copy: Bool = false) {
        delivery.notice(L10n.isRussian ? "Отменено" : "Cancelled", detail, session: id, copy: copy ? id : nil)
    }

    /// «Скопировать» на плашке отмены. Только в буфер: вставку человек сам же и отменил, а курсор остался в поле.
    private func copyCancelled(_ id: String) {
        let entry = model.history.first { $0.id == id }
        switch CancelledDictation.copyStep(text: entry?.text, recognizing: model.recognizingCancelled.contains(id)) {
        case .now:
            if let entry { finishCopy(entry, unchangedSince: nil) }
        case .whenReady:
            copyWhenReady[id] = delivery.clipboardChangeCount
            cancelledNotice(L10n.isRussian ? "Скопирую, когда распознаю" : "Will copy once transcribed", id)
        case .nothing:
            cancelledNotice(L10n.isRussian ? "Текст не распознан" : "Text not transcribed", id)
        }
    }

    private func finishCopy(_ entry: HistoryEntry, unchangedSince: Int?) {
        Task {
            if await self.delivery.copy(entry.deliverableText, unchangedSince: unchangedSince) {
                self.delivery.notice(L10n.isRussian ? "Текст скопирован" : "Text copied",
                                     L10n.isRussian ? "Вставьте ⌘V там, где нужно" : "Paste with ⌘V where you need it", session: entry.id)
            } else {
                // Пока распознавали, скопировали другое: не затираем, кнопка остаётся.
                self.cancelledNotice(Self.cancelledKept, entry.id, copy: true)
            }
        }
    }

    private func insertCancelled(_ entry: HistoryEntry) {
        guard !model.history.contains(where: { $0.id == entry.id }) else { return }
        let index = model.history.firstIndex { $0.createdAt < entry.createdAt } ?? model.history.endIndex
        model.history.insert(entry, at: index)
    }

    /// Полный текст отменённой записи по её файлу — в фоне: новая диктовка в движке идёт первой.
    /// Без второй модели и причёсывания: текст нужен на случай промаха, а не для вставки прямо сейчас.
    private func recognizeCancelled(_ entry: HistoryEntry, session current: Session, keepAudio: Bool) {
        let id = entry.id
        guard let path = entry.audioPath else {
            if let since = copyWhenReady.removeValue(forKey: id), !entry.text.isEmpty { finishCopy(entry, unchangedSince: since) }
            if entry.text.isEmpty, ownsHUD(id) { cancelledNotice(L10n.isRussian ? "Текст не распознан" : "Text not transcribed", id) }
            return
        }
        var settings = model.settings
        settings.language = current.language
        let languages = current.polishPlan?.language != nil ? []
            : LanguageChoice.request(settings: settings, preferred: Locale.preferredLanguages)
        let engine = self.engine
        model.recognizingCancelled.insert(id)
        Task {
            var result: DictationResult?
            do {
                if case .failed = self.model.engineStatus, !engine.isRunning { throw EngineError.notRunning }
                result = try await engine.transcribeFile(path: path, language: current.language, project: current.project,
                                                         sessionID: "cancelled-" + id, sources: current.sources,
                                                         languages: languages, extra: ["verify": .bool(false)])
            } catch {
                AppLog.shared.error("dictation", "cancelled recording not transcribed: \(LogLine.diagnostic(error.localizedDescription))")
            }
            self.finishCancelled(id, result: result, keepAudio: keepAudio)
        }
    }

    /// Распознавание отменённой диктовки кончилось (nil — не вышло): дописать текст, убрать тишину и лишний звук.
    /// Итог говорим в плашке, только если текста до этого не было: иначе она уже сказала, что он в истории.
    private func finishCancelled(_ id: String, result: DictationResult?, keepAudio: Bool) {
        model.recognizingCancelled.remove(id)
        let copySince = copyWhenReady.removeValue(forKey: id)
        // Пока распознавали, запись могли удалить или вернуть в историю: берём её текущее состояние.
        guard var latest = model.history.first(where: { $0.id == id }) else { return }
        let announce = latest.text.isEmpty && ownsHUD(id)
        guard let result else {
            // Звук остаётся и без «Хранить звук»: по нему ещё можно распознать снова (R5).
            if let copySince, !latest.text.isEmpty { finishCopy(latest, unchangedSince: copySince) }  // есть хотя бы черновик
            if announce {
                cancelledNotice(L10n.isRussian ? "Текст не распознан, звук в истории" : "Not transcribed, audio is in History", id)
            }
            return
        }
        let text = result.insertable.text
        switch CancelledDictation.outcome(recognized: text, current: latest.text) {
        case .drop:
            deleteEntry(latest)
            if announce { cancelledNotice(L10n.isRussian ? "Речи не слышно" : "No speech detected", id) }
            return
        case .update:
            latest.text = text
            latest.rawText = result.rawTextForHistory
            latest.doubts = result.doubts
            latest.corrections = result.corrections
            latest.language = result.language
            latest.verifier = result.verifier
        case .keepText:
            break
        }
        if !keepAudio, let path = latest.audioPath {
            try? FileManager.default.removeItem(atPath: path)
            latest.audioPath = nil
        }
        replaceEntry(latest)
        if let copySince {
            finishCopy(latest, unchangedSince: copySince)
        } else if announce {
            cancelledNotice(Self.cancelledKept, id, copy: true)
        }
    }

    /// Esc во время расшифровки (H2): машина уже свободна, движок досчитывает. Сразу пишем
    /// в историю «отменено» с аудио и черновиком, готовый текст допишет `finishCancelled`.
    private func abandonTranscription(_ id: String) {
        guard let current = session, current.id == id else { return }
        let entry = HistoryEntry(id: id, text: model.partialText, language: current.language,
                                 audioSeconds: current.file?.seconds ?? 0, audioPath: current.file?.retryPath,
                                 outcome: "cancelled", verifier: "off")
        if let closing = closingAudio, closing.id == id {
            closingAudio = nil
            if closing.secure || !current.started {
                // Ещё не подтвердили безопасное поле или уже попали в поле пароля.
                discardRecording(id)
                delivery.notice(L10n.isRussian ? "Отменено" : "Cancelled",
                                L10n.isRussian ? "Запись удалена" : "Recording discarded", session: id)
                return
            }
            session = nil
            model.partialText = ""
            startGate?.close()
            startGate = nil
            engine.cancel(session: id)
            polishExtras.cancelStream(session: id)
            let title = L10n.isRussian ? "Отменено" : "Cancelled"
            delivery.notice(title, L10n.isRussian ? "Закрываю запись…" : "Closing recording…", session: id, autoHide: false)
            let keepAudio = model.settings.keepAudio
            history.recordCancelled(entry, after: closing.stop) { [weak self] saved, persisted in
                guard let self else { return }
                if let saved {
                    self.insertCancelled(saved)
                    self.recognizeCancelled(saved, session: current, keepAudio: keepAudio)
                }
                guard self.ownsHUD(id), case .notice = self.model.hud else { return }
                let detail = persisted
                    ? (L10n.isRussian ? "Запись в истории" : "Recording in history")
                    : (L10n.isRussian ? "Не удалось сохранить запись на диск" : "Could not save recording to disk")
                self.delivery.notice(title, detail, session: id, copy: self.model.recognizingCancelled.contains(id) ? id : nil)
            }
            return
        }
        abandonedSessions.insert(id)
        model.recognizingCancelled.insert(id)
        model.history.insert(history.record(entry), at: 0)  // Р5-1л: в памяти — то, что в файле
        session = nil
        model.partialText = ""
        cancelledNotice(entry.text.isEmpty ? Self.cancelledRecognizing : Self.cancelledKept, id, copy: true)
    }

    private func insert(_ id: String) async {
        guard let current = session, current.id == id, let result = current.result, let file = current.file else {
            apply(machine.handle(.reset))
            return
        }
        let ru = L10n.isRussian
        let settings = model.settings
        // Обработка не дала текста, а сырой есть — вставляем сырой, а не ничего (D2).
        var text = result.insertable.text
        if text.isEmpty {
            if EmptyDictation.keepsAudio(seconds: file.seconds, silentInput: silentSession == id), file.retryPath != nil,
               SecureDictation.stopRefusal(secureInput: SecureInput.enabled, field: FocusedField.snapshot(readValue: false)) == nil {
                let entry = HistoryEntry(id: id, text: "", language: result.language, audioSeconds: file.seconds,
                                         audioPath: file.retryPath, outcome: "failed", verifier: result.verifier)
                model.history.insert(history.record(entry), at: 0)  // Р5-1л: в памяти — то, что в файле
                AppLog.shared.event("dictation", "no words in \(String(format: "%.1f", file.seconds)) s: audio kept")
                delivery.notice(ru ? "Речи не слышно" : "No speech heard",
                                ru ? "Запись в истории" : "Recording is in History", session: id)
                finishSession(id)
                return
            }
            try? FileManager.default.removeItem(at: file.url)
            if silentSession == id {
                // Вход так и не дал звука — дело не в речи: говорим, что проверить.
                model.hud = .error(ru ? "Микрофон не дал звука. Проверьте вход в Настройках → Основное"
                                      : "The microphone gave no sound. Check the input in Settings → General")
                finishSession(id)
                scheduleHUDHide(after: 4)
                return
            }
            model.hud = .done(summary: ru ? "Речи не слышно" : "No speech heard", doubts: 0, agent: false)
            finishSession(id)
            return
        }
        // П10 р5 Р5-1л: поле пароля в момент вставки — ни очереди агенту, ни tmux, ни потоковой вставки.
        // Хвост р5 Ф-4: и флаг защищённого ввода, и роль AXSecureTextField; до голосовой команды — иначе пароль,
        // похожий на команду, лёг бы в историю с исходом `command`.
        if SecureDictation.stopRefusal(secureInput: SecureInput.enabled, field: FocusedField.snapshot()) != nil {
            logSecureRefusal("insert", field: FocusedField.snapshot())
            polishExtras.cancelStream(session: id)
            let refused = HistoryEntry(id: id, text: text, language: result.language, audioSeconds: file.seconds,
                                       audioPath: file.url.path, outcome: SecureDictation.outcome)
            model.history.insert(history.record(refused), at: 0)
            model.hud = .error(ru ? "Поле пароля — текст не сохранён" : "Password field — text not saved")
            finishSession(id)
            return
        }
        // Голосовая команда (D6): выше порога — карточка с черновиком вместо вставки; ниже — вставка как обычно.
        if current.command, await voiceIntents.handle(text: text, language: result.language) {
            let keep = settings.keepAudio
            if !keep { try? FileManager.default.removeItem(at: file.url) }
            let entry = HistoryEntry(id: id, text: text, doubts: result.doubts, corrections: result.corrections,
                                     language: result.language, audioSeconds: file.seconds,
                                     audioPath: keep ? file.retryPath : nil, outcome: "command",
                                     verifier: result.verifier, rawText: result.rawTextForHistory)
            model.history.insert(history.record(entry), at: 0)  // Р5-1л: в памяти — то, что в файле
            if ownsHUD(id) { model.hud = .done(summary: ru ? "Черновик готов — проверьте" : "Draft ready — check it", doubts: 0, agent: false) }
            finishSession(id)
            return
        }
        // Агентность решаем в момент вставки (§3, шаг 6).
        let front = inspector.current(agentCLIs: settings.agentPolicy.agentCLIs)
        // Обращение к сессии, «отправь», @файлы; панель tmux вместо ⌘V (G5, G6, A3, A5).
        // П10 р3 Н-7: «отправь» и адрес — по сказанному до модели, а не по её ответу.
        let route = await agentVoice.route(text: text, front: front, project: current.project,
                                           spoken: SpokenCommands.spoken(result))
        text = route.text
        if text.isEmpty, route.submit {
            // Сказали только «отправь»: вставлять нечего, жмём Enter.
            try? FileManager.default.removeItem(at: file.url)
            await agentVoice.submit(route, bundleID: front.bundleID)
            if ownsHUD(id) { model.hud = .done(summary: ru ? "Отправлено" : "Sent", doubts: 0, agent: false) }
            finishSession(id)
            return
        }
        let agent = settings.agentPolicy.isAgent(front) || route.pane != nil
        // Слова под вопросом в текст не дописываем и агенту тоже (C4): они решаются в истории и на плашке.
        let composed = text
        let raw = result.rawTextForHistory ?? text
        // Esc пришёл до вставки — не вставляем вовсе, текст в историю как «отменено» (H2).
        if abortedInserts.remove(id) != nil {
            let entry = HistoryEntry(id: id, text: text, insertedText: composed, doubts: result.doubts,
                                     corrections: result.corrections, language: result.language,
                                     audioSeconds: file.seconds, appName: front.name, agent: agent,
                                     audioPath: file.retryPath, outcome: "cancelled", verifier: result.verifier,
                                     rawText: result.rawTextForHistory)
            model.history.insert(history.record(entry), at: 0)  // Р5-1л: в памяти — то, что в файле
            delivery.notice(ru ? "Отменено" : "Cancelled", Self.cancelledKept, session: id, copy: id)
            finishSession(id)
            return
        }
        // Запись из меню: приложение, где стоял курсор, закрыли — текст в буфер, а не в случайное окно.
        let menuReason = route.pane == nil ? MenuVoice.delivery(current.menuTarget, isRunning: FocusReturn.isRunning) : nil
        if menuReason != nil { paster.write(composed) }
        // Агент занят — в очередь (A6); куски уже вставлены по ходу — дописать или заменить (P6). polishExtras
        let queuedForAgent = route.pane == nil && menuReason == nil
            && AgentQueue.allowsEnqueue(contextSent: current.polishContextSent, polished: result.polished)  // Р4-4и
            && polishExtras.enqueueForAgent(composed, front: front, project: current.project)
        let streamed = route.pane == nil && menuReason == nil && !queuedForAgent
            ? await polishExtras.finishStream(session: id, text: composed) : nil
        polishExtras.cancelStream(session: id)
        let report = if let menuReason {
            DeliveryReport(outcome: .clipboard(reason: menuReason.rawValue), sent: composed)
        } else if queuedForAgent {
            DeliveryReport(outcome: .inserted, check: nil, before: nil, after: nil, sent: composed)
        } else if let streamed {
            streamed
        } else if let pane = route.pane {
            await agentVoice.deliver(composed, to: pane, id: id)
        } else {
            await deliverMeasured(text: composed, raw: raw, id: id, current: current)
        }
        let outcome = report.outcome
        // Esc посреди вставки (A7): вставка уже ушла — откатываем её, поле не трогали — нет.
        let aborted = abortedInserts.remove(id) != nil

        let latency = current.stoppedAt.map { Date().timeIntervalSince($0) * 1000 } ?? result.timings.totalMs
        // Аудио остаётся при любом сбое: не вставлено, в буфере, отменено (R5).
        let draftOnly = draftSessions.remove(id) != nil
        let keepFile = settings.keepAudio || outcome != .inserted || aborted || draftOnly
        if !keepFile || outcome == .secureInput { try? FileManager.default.removeItem(at: file.url) }
        var entry = HistoryEntry(id: id, text: text, insertedText: outcome == .inserted ? report.sent : composed,
                                 doubts: result.doubts,
                                 corrections: result.corrections, language: result.language,
                                 audioSeconds: file.seconds, latencyMs: latency, appName: front.name, agent: agent,
                                 audioPath: keepFile ? file.retryPath : nil, outcome: outcome.historyValue,
                                 verifier: result.verifier, rawText: result.rawTextForHistory)
        entry.pasteCheck = report.check?.rawValue
        if aborted, outcome != .inserted, outcome != .secureInput { entry.outcome = "cancelled" }
        model.history.insert(history.record(entry), at: 0)  // Р5-1л: в памяти — то, что в файле

        if aborted, outcome != .secureInput {
            finishSession(id)
            // В панель tmux откатить нечем: запись отката — от прошлой вставки ⌘V.
            if outcome == .inserted, route.pane == nil { await delivery.revert(.cancel, session: id) } else {
                delivery.notice(ru ? "Отменено" : "Cancelled", Self.cancelledKept, session: id, copy: id)
            }
            return
        }

        let shownDoubts = result.doubts.count
        // Голосовая отправка (G6): Enter только за дошедшей вставкой.
        // П10: Enter сценария — не после контекста из агента или терминала (`AutoEnterGuard`).
        let scenarioEnter = AutoEnterGuard.allows(planned: current.polishPlan?.autoEnter == true,
                                                  contextSent: current.polishContextSent,
                                                  front: front, policy: settings.agentPolicy)
            && !(current.polishContextSent && route.pane != nil)
        if current.polishPlan?.autoEnter == true, !scenarioEnter {
            AppLog.shared.event("polish", "auto-enter skipped: context from agent or terminal")
        }
        if route.submit || scenarioEnter, !queuedForAgent, outcome == .inserted, report.check != .notInserted {  // polishExtras: Enter из сценария
            await agentVoice.submit(route, bundleID: front.bundleID)
        }
        // Полировку просили, а текст ушёл без неё — сказать в плашке; стойкий сбой (вход, модель) —
        // отметить и в Настройках до следующей удачной полировки.
        let polishNotice = current.polishPlan?.polish != nil ? PolishNotice.suffix(status: result.polishStatus, short: result.doubts.count > 0) : nil
        // Причёсанный текст придёт следом (`polished`): заменить вставку можно, только если ушла она
        // как есть — обычным ⌘V, без Enter, очереди агенту, tmux и буфера.
        let latePending = result.polishStatus == "pending"
        if latePending {
            let replaceable = outcome == .inserted && route.pane == nil && !route.submit && !scenarioEnter
                && menuReason == nil && !queuedForAgent && streamed == nil && report.check != .notInserted
            lateInserted(id, replaceable: replaceable)
        }
        if let backend = current.polishPlan?.polish?.backend.rawValue, let status = result.polishStatus {
            if status == "done" { model.polishAvailable[backend] = true; model.polishReasons[backend] = nil }
            else if PolishNotice.isLasting(status) {
                model.polishAvailable[backend] = false
                if status == "auth" { model.polishReasons[backend] = "login" }
            }
            if polishNotice != nil { AppLog.shared.event("polish", "\(backend): \(status) — text inserted unpolished") }
        }
        switch outcome {
        case .inserted:
            var summary = agentVoice.summary(for: route) ?? (route.submit ? (ru ? "Отправлено" : "Sent") : (ru ? "Вставлено" : "Inserted"))
            if report.check == .unknown, route.pane == nil { summary += ru ? " · копия в буфере" : " · copy on clipboard" }
            if let notice = polishNotice { summary += " · " + notice }
            if !file.complete { summary += " · " + Self.incompleteAudio }
            if latePending, lateFixes[id]?.replaceable == true { summary += ru ? " · причёсываю…" : " · polishing…" }
            // Правка словаря без сомнений — «поправить слово ›» в той же плашке (L2), не отдельная карточка.
            let spelling = LearnPromptPolicy.showsSpellingChip(doubts: shownDoubts, corrections: result.corrections.count) ? id : nil
            // Полная полоса видна мгновение, прежде чем плашка сменится итогом.
            if model.verifyProgress != nil { try? await Task.sleep(for: .seconds(DictationProgress.finishHold)) }
            if ownsHUD(id) { model.hud = .done(summary: summary, doubts: shownDoubts, agent: agent, spelling: spelling) }
        case .clipboard(let reason) where reason == DeliveryReason.notInserted.rawValue:
            // R2: поле не изменилось — карточка, текст в буфере и в истории.
            delivery.notice(ru ? "Текст не вставлен" : "Text not inserted",
                            ru ? "Текст в буфере — вставьте его ⌘V" : "Text on clipboard — paste it with ⌘V", session: id)
        case .clipboard(let reason) where reason == DeliveryReason.notEditable.rawValue:
            delivery.notice(ru ? "Курсор не в текстовом поле" : "Cursor isn't in a text field",
                            ru ? "Текст в буфере · ⌘V" : "Text on clipboard · ⌘V", session: id)
        case .clipboard(let reason) where MenuVoice.clipboardSummary(reason) != nil:
            let summary = (MenuVoice.clipboardSummary(reason) ?? "") + (polishNotice.map { " · " + $0 } ?? "")
            if ownsHUD(id) { model.hud = .done(summary: summary, doubts: shownDoubts, agent: agent) }
        case .clipboard(let reason):
            let summary = reason == "focus_changed"
                ? (ru ? "В буфере — окно сменилось" : "On clipboard — window changed")
                : (ru ? "Текст в буфере. Включите Mostik в Универсальном доступе" : "Text on clipboard. Turn Mostik on in Accessibility")
            if ownsHUD(id) { model.hud = .done(summary: summary, doubts: shownDoubts, agent: agent) }
        case .secureInput:
            if ownsHUD(id) { model.hud = .error(ru ? "Поле пароля — текст не сохранён" : "Password field — text not saved") }  // Р4-4л
        case .failed(let message):
            if ownsHUD(id) { model.hud = .error((ru ? "Вставка не удалась: " : "Paste failed: ") + message) }
        }
        if queuedForAgent, ownsHUD(id) { model.hud = .done(summary: ru ? "Агенту — в очередь" : "Queued for the agent", doubts: shownDoubts, agent: agent) }  // polishExtras, A6
        finishSession(id)
    }

    /// Вставка ⌘V с замером `deliver` и отметкой `paste.posted` (шаг 0).
    private func deliverMeasured(text: String, raw: String, id: String, current: Session) async -> DeliveryReport {
        let perf = self.perf?.session == id ? self.perf : nil
        perf?.begin("deliver")
        deliveringIDs.insert(id)
        let report = await delivery.deliver(text: text, raw: raw, entryID: id, expectedBundleID: current.frontBundleID,
                                            start: current.startField, onPosted: { [weak self] in
            perf?.mark(.pastePosted)
            MainActor.assumeIsolated { self?.pastePosted(id) }
        })
        deliveringIDs.remove(id)
        rearmEscape()
        perf?.end("deliver")
        return report
    }

    /// Шаг 1, п. 3: ⌘V ушёл — машина свободна, следующее нажатие пишет сразу.
    /// Проверка вставки и возврат буфера идут дальше в фоне; Esc в это время всё ещё откатывает.
    private func pastePosted(_ id: String) {
        guard case .inserting(let active) = machine.state, active == id else { return }
        apply(machine.handle(.pastePosted))
        if perf?.session == id { perf?.mark(.idle) }
    }

    /// Esc взведён, пока машина занята или ещё идёт проверка вставки (её можно отменить).
    private func rearmEscape() {
        switch machine.state {
        case .transcribing, .inserting: delivery.escapeArmed = true
        case .idle: delivery.escapeArmed = !deliveringIDs.isEmpty
        default: delivery.escapeArmed = false
        }
    }

    /// Строка отрезков диктовки в `app.log` (шаг 0) — один раз, когда машина свободна.
    private func logPerf(_ id: String) {
        let perf = self.perf?.session == id ? self.perf : lingeringPerf?.session == id ? lingeringPerf : nil
        guard let perf else { return }
        if lingeringPerf === perf { lingeringPerf = nil }
        perf.mark(.idle)
        if let line = perf.finish(engine: engineBreakdown, dropped: machine.droppedPresses - droppedAtStart) {
            AppLog.shared.event("perf", line)
        }
        engineBreakdown = ""
    }

    /// Плашка ещё за этой диктовкой: после ⌘V машина свободна, и плашку могла занять новая запись.
    private func ownsHUD(_ id: String) -> Bool { model.hudSession.owner == id }

    /// `id` — чья вставка закончилась: после Esc уже могла начаться новая запись, её не трогаем.
    private func finishSession(_ id: String? = nil) {
        if let id { logPerf(id) }
        if let id, let active = session?.id, active != id { return }
        session = nil
        model.partialText = ""
        apply(machine.handle(.inserted))
        if let id, !ownsHUD(id) { return }
        // Итог с сомнениями — ссылка в историю (П9-B): держим его дольше, чтобы успеть нажать.
        if case let .done(_, doubts, _, spelling) = model.hud, doubts > 0 || spelling != nil {
            scheduleHUDHide(after: 4)
        } else {
            scheduleHUDHide(after: 1.2)
        }
    }

    private func recordFailure(id: String, file: RecordingFile, message: String) {
        AppLog.shared.error("dictation", "transcription failed after \(String(format: "%.1f", file.seconds)) s audio: \(LogLine.diagnostic(message))")
        let entry = HistoryEntry(id: id, text: "", language: session?.language ?? model.settings.language, audioSeconds: file.seconds,
                                 audioPath: file.retryPath, outcome: "failed", verifier: "off")
        model.history.insert(history.record(entry), at: 0)  // Р5-1л: в памяти — то, что в файле
        session = nil
        apply(machine.handle(.failure(message)))
    }

    private func showError(_ message: String) {
        AppLog.shared.error("dictation", message)
        stopRecordingUI()
        model.hud = .error(message)
        scheduleHUDHide(after: 2.5)
    }

    private func scheduleHUDHide(after seconds: Double) {
        hudHideTask?.cancel()
        let revision = model.hudSession.revision
        hudHideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, let self, self.model.hudSession.revision == revision else { return }
            switch self.model.hud {
            case .done, .error:
                self.model.hud = .hidden
                if case .failed = self.machine.state { self.apply(self.machine.handle(.reset)) }
            default: break
            }
        }
    }

    private func pushMeetingLevel(_ level: Float) {
        guard meetingRecorder != nil, model.hud == .hidden, !model.meetingPaused else { return }
        LiveFeed.pushLevel(level, into: model)
    }

    private func pushLevel(_ level: Float) {
        guard case .recording = model.hud else { return }
        LiveFeed.pushLevel(level, into: model)
        // Значок строки меню «дышит» голосом (решение автора); «Уменьшить движение» — статичен.
        model.menuIcon.level(level, at: ProcessInfo.processInfo.systemUptime,
                             reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    // MARK: настройки, тёплый микрофон, питание

    private func applySettings(_ proposed: MostikSettings) {
        let old = model.settings
        // Claude или Codex сменили в Настройках: движок узнаёт выбор и отвечает, что из них готово.
        let cliChanged = old.polish.cli != proposed.polish.cli
        defer { if cliChanged { Task { await self.handshake() } } }
        // Приватность: смена бэкенда сбрасывает облачное согласие встреч; снимок согласий — в EngineClient.
        var new = MeetingCloudPolicy.reconcile(old: old, new: proposed)
        if MeetingHookTrust.isCommandEdit(old: old.meetingHook, new: new.meetingHook) {
            // Шаг 2, п. 10: ввод команды включённого хука — отпечаток в связку ключей один раз после паузы,
            // а не на каждую клавишу (`flushSettingsSave`). Итог тот же: запись отпечатка последней команды.
            if pendingHookOld == nil { pendingHookOld = old.meetingHook }
        } else {
            flushSettingsSave()
            // П10 С3: команда хука, введённая здесь, — подтверждена пользователем; только включённая — спросить (Р4-3).
            let hook = MeetingHookTrust.applyChange(old: old.meetingHook, new: new.meetingHook, store: hookStore)
            new.meetingHook = hook.settings
            if let command = hook.ask {
                DispatchQueue.main.async { [weak self] in self?.meetingFolders.confirmHook(command: command) }
            }
        }
        EngineClient.cloudGrants = CloudGrants(settings: new)
        EngineClient.seedSettings(new)
        EngineClient.ownerName = new.myName.trimmingCharacters(in: .whitespacesAndNewlines)
        model.settings = new
        // Шаг 2, п. 10: JSON — один раз после паузы в 400 мс, а не на каждую клавишу.
        scheduleSettingsSave(new)
        if new.sendNothing != old.sendNothing {
            // Курьер движка, `mostik` и MCP читают это поле из файла: пишем сразу, без паузы на набор.
            flushSettingsSave()
            AppLog.shared.event("privacy", "send nothing: \(new.sendNothing ? "on" : "off")")
        }
        hotkeys.holdKey = new.holdKey
        hotkeys.toggleEnabled = new.toggleShortcutEnabled
        machine.doubleTapEnabled = new.handsFreeDoubleTap
        hotkeys.latchEnabled = new.holdLatch
        voiceEdit.settingsChanged()
        upkeep.settingsChanged()
        agentVoice.settingsChanged()
        polishExtras.settingsChanged()
        voiceIntents.settingsChanged()
        meetingLive.settingsChanged()
        if new.meetingLive.dictationVoiceProcessing != old.meetingLive.dictationVoiceProcessing {
            // Обработка голоса включается только на остановленном движке: тёплый микрофон перезапускаем.
            recorder.voiceProcessing = new.meetingLive.dictationVoiceProcessing
            recorder.setWarm(false)
        }
        if new.micDeviceUID != old.micDeviceUID { recorder.setMicDevice(new.micDeviceUID) }
        updateWarm()
        model.models.language = new.language  // от языка зависит, какие модели обязательны (П8, пункт 5)
        if new.enginePython != old.enginePython {
            restartEngine()
        } else if new.language != old.language, model.engineStatus == .ready {
            Task { _ = try? await engine.warmup(language: new.language, polishBackend: WarmupPolicy.polishBackendToWarm(new)) }
        } else if let backend = WarmupPolicy.polishBackendToWarm(new), WarmupPolicy.polishBackendToWarm(old) == nil,
                  model.engineStatus == .ready {
            // Причёсывание переключили на MLX — модель грузится сейчас, а не на первой диктовке (шаг 1, п. 7).
            Task { _ = try? await engine.warmup(language: new.language, polishBackend: backend) }
        }
        if new.developerTerms != old.developerTerms, new.enginePython == old.enginePython {
            Task {
                try? await engine.developerTermsConfig(enabled: new.developerTerms)
                // Модель сменится сейчас, а не на первой диктовке.
                if new.language == "ru", model.engineStatus == .ready { _ = try? await engine.warmup(language: "ru") }
            }
        }
        if new.projectPath != old.projectPath { refreshFallbackProject() }
        if new.codeProjectPath != old.codeProjectPath || new.codeAutoProject != old.codeAutoProject {
            // Ручной проект, выключенный автопоиск или термины из кода меняют проект сразу, не дожидаясь диктовки.
            if !(currentProjectIsAuto && new.codeAutoProject) {
                setCurrentProject(new.codeProjectPath, auto: false)
            }
        }
        if new.extraSources != old.extraSources { refreshSources(rescan: false) }
        if new.hiddenTerms != old.hiddenTerms { Task { await sendHiddenTerms() } }
        externalCalendar.settingsChanged(old: old, new: new)
        calendarAccounts.settingsChanged(old: old, new: new)
        if new.calendarEnabled != old.calendarEnabled { Task { await sendCalendar(clearIfOff: true); refreshSources(rescan: false) } }
        if new.retentionDays != old.retentionDays { prune() }
        if new.onboarded, !old.onboarded { closeOnboarding() }
        if new.meetingSuggest != old.meetingSuggest { meetingFolders.scheduleCallEvaluation() }
    }

    private func updateWarm() {
        let lowBattery = power?.current.batteryLow ?? false
        recorder.setWarm(model.settings.warmMicrophone && !lowBattery && Permissions.microphoneAuthorized)
    }

    private func scheduleSettingsSave(_ new: MostikSettings) {
        settingsSave.submit(new, at: ProcessInfo.processInfo.systemUptime)
        settingsSaveTask?.cancel()
        let delay = settingsSave.delay
        settingsSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.flushSettingsSave()
        }
    }

    /// Записать отложенное: отпечаток команды хука — здесь, JSON — на фоновой очереди по порядку.
    private func flushSettingsSave() {
        settingsSaveTask?.cancel()
        settingsSaveTask = nil
        guard let value = settingsSave.flush() else { return }
        if let hookOld = pendingHookOld {
            // Только правка команды включённого хука: запись отпечатка, без вопроса (см. applySettings).
            MeetingHookTrust.applyChange(old: hookOld, new: value.meetingHook, store: hookStore)
        }
        pendingHookOld = nil
        let path = paths.settings
        settingsIO.async { try? value.save(to: path) }
    }

    private func powerChanged(_ state: PowerState) {
        updateWarm()
        meetingLive.powerChanged(state)  // GAP-5: пауза живой расшифровки
        Task { _ = try? await engine.power(state) }
    }

    private func prune() {
        history.refresh(days: model.settings.retentionDays) { [weak self] entries in
            self?.model.history = entries
        }
    }

    // MARK: разрешения и онбординг

    /// Список входов и текущий вход для строки «Микрофон» в Настройках (R3b).
    private func refreshInputDevices() {
        model.inputDevices = AudioInputs.list().map { InputDevice(id: $0.id, uid: $0.uid, name: $0.name) }
        model.inputDeviceID = AudioInputs.systemDefaultID()
    }

    private func refreshFileVault() {
        Task {
            let on = await Task.detached(priority: .utility) { DoctorProbe.fileVaultOn() }.value
            if model.fileVaultOn != on { model.fileVaultOn = on }
        }
    }

    private func refreshPermissions() {
        let accessibility = Permissions.accessibilityTrusted
        model.permissions = AppModel.Permissions(microphone: Permissions.microphoneAuthorized,
                                                 accessibility: accessibility,
                                                 screenRecording: Permissions.systemAudioGranted,
                                                 postEvents: Permissions.postEventsGranted,
                                                 screenCapture: Permissions.screenCaptureGranted)
        // Глобальные мониторы, поставленные до выдачи доступа, могут молчать — переставляем.
        if accessibility, !lastAccessibility { hotkeys.stop(); hotkeys.start(); voiceEdit.stop(); voiceEdit.start(); upkeep.accessibilityGranted() }
        if accessibility, !lastAccessibility { delivery.restart() }
        if Permissions.microphoneAuthorized { upkeep.microphoneGranted() }
        // Право слать нажатия (вставка) процесс получает только при запуске:
        // доступ выдан на ходу — перезапускаемся сами, иначе вставка молча не работает.
        if accessibility, !CGPreflightPostEventAccess(), permissionsChecked, !relaunching {
            relaunching = true
            // Онбординг успевает сказать, что окно сейчас закроется и вернётся: без этого похоже на сбой.
            if windows.isOnboardingVisible {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.relaunch() }
            } else {
                relaunch()
            }
        }
        permissionsChecked = true
        lastAccessibility = accessibility
    }

    private func relaunch() {
        modelsController.rememberForRelaunch()
        if windows.isOnboardingVisible { UserDefaults.standard.set(true, forKey: OnboardingStart.relaunchKey) }
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: Relaunch.shell)
        // Ждём своего выхода, потом открываем заново: два экземпляра делили бы хоткей. П10 р4 Р4-2: окружение и пути.
        task.arguments = Relaunch.arguments(pid: ProcessInfo.processInfo.processIdentifier, bundlePath: path)
        task.environment = Relaunch.environment(ProcessInfo.processInfo.environment)
        try? task.run()
        NSApp.terminate(nil)
    }

    private func showOnboarding() {
        windows.showOnboarding()
        permissionTimer?.invalidate()
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshPermissions()
                if !self.windows.isOnboardingVisible { self.permissionTimer?.invalidate(); self.permissionTimer = nil }
            }
        }
    }

    private func closeOnboarding() {
        permissionTimer?.invalidate()
        permissionTimer = nil
        windows.closeOnboarding()
    }

    // MARK: словари

    private func reloadGlossary() async {
        guard let items = try? await engine.glossaryList() else { return }
        model.glossary = items.map { AppModel.GlossaryItem(canonical: $0.canonical, aliases: $0.aliases, source: $0.source) }
    }

    private func loadProjectTerms() async {
        guard let path = model.currentProject else { model.projectTerms = []; return }
        model.projectTerms = (try? await engine.projectGlossary(path: path)) ?? []
    }

    private func chooseProject(_ url: URL?) {
        var settings = model.settings
        if let url {
            settings.projectPath = url.path
        } else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            panel.prompt = L10n.isRussian ? "Выбрать" : "Choose"
            if let path = settings.projectPath { panel.directoryURL = URL(fileURLWithPath: path) }
            MenuBarPanel.activateApp()
            guard panel.runModal() == .OK, let picked = panel.url else { return }
            settings.projectPath = picked.path
        }
        settings.codeTerms = true  // папку проекта выбрали руками — значит, термины из кода нужны
        applySettings(settings)
    }

    private func chooseEnginePython() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.treatsFilePackagesAsDirectories = true
        panel.directoryURL = URL(fileURLWithPath: EngineLocator.python(settings: model.settings)).deletingLastPathComponent()
        MenuBarPanel.activateApp()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var settings = model.settings
        settings.enginePython = url.path
        applySettings(settings)
    }

    // MARK: автопроект и источники (S1, S5)

    /// Проект для диктовки: агент в дереве процессов переднего приложения → корень git;
    /// не нашли — ручной `projectPath`. Обновляет `model.currentProject` и источники.
    /// `detected` — найденный вне главного потока на старте записи (шаг 1, п. 1).
    private func resolveProject(detected: String?) -> String? {
        let settings = model.settings
        let effective = ProjectResolver.effectiveProject(detected: detected, autoEnabled: settings.codeAutoProject,
                                                         manual: settings.codeProjectPath)
        setCurrentProject(effective.path, auto: effective.auto)
        return effective.path
    }

    /// Запасная папка проекта: нет её — `.missing`, нет терминов — `.empty` (предупреждение в Настройках).
    private func refreshFallbackProject() {
        guard let path = model.settings.projectPath, !path.isEmpty else { model.fallbackProjectStatus = .unknown; return }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            model.fallbackProjectStatus = .missing
            return
        }
        let engine = self.engine
        Task {
            guard let reply = try? await engine.sources(project: path, sources: [], rescan: false),
                  path == self.model.settings.projectPath else { return }
            let total = reply.sources.first { $0.kind == "repo" }?.total ?? 0
            self.model.fallbackProjectStatus = total > 0 ? .terms(total) : .empty
        }
    }

    private func setCurrentProject(_ path: String?, auto: Bool) {
        let pathChanged = model.currentProject != path
        let autoChanged = currentProjectIsAuto != auto
        currentProjectIsAuto = auto
        guard pathChanged || autoChanged else { return }
        model.currentProject = path
        if pathChanged { Task { await loadProjectTerms() } }
        refreshSources(rescan: false)
    }

    /// `sources` или `rescan` → `model.sources`/`model.terms`. Ошибка оставляет прошлый список.
    private func refreshSources(rescan: Bool) {
        sourcesGeneration += 1
        let generation = sourcesGeneration
        let project = model.currentProject
        let auto = currentProjectIsAuto
        let extra = model.settings.extraSources
        let engine = self.engine
        model.sourcesScanning = true
        Task {
            defer { if generation == self.sourcesGeneration { self.model.sourcesScanning = false } }
            let reply: SourcesReply
            do { reply = try await engine.sources(project: project, sources: extra, rescan: rescan) } catch {
                NSLog("Mostik sources: \(LogLine.diagnostic(error.localizedDescription))")
                return
            }
            guard generation == self.sourcesGeneration else { return }
            let projectKey = project.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
            self.model.sources = reply.sources.map { s in
                let key = s.path.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
                return AppModel.SourceItem(kind: s.kind, label: s.label, path: s.path, scannedAt: s.scannedAt,
                                           counts: s.counts, total: s.total,
                                           auto: auto && s.kind == "repo" && key != nil && key == projectKey)
            }
            self.model.terms = reply.terms.map { AppModel.TermItem(term: $0.term, kind: $0.kind, origins: $0.origins) }
        }
    }

    private func addSource(_ url: URL?) {
        var picked: [URL] = []
        if let url { picked = [url] } else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = true
            panel.prompt = L10n.isRussian ? "Добавить" : "Add"
            panel.message = L10n.isRussian ? "Папка с документами, заметками Markdown или Obsidian"
                                           : "A folder with documents, Markdown or Obsidian notes"
            MenuBarPanel.activateApp()
            guard panel.runModal() == .OK else { return }
            picked = panel.urls
        }
        var settings = model.settings
        let known = Set(settings.extraSources.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        for url in picked {
            let path = url.standardizedFileURL.path
            if !known.contains(path), path != model.currentProject { settings.extraSources.append(path) }
        }
        guard settings != model.settings else { return }
        applySettings(settings)
    }

    private func removeSource(_ item: AppModel.SourceItem) {
        var settings = model.settings
        let key = item.path.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        switch item.kind {
        case "docs":
            settings.extraSources.removeAll { URL(fileURLWithPath: $0).standardizedFileURL.path == key }
        case "repo":
            // Автопроект не убирается — он следует за окном агента. Убираем ручную замену.
            guard let key, let manual = settings.projectPath,
                  URL(fileURLWithPath: manual).standardizedFileURL.path == key else { return }
            settings.projectPath = nil
        case "calendar":
            settings.calendarEnabled = false
        default:
            return
        }
        applySettings(settings)
    }

    /// Общий выключатель календаря. Доступ к Календарю macOS здесь не просим: источник выбирается
    /// ниже (Google, Яндекс, macOS), и доступ EventKit — только по «Календарь macOS → Выбрать…».
    private func setCalendarEnabled(_ enabled: Bool) {
        var settings = model.settings
        settings.calendarEnabled = enabled
        applySettings(settings)
    }

    /// Команда `calendar`: встречи на ±7 дней. Выключенный календарь — пустой список, чтобы движок забыл прошлый набор.
    /// «Скрыть термин» (вкладка «Словарь»): движок убирает эти термины из подсказки распознаванию.
    private func sendHiddenTerms() async {
        let terms = model.settings.hiddenTerms
        do { _ = try await engine.request("hidden_terms", fields: ["terms": .array(terms.map { .string($0) })]) } catch {
            NSLog("Mostik hidden terms: \(LogLine.diagnostic(error.localizedDescription))")
        }
    }

    private func sendCalendar(clearIfOff: Bool = false) async {
        guard model.settings.calendarEnabled else {
            if clearIfOff { _ = try? await engine.calendar([]) }
            return
        }
        guard calendar.isReady else { return }
        let events = calendar.meetings()
        do { try await engine.calendar(events) } catch {
            NSLog("Mostik calendar: \(LogLine.diagnostic(error.localizedDescription))")
        }
    }

    // MARK: пометки, пауза, согласие (M1, M4)

    private func addMeetingMark(_ text: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let rec = meetingRecorder, let clock = meetingClock else { return }
        model.meetingMarks.append(AppModel.MeetingMark(at: clock.elapsed(at: Date().timeIntervalSince1970), text: text))
        // Сразу на диск: падение или выход до конца записи пометки не теряет.
        MeetingMarksFile.save(model.meetingMarks.map { MeetingMarkPayload(at: $0.at, text: $0.text) }, in: rec.folder)
    }

    private func toggleMeetingPause() {
        guard let rec = meetingRecorder, var clock = meetingClock else { return }
        let now = Date().timeIntervalSince1970
        if clock.isPaused { clock.resume(at: now) } else { clock.pause(at: now) }
        rec.isPaused = clock.isPaused
        meetingClock = clock
        model.meetingPaused = clock.isPaused
        model.meetingElapsed = clock.elapsed(at: now)
    }

    private func acknowledgeConsent() {
        var settings = model.settings
        settings.consentAcknowledged = true
        applySettings(settings)
        model.meetingConsentPending = false
        startMeeting(sensitive: pendingMeetingSensitive, inRoom: pendingRoomMeeting)
    }

    // MARK: история

    private func retranscribe(_ entry: HistoryEntry) {
        // Отменённая ещё распознаётся сама и может следом удалить звук: второй проход по нему не начинаем.
        guard !model.recognizingCancelled.contains(entry.id) else { return }
        guard let path = entry.audioPath, FileManager.default.fileExists(atPath: path) else { return }
        let settings = model.settings
        Task {
            let ru = L10n.isRussian
            let result: DictationResult
            do {
                result = try await engine.transcribeFile(path: path, language: entry.language,
                                                         project: self.model.currentProject,
                                                         sources: settings.extraSources)
            } catch {
                AppLog.shared.error("dictation", "retranscribe failed: \(LogLine.diagnostic(error.localizedDescription))")
                self.delivery.notice(ru ? "Распознать не удалось" : "Couldn’t transcribe",
                                     ru ? "Запись осталась в истории" : "The recording is still in History")
                return
            }
            // Пустой повтор (тишина, сбой модели) не затирает текст, который уже был.
            guard !result.insertable.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                self.delivery.notice(ru ? "Речи не слышно" : "No speech heard",
                                     ru ? "Запись осталась в истории" : "The recording is still in History")
                return
            }
            var updated = entry
            updated.text = result.insertable.text
            updated.rawText = result.rawTextForHistory
            updated.doubts = result.doubts
            updated.corrections = result.corrections
            updated.verifier = result.verifier
            if updated.outcome == "failed", !updated.text.isEmpty {
                updated.outcome = "clipboard"
                paster.write(updated.text)
                delivery.notice(ru ? "Распознано" : "Transcribed", ru ? "Текст скопирован" : "Text copied")
            }
            replaceEntry(updated)
        }
    }

    private func replaceEntry(_ entry: HistoryEntry) {
        guard let index = model.history.firstIndex(where: { $0.id == entry.id }) else { return }
        model.history[index] = history.record(entry)
    }

    // MARK: встречи

    private func meetingAppChanged(_ app: String?) {
        // W14: предложение — только если звонок держит микрофон 10 с; «Нет» — до конца звонка.
        meetingFolders.callAppChanged(app)
    }

    /// `continuing` — продолжить остановленную встречу в той же папке (W16);
    /// `sensitive` — «Локально» из карточки: встреча сразу «Только на этом Mac».
    private func startMeeting(continuing previous: AppModel.MeetingItem? = nil, sensitive: Bool = false, inRoom: Bool = false) {
        guard meetingRecorder == nil, meetingAudioChange == nil, meetingQuitReply == nil else { return }
        // Текст согласия зависит от того, открыт ли доступ облачному агенту: перечитать до показа.
        agentTools.refresh()
        // Перед первой записью — предупреждение о согласии участников (M4); запись начнёт onAcknowledgeConsent.
        guard model.settings.consentAcknowledged else {
            pendingMeetingSensitive = sensitive
            pendingRoomMeeting = inRoom
            model.meetingConsentPending = true
            return
        }
        pendingMeetingSensitive = false
        pendingRoomMeeting = false
        model.meetingConsentPending = false
        model.meetingRecordingError = nil
        let session = UUID()
        meetingSession = session
        let started = Date()
        let folder: URL
        do { folder = try previous?.folder ?? MeetingFolder.reserve(in: paths.meetings, started: started) }
        catch { meetingStartFailed(error); return }
        let room = previous == nil ? inRoom : MeetingFolder.readManifest(folder)?["capture_mode"] as? String == "room"
        if room && previous == nil {
            MeetingFolder.update(folder, ["capture_mode": "room"])
            guard MeetingFolder.readManifest(folder)?["capture_mode"] as? String == "room" else {
                showMeetingRecordingError(L10n.isRussian ? "Не удалось сохранить режим встречи в комнате" : "Could not save in-person meeting mode")
                return
            }
        }
        let rec = MeetingRecorder(folder: folder, inRoom: room)
        // REC-5: звонок известен — системная дорожка пишет только его процессы (запасной путь — весь звук).
        rec.callBundleID = room ? nil : meetingDetector?.currentCallBundleID
        rec.concurrentCalls = room ? 0 : meetingDetector?.currentCallCount ?? 0
        let voiceProcessingMode = model.settings.meetingLive.meetingVoiceProcessing
        rec.micDeviceUID = model.settings.micDeviceUID
        let continuation = previous.map { _ in MeetingLiveController.continuation(folder) }
        // Волна записи встречи в меню строки меню; пока идёт диктовка, волну ведёт она.
        rec.onLevels = { [weak self] mic, system in
            MainActor.assumeIsolated { self?.pushMeetingLevel(max(mic, system)) }
        }
        // Диск перестал принимать звук (нет места, том отключён) — говорим сразу, а не после встречи.
        rec.onWriteFailure = { [weak self] why in
            MainActor.assumeIsolated {
                guard let self, self.meetingSession == session else { return }
                AppLog.shared.error("meeting", "track write failed: \(why)")
                self.showMeetingRecordingError(L10n.isRussian ? "Запись встречи не сохраняется на диск — проверьте свободное место"
                                                              : "The meeting isn’t being saved to disk — check free space")
            }
        }
        let segments = continuation?.segments ?? []
        let offset = continuation?.offset ?? 0
        if sensitive {
            MeetingFolder.setSensitive(folder, true)
            guard MeetingFolder.isSensitive(folder) else {
                showMeetingRecordingError(L10n.isRussian ? "Не удалось сохранить режим «Только на этом Mac». Запись не началась."
                                                        : "Could not save This Mac only mode. Recording did not start.")
                return
            }
        }
        recordingMeeting = (previous?.id ?? folder.lastPathComponent, folder)
        runMeetingAudioChange(.starting, work: {
            rec.voiceProcessingMode = voiceProcessingMode  // REC-4: решает и следит за выводом сама запись
            try rec.start(continuing: segments, offset: offset)
        }) { [self] error in
            if let error {
                recordingMeeting = nil
                meetingStartFailed(error)
                return
            }
            meetingDidStart(rec, previous: previous, offset: offset, originalStart: continuation?.started, sensitive: sensitive)
        }
    }

    private func meetingDidStart(_ rec: MeetingRecorder, previous: AppModel.MeetingItem?, offset: Double,
                                 originalStart: Any?, sensitive: Bool) {
        let folder = rec.folder
        let started = Date()
        // Разрешение на звук системы подтверждается первым звуком системной дорожки, а не стартом записи:
        // при отказе tap стартует и пишет тишину (`MeetingFolderController.tick`).
        meetingRecorder = rec
        meetingStartedAt = previous?.startedAt ?? started
        // Продолжение: часы встречи идут с конца прежней записи.
        meetingClock = MeetingClock(startedAt: started.timeIntervalSince1970 - offset)
        // VKS-2: событие — по коду звонка, затем по названию, затем по времени; способ — в манифест.
        // Событие с чужим кодом того же сервиса не выбирается (`CalendarMatch.conflicts`); событие, уже
        // записанное сегодня, по одному времени не ставится, а предлагается вопросом (`CalendarRepeat`).
        var calendarState = CalendarRematch.State.none
        var callIDs: Set<CalendarMatch.CallID> = []
        var priors: [CalendarRepeat.Prior] = []
        meetingEvent = nil
        // Продолжение: решённое в манифесте событие при остановке не подбирается заново, название и участников
        // движок возьмёт из манифеста; без события в манифесте — как раньше, по времени при остановке.
        meetingCalendarSettled = previous != nil && CalendarRepeat.continuationSettled(MeetingFolder.readManifest(folder))
        if previous == nil, model.settings.calendarEnabled {
            let call = rec.inRoom ? CalendarMatch.Call() : CallIdentityProbe.current(bundle: meetingDetector?.currentCallBundleID)
            callIDs = CalendarMatch.callIDs(call)
            // Нужны и тогда, когда событие найдётся позже, при повторе сопоставления; читаются только
            // манифесты папок за последние часы. Совпавший код звонка их не требует.
            let events = calendar.meetings(around: started, days: 1)
            if CalendarMatch.report(events, at: started, call: call).found?.method != .callID {
                priors = CalendarRepeat.priors(root: paths.meetings, currentID: folder.lastPathComponent, started: started)
            }
            let selection = CalendarRepeat.select(events, at: started, call: call, priors: priors,
                                                  currentID: folder.lastPathComponent, started: started)
            if let line = selection.report.logLine { AppLog.shared.event("meeting", line) }
            calendarState = selection.state
            switch calendarState {
            case let .attached(event, method):
                meetingEvent = event
                AppLog.shared.event("meeting", "calendar event matched by \(method.rawValue)")
            case .suggested:
                meetingCalendarSettled = true
            case .none:
                break
            }
        }
        model.meetingMarks = previous == nil ? [] : MeetingMarksFile.load(from: folder).map {
            AppModel.MeetingMark(at: $0.at, text: $0.text)
        }
        model.meetingPaused = false
        model.meetingSuggestion = nil
        // REC-9: диктовка посреди встречи приглушила вывод — звук звонка возвращаем сразу.
        upkeep.meetingStarted()
        meetingFolders.recordingStarted(folder: folder, recorder: rec, calendar: calendarState, started: started,
                                        sensitive: sensitive, callIDs: callIDs, priors: priors,
                                        rematch: previous == nil && model.settings.calendarEnabled)
        if previous == nil, !model.nextMeetingSpellings.isEmpty {
            MeetingFolder.update(folder, ["pinned_spellings": model.nextMeetingSpellings])
            if MeetingFolder.readManifest(folder)?["pinned_spellings"] as? [String: String] == model.nextMeetingSpellings {
                model.nextMeetingSpellings.removeAll()
            } else {
                model.meetingRecordingError = L10n.isRussian ? "Не удалось сохранить термины этой встречи" : "Could not save this meeting's terms"
            }
        }
        _ = engine.send("meeting_glossary", fields: ["out_dir": .string(folder.path),
                                                      "language": .string(model.settings.language)])
        if previous != nil {
            // Начало встречи — прежнее; когда продолжили — отдельным полем.
            MeetingFolder.update(folder, ["started": originalStart ?? NSNull(),
                                          "recording": ["started_at": originalStart ?? NSNull(),
                                                        "continued_at": MeetingFolder.iso(started)]])
        }
        meetingLive.recordingStarted(folder: folder, recorder: rec, offset: offset)
        let observer = CallSpeakerObserver(folder: folder, myName: model.settings.myName) { [weak self] in
            guard let clock = self?.meetingClock, !clock.isPaused else { return nil }
            return clock.elapsed(at: Date().timeIntervalSince1970)
        }
        // Узнали себя на звонке, а поле «Ваше имя» пустое — вписываем; заполненное не трогаем.
        observer.onLearnedName = { [weak self] name in
            guard let self, self.model.settings.myName.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            var settings = self.model.settings
            settings.myName = name
            self.applySettings(settings)
        }
        // Окно для имён выбирается от звонка детектора, а не от того, кто держит микрофон (`CallObservation`).
        observer.detectedCall = { [weak detector = meetingDetector] in detector?.currentCallBundleID }
        // Кадры окна звонка — для имён на плашках Телемоста и рамки говорящего; в «только тексте» — нет.
        observer.framesAllowed = { [weak self] in self.map { !$0.model.meetingLive.textOnly } ?? false }
        nameFacts = SpeakerNameStatus.Memory()
        nameStatusSince = ProcessInfo.processInfo.systemUptime
        observer.onNameFacts = { [weak self] source, names, captions in
            self?.nameFacts.report(source: source, namesSeen: names, captionsSeen: captions)
            self?.refreshNameStatus()
        }
        if !rec.inRoom {
            let session = model.meetingLive.transcript.session
            observer.onCaption = { [weak self] caption in
                guard let self, let session, self.meetingRecorder === rec else { return }
                self.meetingLive.receiveCaption(caption, session: session)
            }
            observer.start()
            speakerObserver = observer
        }
        let eventTitle = meetingEvent?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let item = AppModel.MeetingItem(id: folder.lastPathComponent,
                                        title: eventTitle.isEmpty ? Self.meetingTitle(started) : eventTitle,
                                        startedAt: started, duration: 0, state: .recording, folder: folder)
        if let previous {
            updateMeeting(previous.id) { $0.state = .recording }
        } else {
            model.meetings.insert(item, at: 0)
        }
        model.meetingElapsed = offset
        meetingTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let clock = self.meetingClock else { return }
                self.model.meetingElapsed = clock.elapsed(at: Date().timeIntervalSince1970)
                // Разрешения и звонок меняются по ходу встречи — строку источника имён сверяем раз в 5 с.
                self.nameStatusTicks += 1
                if self.nameStatusTicks % 5 == 0 { self.refreshNameStatus() }
            }
        }
        refreshNameStatus()
    }

    /// Что сообщил наблюдатель говорящих об источнике имён за этот звонок (VKS-5).
    private var nameFacts = SpeakerNameStatus.Memory()
    /// Начало записи по монотонным часам: первые секунды «окно не читается» не говорим.
    private var nameStatusSince: Double = 0
    private var nameStatusTicks = 0

    /// Строка «источник имён» в плашке записи: только на звонке, в комнате её нет.
    private func refreshNameStatus() {
        nameFacts.callApp(meetingFolders.callApp)
        let facts = nameFacts.facts(elapsed: ProcessInfo.processInfo.systemUptime - nameStatusSince,
                                    accessibility: AXIsProcessTrusted(),
                                    screenRecording: Permissions.screenCaptureGranted,
                                    framesAllowed: !model.meetingLive.textOnly)
        guard let rec = meetingRecorder, !rec.inRoom, let facts else {
            if model.meetingExtras.nameStatus != nil { model.meetingExtras.nameStatus = nil }
            return
        }
        let line = SpeakerNameStatus.line(facts)
        if model.meetingExtras.nameStatus != line { model.meetingExtras.nameStatus = line }
    }

    private func meetingStartFailed(_ error: Error) {
        meetingFolders.resumeStartFailed()  // REC-6: не начавшееся продолжение упавшей записи
        showMeetingRecordingError((L10n.isRussian ? "Встреча не записывается: " : "Meeting recording failed: ") + error.localizedDescription)
    }

    private func showMeetingRecordingError(_ message: String) {
        model.meetingRecordingError = message
        if model.presentDeliveryHUD(.error(message), session: nil) { scheduleHUDHide(after: 6) }
    }

    private func stopMeeting() {
        guard let rec = meetingRecorder else { return }
        meetingRecorder = nil
        meetingPausedBySleep = false
        wakeResume?.cancel()
        wakeResume = nil
        meetingTimer?.invalidate()
        meetingTimer = nil
        meetingFolders.stopWatchingTracks()
        let now = Date()
        let duration = meetingClock?.elapsed(at: now.timeIntervalSince1970) ?? now.timeIntervalSince(meetingStartedAt)
        let marks = model.meetingMarks.map { MeetingMarkPayload(at: $0.at, text: $0.text) }
        // До сброса часов: последний отрезок ленты закрывается концом записи.
        speakerObserver?.stop()
        speakerObserver = nil
        nameFacts = SpeakerNameStatus.Memory()
        model.meetingExtras.nameStatus = nil
        // Встречу начали заранее — событие могло начаться уже по ходу записи. Решённое (снято, выбрано,
        // висит вопрос «Это …?») заново не подбираем; событие с чужим кодом звонка не берём.
        let ids = meetingFolders.currentCallIDs
        let event = meetingEvent ?? (model.settings.calendarEnabled && !meetingCalendarSettled
            ? CalendarLogic.current(in: calendar.meetings(around: now, days: 1).filter { !CalendarMatch.conflicts($0, callIDs: ids) },
                                    at: now)
            : nil)
        meetingClock = nil
        meetingEvent = nil
        meetingCalendarSettled = false
        model.meetingMarks = []
        model.meetingPaused = false
        // Встречу знаем сами: строку списка за время записи мог заменить скан папок (S12).
        let recording = recordingMeeting ?? model.meetings.first(where: { $0.state == .recording }).map { ($0.id, $0.folder) }
        let item = (id: recording?.0 ?? rec.folder.lastPathComponent, folder: rec.folder)
        meetingLive.recordingStopped(folder: item.folder, duration: duration)
        updateMeeting(item.id) { $0.state = .processing(L10n.isRussian ? "Сохраняю звук" : "Saving audio") }
        runMeetingAudioChange(.stopping, work: { _ = rec.stop() }) { [self] _ in
            recordingMeeting = nil
            queueRecordedMeeting(rec, item: item, event: event, marks: marks, now: now, duration: duration)
        }
    }

    private func queueRecordedMeeting(_ rec: MeetingRecorder, item: (id: String, folder: URL), event: CalendarEvent?,
                                      marks: [MeetingMarkPayload], now: Date, duration: Double) {
        meetingFolders.recordingStopped(folder: item.folder, ended: now, duration: duration)
        updateMeeting(item.id) { $0.duration = duration }
        // Участники без владельца календаря: движок подставит имя, только если такой участник один (M2).
        let title = event?.title.isEmpty == false ? event?.title : nil
        meetingPipeline.enqueueRecorded(meeting: item.id, mic: rec.micURL, system: rec.systemURL, outDir: item.folder,
                                        language: model.settings.language, marks: marks, title: title,
                                        attendees: event?.others ?? [])
    }

    private func runMeetingAudioChange(_ stage: AppModel.MeetingTransition, work: @escaping @Sendable () throws -> Void,
                                       finish: @escaping (Error?) -> Void) {
        let operation = MeetingAudioChange(work)
        meetingAudioChange = (operation, finish)
        model.meetingTransition = stage
        operation.completionBlock = { [weak self, weak operation] in
            DispatchQueue.main.async {
                guard let operation else { return }
                self?.finishMeetingAudioChange(operation)
            }
        }
        meetingAudioQueue.addOperation(operation)
    }

    private func finishMeetingAudioChange(_ operation: MeetingAudioChange) {
        guard let pending = meetingAudioChange, pending.operation === operation else { return }
        meetingAudioChange = nil
        model.meetingTransition = nil
        pending.finish(operation.failure)
        if stopAfterMeetingStart {
            stopAfterMeetingStart = false
            if meetingRecorder != nil { stopMeeting() }
        }
        if meetingAudioChange == nil, meetingRecorder == nil { replyToMeetingQuit(true) }
    }

    /// При обычном выходе AppKit продолжает обслуживать и системный диалог микрофона, и главное окно.
    func mayQuitAfterMeeting(_ reply: @escaping (Bool) -> Void) -> Bool {
        guard meetingAudioChange != nil || meetingRecorder != nil else { return true }
        if meetingQuitReply == nil {
            meetingQuitReply = reply
            let timeout = DispatchWorkItem { [weak self] in
                guard let self, self.meetingQuitReply != nil else { return }
                self.showMeetingRecordingError(L10n.isRussian ? "Звуковое устройство не ответило. После завершения записи повторите выход."
                                                              : "The audio device did not respond. Quit again once the recording is saved.")
                self.replyToMeetingQuit(false)
            }
            meetingQuitTimeout = timeout
            DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: timeout)
            if model.meetingTransition == .starting { stopAfterMeetingStart = true }
            else if meetingAudioChange == nil { stopMeeting() }
        }
        return false
    }

    private func replyToMeetingQuit(_ allow: Bool) {
        guard let reply = meetingQuitReply else { return }
        meetingQuitTimeout?.cancel()
        meetingQuitTimeout = nil
        meetingQuitReply = nil
        reply(allow)
    }

    private func finishMeetingAudioOnQuit() {
        guard let operation = meetingAudioChange?.operation else { return }
        operation.waitUntilFinished()
        finishMeetingAudioChange(operation)
    }

    /// Брошенная встреча (M12): приложение упало посреди записи или до конца расшифровки — в очередь заново.
    /// `imported` — готовая запись с диска: в строке «В очереди», а не «Дорасшифровка».
    private func enqueueMeeting(folder: URL, title: String?, imported: Bool = false) {
        meetingPipeline.recover(folder: folder, title: title, language: model.settings.language,
                                recordingID: recordingMeeting?.id, imported: imported)
    }

    /// Повтор после нехватки памяти на модели голосов (R3a): та же встреча, собеседники одним голосом.
    private func retryMeetingWithoutVoices(_ id: String) { retryMeeting(id, diarize: false) }

    /// Повтор упавшей расшифровки (кнопка «Повторить расшифровку») или без голосов после нехватки памяти.
    private func retryMeeting(_ id: String, diarize: Bool) {
        guard !meetingPipeline.contains(id), let item = model.meetings.first(where: { $0.id == id }) else { return }
        meetingPipeline.retry(id, folder: item.folder, title: item.title, language: model.settings.language, diarize: diarize)
    }

    /// ARCH-4: отмена расшифровки — `MeetingPipeline.cancel`.
    private func cancelMeetingTranscription(_ id: String) { meetingPipeline.cancel(id) }

    /// Решение 6: после отмены повтора — вернуть прежнюю расшифровку (файлы её не трогались, меняется манифест).
    private func restorePreviousTranscript(_ id: String) {
        guard !meetingPipeline.contains(id), let item = model.meetings.first(where: { $0.id == id }),
              MeetingCancel.restorePrevious(item.folder) else { return }
        let summary = MeetingFolder.summary(item.folder)
        updateMeeting(id) { row in
            row.failureCode = nil
            row.apply(.done(transcript: item.folder.appendingPathComponent("transcript.md"), speakers: summary?.speakerCount ?? row.speakers,
                            diarizationUnavailable: summary?.diarizationUnavailable == true,
                            diarizationFailed: summary?.diarizationFailed == true))
        }
        transcriptReads[id] = nil
        model.meetingTranscripts[id] = nil
        if shownMeetingID == id { loadTranscriptIfNeeded(id) }
        AppLog.shared.event("meeting", "previous transcript restored")
    }

    /// Очередь встреч правит строки списка и сообщает о готовой расшифровке (ARCH-6).
    private func wireMeetingPipeline() {
        meetingPipeline.update = { [weak self] id, change in
            self?.updateMeeting(id) { $0.apply(change) }
            if case .failed(_, code: MeetingCancel.code?) = change {
                self?.delivery.notice(L10n.isRussian ? "Расшифровка отменена" : "Transcription cancelled",
                                      L10n.isRussian ? "Запись осталась во «Встречах»" : "The recording is still in Meetings")
            }
        }
        meetingPipeline.cancellableChanged = { [weak self] cancellable in
            guard let self, self.model.cancellableMeetings != cancellable else { return }
            self.model.cancellableMeetings = cancellable
        }
        meetingPipeline.engineFailure = { [weak self] in
            guard let self, case .failed(let message) = self.model.engineStatus else { return nil }
            return message
        }
        meetingPipeline.log = { AppLog.shared.event("meeting", $0) }
        meetingPipeline.transcriptDone = { [weak self] meeting, folder in
            guard let self else { return }
            // Продолжение или повтор расшифровки меняет содержимое той же папки.
            self.transcriptReads[meeting] = nil
            self.model.meetingTranscripts[meeting] = nil
            if self.shownMeetingID == meeting { self.loadTranscriptIfNeeded(meeting) }
            self.meetingFolders.transcriptDone(meeting: meeting, folder: folder)
            self.meetingLive.transcriptDone(meeting: meeting, folder: folder)
        }
    }

    private func updateMeeting(_ id: String, _ change: (inout AppModel.MeetingItem) -> Void) {
        guard let i = model.meetings.firstIndex(where: { $0.id == id }) else { return }
        change(&model.meetings[i])
    }

    /// Удаление встречи: папка целиком в Корзину — вернуть можно оттуда; идущую запись не трогаем.
    private func deleteMeeting(_ meeting: AppModel.MeetingItem) {
        guard meeting.state != .recording, meeting.id != recordingMeeting?.id else { return }
        trashMeetings([meeting])
    }

    private func trashMeetings(_ meetings: [AppModel.MeetingItem]) {
        var moved = 0
        for meeting in meetings {
            do {
                try FileManager.default.trashItem(at: meeting.folder, resultingItemURL: nil)
                model.meetings.removeAll { $0.id == meeting.id }
                transcriptReads[meeting.id] = nil
                model.meetingTranscripts[meeting.id] = nil
                moved += 1
                AppLog.shared.event("meeting", "moved to Trash")
            } catch {
                AppLog.shared.event("meeting", "delete failed: \(error.localizedDescription)")
            }
        }
        // Скан, который уже увидел папку в каталоге, не должен возвращать её после удаления.
        if moved > 0 { loadMeetings() }
    }

    /// Список встреч с диска: папка = встреча, `transcript.md` = готово.
    /// Читается в фоне: у долгих встреч `transcript.json` весит мегабайты.
    private func loadMeetings() {
        let root = paths.meetings
        meetingScanGeneration += 1
        let generation = meetingScanGeneration
        let states = Dictionary(model.meetings.map { ($0.id, $0.state) }, uniquingKeysWith: { first, _ in first })
        Task.detached(priority: .utility) {
            let items = Self.scanMeetings(root: root)
            await MainActor.run {
                guard self.meetingScanGeneration == generation else { return }
                // Встречи, начатые за время чтения, не теряем; идущую запись и встречи в очереди расшифровки
                // скан не перетирает: на диске они выглядят «не расшифрованными» (S12).
                let queued = Set(self.meetingPipeline.queuedMeetings)
                let recording = self.recordingMeeting?.id
                self.model.meetings = MeetingListMerge.merge(scanned: items, current: self.model.meetings, id: \.id) {
                    $0.id == recording || queued.contains($0.id) || states[$0.id] != $0.state
                }.sorted { $0.startedAt > $1.startedAt }
                if !self.retentionSwept {
                    self.retentionSwept = true
                    self.meetingRetention.sweep()
                }
            }
        }
    }

    nonisolated private static func scanMeetings(root: URL) -> [AppModel.MeetingItem] {
        MeetingLibraryScan.scan(root: root, wavDuration: WAVInfo.duration(of:)).map { entry in
            var item = AppModel.MeetingItem(
                id: entry.id, title: entry.manifestTitle ?? meetingTitle(entry.startedAt), startedAt: entry.startedAt,
                duration: entry.duration,
                state: entry.done ? .done : .failed(entry.cancelled ? EngineErrorText.short(code: MeetingCancel.code, message: "")
                                                    : entry.memoryFailure ? EngineErrorText.short(code: EngineErrorText.diarizationMemory, message: "")
                                                                         : (L10n.isRussian ? "Не расшифрована" : "Not transcribed")),
                folder: entry.folder, transcriptPath: entry.done ? entry.transcript : nil, speakers: entry.speakers)
            if entry.memoryFailure { item.failureCode = EngineErrorText.diarizationMemory }
            if entry.cancelled { item.failureCode = MeetingCancel.code; item.hasPreviousTranscript = entry.hasPreviousTranscript }
            item.diarizationUnavailable = entry.diarizationUnavailable
            item.diarizationFailed = entry.diarizationFailed
            return item
        }
    }

    private func loadTranscriptIfNeeded(_ id: String) {
        guard model.meetingTranscripts[id] == nil, transcriptReads[id] == nil,
              let item = model.meetings.first(where: { $0.id == id && $0.state == .done }) else { return }
        let token = UUID()
        transcriptReads[id] = token
        let file = item.folder.appendingPathComponent("transcript.json")
        Task {
            let (lines, count) = await Task.detached(priority: .userInitiated) {
                let lines = Self.parseTranscript(json: file)
                return (lines, MeetingSpeakers.peopleCount(lines.map(\.speaker)))
            }.value
            guard transcriptReads[id] == token else { return }
            transcriptReads[id] = nil
            guard model.meetingTranscripts[id] == nil else { return }
            model.meetingTranscripts[id] = lines
            updateMeeting(id) { $0.speakers = count }
        }
    }

    nonisolated static func meetingTitle(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = L10n.locale
        f.dateFormat = L10n.isRussian ? "d MMMM, HH:mm" : "MMM d, HH:mm"
        return (L10n.isRussian ? "Встреча · " : "Meeting · ") + f.string(from: date)
    }

    /// `transcript.json` движка — разбор в `MeetingTranscriptFile` (MostikCore).
    nonisolated static func parseTranscript(json url: URL) -> [AppModel.TranscriptLine] {
        MeetingTranscriptFile.lines(json: url).enumerated().map { index, line in
            AppModel.TranscriptLine(id: index, speaker: line.speaker, start: line.start, text: line.text)
        }
    }

    // MARK: доставка (R1–R5, H2, H3, A7)

    private func wireDelivery() {
        delivery.escapeToMachine = { [unowned self] in
            switch self.machine.state {
            case .transcribing, .inserting:
                self.apply(self.machine.handle(.abort))
                return true
            case .failed:
                self.apply(self.machine.handle(.abort))
                if case .error = self.model.hud { self.model.hud = .hidden }
                return true
            case .idle where !self.deliveringIDs.isEmpty:
                // ⌘V ушёл, проверка ещё идёт (шаг 1, п. 3): Esc откатит вставку, как раньше.
                self.abortedInserts.formUnion(self.deliveringIDs)
                return true
            default:
                return false
            }
        }
        delivery.isBusy = { [unowned self] in self.machine.currentSession != nil || self.voiceEdit.isActive }
        delivery.pasteTarget = { [unowned self] in
            let target = MenuVoice.target(remembered: self.frontMemory.last, isRunning: FocusReturn.isRunning)
            guard case .app(let app) = target else { return (target, nil) }
            return (target, FocusReturn.focusedElement(pid: app.pid))
        }
        delivery.replaceEntry = { [unowned self] entry in self.replaceEntry(entry) }
    }

    // MARK: «Записать голос» из меню строки меню

    // MARK: сон Мака во время записи встречи

    /// Встречу на паузу поставил сон, а не человек: после пробуждения снимаем её сами.
    private var meetingPausedBySleep = false
    /// Отложенное снятие паузы после пробуждения: новый сон до его срока его отменяет.
    private var wakeResume: DispatchWorkItem?

    /// Закрыли крышку посреди встречи: запись — на паузу (часы встречи, пометки и лента говорящих
    /// не уезжают на время сна, дорожки стоят одинаково), сторож не считает сон поломкой.
    private func observeSleepForMeetings() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.systemWillSleep() }
        }
        center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.systemDidWake() }
        }
    }

    private func systemWillSleep() {
        meetingFolders.systemWillSleep()
        if let pending = wakeResume {
            // Снова засыпаем, не дождавшись снятия паузы прошлого сна: пауза остаётся «от сна».
            pending.cancel()
            wakeResume = nil
            meetingPausedBySleep = true
            return
        }
        guard meetingRecorder != nil, let clock = meetingClock, !clock.isPaused else { return }
        toggleMeetingPause()
        meetingPausedBySleep = true
        AppLog.shared.event("meeting", "paused for sleep")
    }

    private func systemDidWake() {
        meetingFolders.systemDidWake()
        guard meetingPausedBySleep else { return }
        // Устройствам — время вернуться (тот же смысл, что `WarmMicPolicy.settleDelay`, с запасом).
        let resume = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.wakeResume = nil
                guard self.meetingPausedBySleep else { return }
                self.meetingPausedBySleep = false
                guard self.meetingRecorder != nil, self.meetingClock?.isPaused == true else { return }
                self.toggleMeetingPause()
                AppLog.shared.event("meeting", "resumed after wake")
            }
        }
        wakeResume?.cancel()
        wakeResume = resume
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: resume)
    }

    /// Кто впереди, кроме нас: меню `.window` делает Mostik активным, поэтому запоминаем заранее.
    private func trackFrontApp() {
        frontMemory.activated(FocusReturn.frontmost())
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.frontMemory.activated(app.map(FocusReturn.ref)) }
        }
        center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated { if let pid { self?.frontMemory.terminated(pid: pid) } }
        }
    }

    /// Пункт «Записать голос» / «Остановить запись»: закрыть меню, вернуть фокус приложению, где стоял
    /// курсор, и только потом нажать «переключатель» — как второе нажатие двойного (D1).
    private func menuVoice() {
        MenuBarPanel.dismiss()
        if voiceEdit.isActive {
            model.doctor.recordingAttempt = RecordingAttempt(.menu)
            model.doctor.recordingAttempt?.refusal = L10n.isRussian ? "Идёт голосовая правка." : "A voice edit is in progress."
            return
        }
        let inputs = MenuVoice.inputs(machine.state, at: ProcessInfo.processInfo.systemUptime)
        guard !inputs.isEmpty || menuVoiceDryRun != nil else { return }
        let starting = MenuVoice.phase(machine.state) == .idle
        // Стоп: вставлять туда же, куда собирались при старте; запись с клавиши — в последнее приложение.
        let target = (!starting ? session?.menuTarget : nil)
            ?? MenuVoice.target(remembered: frontMemory.last, isRunning: FocusReturn.isRunning)
        let element: AXUIElement? = if case .app(let app) = target { FocusReturn.focusedElement(pid: app.pid) } else { nil }
        // В журнал — без имени приложения (П10: в app.log нет того, что пользователь делал и где).
        AppLog.shared.event("menu", "voice \(starting ? "start" : "stop"), target: \(target == .clipboard(.noApp) ? "none" : "previous app")")
        Task { [weak self] in
            if case .app(let app) = target { await FocusReturn.activate(app, element: element) }
            guard let self else { return }
            if let dry = self.menuVoiceDryRun { dry(target); return }
            // Пока возвращали фокус, состояние могло смениться (клавиша, Esc): решаем заново.
            let now = MenuVoice.inputs(self.machine.state, at: ProcessInfo.processInfo.systemUptime)
            guard MenuVoice.phase(self.machine.state) == (starting ? .idle : .recording), !now.isEmpty else { return }
            if starting {
                self.model.doctor.recordingAttempt = RecordingAttempt(.menu)
                guard !self.voiceEdit.isActive else {
                    self.model.doctor.recordingAttempt?.refusal = L10n.isRussian ? "Идёт голосовая правка." : "A voice edit is in progress."
                    return
                }
                self.pendingMenuTarget = target
            }
            for input in now { self.apply(self.machine.handle(input)) }
            // Микрофон не дал записать — цель не пригодится; повтор `beginRecording` (R7) её ещё заберёт.
            if starting, MenuVoice.phase(self.machine.state) != .recording { self.pendingMenuTarget = nil }
        }
    }

    // MARK: намерения интерфейса

    private func wireIntents() {
        model.onStartMeeting = { [weak self] in
            MenuBarPanel.dismiss()
            self?.startMeeting()
        }
        model.onStartRoomMeeting = { [weak self] in MenuBarPanel.dismiss(); self?.startMeeting(inRoom: true) }
        model.onStopMeeting = { [weak self] in MenuBarPanel.dismiss(); self?.stopMeeting() }
        model.onRetranscribe = { [weak self] entry in MenuBarPanel.dismiss(); self?.retranscribe(entry) }
        model.onDeleteEntry = { [weak self] entry in self?.deleteEntry(entry) }
        model.onCopy = { [weak self] text in self?.paster.write(text, everywhere: true) }
        model.onCopyCancelled = { [weak self] id in self?.copyCancelled(id) }
        // «Вставить» — в поле, где работали до Mostik; «Восстановить в историю» — у отменённой (решение 6).
        model.onPasteEntry = { [weak self] entry in Task { await self?.delivery.pasteEntry(entry) } }
        model.onRestoreEntry = { [weak self] entry in self?.replaceEntry(entry.restoredFromCancel()) }
        model.onInsertFast = { [weak self] in
            guard let self, let id = self.session?.processingID, self.model.hud == .transcribing else { return }
            self.engine.skipVerifier(session: id)
        }
        // Слово под вопросом (C3–C5): принятая подсказка правит текст записи и идёт в словарь,
        // отказ снимает отметку и больше не предлагается.
        model.onAcceptDoubt = { [weak self] entryID, heard, canonical in
            guard let self, let entry = self.model.history.first(where: { $0.id == entryID }) else { return }
            let updated = DoubtResolution.accept(entry, heard: heard, canonical: canonical)
            self.replaceEntry(updated)
            // Текст уже вставлен: поменять и там, когда пользователь вернётся в то приложение.
            self.delivery.queueFix(entryID: entryID, text: updated.insertedText)
            let heard = heard.trimmingCharacters(in: .whitespacesAndNewlines)
            let canonical = canonical.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !canonical.isEmpty else { return }
            Task {
                try? await self.engine.remember(heard: heard, canonical: canonical,
                                                language: entry.language)
                await self.reloadGlossary()
            }
        }
        model.onRejectDoubt = { [weak self] entryID, doubt in
            guard let self, let entry = self.model.history.first(where: { $0.id == entryID }) else { return }
            self.replaceEntry(DoubtResolution.reject(entry, doubt: doubt))
            Task { try? await self.engine.rejectDoubt(heard: doubt.heard, suggestion: doubt.suggestion) }
        }
        model.onRemember = { [weak self] heard, canonical in
            guard let self else { return }
            Task {
                try? await self.engine.remember(heard: heard, canonical: canonical)
                await self.reloadGlossary()
            }
        }
        model.onRememberPractice = { [weak self] heard, canonical in
            guard let self else { throw CancellationError() }
            try await self.engine.remember(heard: heard, canonical: canonical)
            await self.reloadGlossary()
        }
        model.onCheckPolish = { [weak self] in
            guard let self, let hello = try? await self.engine.hello(polishCLI: self.model.settings.polish.cli.rawValue) else { return }
            self.applyPolishStatus(hello)
        }
        model.onForget = { [weak self] item in
            guard let self else { return }
            Task {
                try? await self.engine.forget(canonical: item.canonical)
                await self.reloadGlossary()
            }
        }
        model.onChooseProject = { [weak self] url in self?.chooseProject(url) }
        model.onUpdateSettings = { [weak self] settings in self?.applySettings(settings) }
        model.onRequestPermission = { [weak self] kind in
            switch kind {
            case .microphone:
                Permissions.requestMicrophone { _ in
                    DispatchQueue.main.async { self?.refreshPermissions(); self?.updateWarm() }
                }
            case .accessibility:
                Permissions.requestAccessibility()
            case .screenRecording:
                Permissions.requestSystemAudio()
            case .screenCapture:
                Permissions.openScreenCapture()
            }
        }
        model.onShowMeetingDetails = { [weak self] item in
            self?.shownMeetingID = item.id
            self?.loadTranscriptIfNeeded(item.id)
            self?.meetingAI.showDetails(item)
            self?.meetingFolders.showMetrics(item)
            self?.meetingLive.showTurns(item.id)
            self?.speakersController.showSpeakers(item.id)
        }
        model.onOpenTranscript = { item in
            NSWorkspace.shared.open(item.transcriptPath ?? item.folder)
        }
        model.onRevealInFinder = { [paths] url in
            NSWorkspace.shared.activateFileViewerSelecting([MeetingTitleLinks.reveal(url, paths: paths)])
        }
        model.onDeleteMeeting = { [weak self] meeting in self?.deleteMeeting(meeting) }
        model.onQuit = { NSApp.terminate(nil) }
        model.onCheckForUpdates = { [weak self] in self?.updater?.checkForUpdates() }
        model.onInstallUpdate = { [weak self] in self?.updater?.update() }
        model.onOpenMainWindow = { [weak self] in
            self?.refreshPermissions()
            self?.windows.showMain()
        }
        // Настройки — вкладка главного окна (B1): `openSettings` уже выбрал её, осталось показать окно.
        model.onOpenSettings = { [weak self] in
            self?.refreshPermissions()
            self?.refreshInputDevices()
            self?.windows.showMain()
        }
        model.onOpenFileVault = { DoctorProbe.openFileVaultSettings() }
        model.onSettingsShown = { [weak self] in
            self?.refreshFileVault()
            self?.refreshPermissions()
            self?.refreshInputDevices()
        }
        model.onRetryMeetingWithoutVoices = { [weak self] id in self?.retryMeetingWithoutVoices(id) }
        model.onRetryMeeting = { [weak self] id in self?.retryMeeting(id, diarize: true) }
        model.onCancelMeetingTranscription = { [weak self] id in self?.cancelMeetingTranscription(id) }
        model.onRestorePreviousTranscript = { [weak self] id in self?.restorePreviousTranscript(id) }
        model.onDismissMeetingSuggestion = { [weak self] in
            self?.meetingFolders.dismissCall()
        }
        model.onChooseEnginePython = { [weak self] in self?.chooseEnginePython() }
        model.onChooseCalendarCommand = { [weak self] in self?.externalCalendar.choose() }
        model.onClearCalendarCommand = { [weak self] in self?.externalCalendar.clear() }
        model.onRefreshCalendarCommand = { [weak self] in self?.externalCalendar.refresh() }
        model.onRescanSources = { [weak self] in self?.refreshSources(rescan: true) }
        model.onAddSource = { [weak self] url in self?.addSource(url) }
        model.onRemoveSource = { [weak self] item in self?.removeSource(item) }
        model.onSetCalendarEnabled = { [weak self] enabled in self?.setCalendarEnabled(enabled) }
        model.onToggleMeetingPause = { [weak self] in self?.toggleMeetingPause() }
        model.onToggleDictationPause = { [weak self] in self?.toggleDictationPause() }
        model.onFinishDictation = { [weak self] in
            guard let self, case .recording = self.machine.state else { return }
            AppLog.shared.event("keys", "hud finish state=\(self.machine.state)")
            self.apply(self.machine.handle(.finish(at: ProcessInfo.processInfo.systemUptime)))
        }
        model.onCancelDictation = { [weak self] in
            guard let self, case .recording = self.machine.state else { return }
            AppLog.shared.event("keys", "hud cancel state=\(self.machine.state)")
            self.apply(self.machine.handle(.abort))
        }
        model.onAcknowledgeConsent = { [weak self] in MenuBarPanel.dismiss(); self?.acknowledgeConsent() }
        model.onMenuVoice = { [weak self] in self?.menuVoice() }
    }
}
