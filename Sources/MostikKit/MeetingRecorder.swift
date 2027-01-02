import AVFoundation
import AudioToolbox
import CoreAudio
import Foundation
import MostikCore

/// Запись встречи двумя дорожками в одну папку (архитектура §4, §12.7).
///
/// - `mic.wav` — микрофон через собственный `AVAudioEngine` («Я»);
/// - `system.wav` — звук всех приложений через Core Audio process tap
///   (macOS 14.2+), собственный процесс исключён.
///
/// Обе дорожки — 16 кГц, моно, int16, пишутся потоково. Заголовок WAV
/// пишется с заглушками и обновляется раз в секунду записанного звука, так что
/// после падения файл остаётся валидным (теряется не больше секунды хвоста);
/// на `stop()` размеры выставляются точно.
///
/// Первый `start()` вызывает системный запрос разрешения на запись звука
/// (`NSAudioCaptureUsageDescription`) и микрофона — запускать только из
/// приложения по действию пользователя.
public final class MeetingRecorder: @unchecked Sendable {
    public enum Failure: LocalizedError {
        case alreadyRunning
        case unsupportedOS
        case noInput
        case coreAudio(String, OSStatus)

        public var errorDescription: String? {
            switch self {
            case .alreadyRunning: return L("Запись встречи уже идёт", "A meeting is already being recorded")
            case .unsupportedOS: return L("Запись звука системы требует macOS 14.2 или новее", "Recording system audio needs macOS 14.2 or later")
            case .noInput: return L("Нет устройства ввода", "No input device")
            case let .coreAudio(step, status): return L("Core Audio: \(step) — код \(status)", "Core Audio: \(step) — code \(status)")
            }
        }
    }

    /// Уровни (0…1) микрофона и системы; вызывается на главной очереди ~10 раз в секунду.
    public var onLevels: ((Float, Float) -> Void)?
    /// Дорожка перестала писаться на диск (нет места, том отключён); один раз за запись, на главной очереди.
    public var onWriteFailure: ((String) -> Void)?
    private let writeFailed = NSLock()
    private var writeFailureReported = false

    private func reportWriteFailure(_ message: String) {
        let first: Bool = writeFailed.withLock {
            defer { writeFailureReported = true }
            return !writeFailureReported
        }
        guard first else { return }
        DispatchQueue.main.async { [weak self] in self?.onWriteFailure?(message) }
    }

    public let folder: URL
    public let inRoom: Bool
    public var tracks: [MeetingWatchdog.Track] { inRoom ? [.mic] : [.mic, .system] }
    public var micURL: URL { folder.appendingPathComponent("mic.wav") }
    public var systemURL: URL { folder.appendingPathComponent("system.wav") }

    /// Сегменты дорожек (M12): первый — `mic.wav`/`system.wav` со смещением 0, после перезапуска — `mic.2.wav`…
    public var segments: [MeetingSegment] { lock.withLock { segmentList } }
    private var segmentList: [MeetingSegment] = []
    /// Когда от дорожки последний раз пришёл буфер (секунды с 1970) — для сторожа; пауза не мешает.
    private var lastBufferAt: [MeetingWatchdog.Track: Double] = [:]
    /// Пик уровня с прошлого опроса — сторож по нему понимает, есть ли звук вообще.
    private var peaks: [MeetingWatchdog.Track: Float] = [:]
    /// Нули, перегруз и RMS с прошлого опроса — для `MeetingLevelWatch` (REC-3). Паузу и залитые
    /// тишиной разрывы не считаем: это не звук входа.
    private var levelStats: [MeetingWatchdog.Track: TrackLevelStats] = [:]

    static let sampleRate: Double = 16_000
    static let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false
    )!

    private let lock = NSLock()
    /// Разводит перенастройку микрофона и разбор: иначе смена устройства в момент
    /// остановки снова запускает уже остановленный движок и микрофон остаётся открытым.
    /// Рекурсивный: `engine.stop()` может прислать уведомление о смене конфигурации в том же потоке.
    private let controlLock = NSRecursiveLock()
    /// Запрет сна по простою на время записи; снимается в `teardown`.
    private var sleepActivity: NSObjectProtocol?
    private var running = false
    private var paused = false
    private var micWriter: MeetingWAVStream?
    private var systemWriter: MeetingWAVStream?
    /// Отброшенное на полной очереди записи у уже закрытых сегментов, по имени файла (GAP-4).
    private var closedDrops: [String: WriteQueueBudget] = [:]
    /// Метки синхронизации дорожек (REC-2): начало сегмента каждой дорожки и `sync.jsonl`.
    private var syncLog = TrackSyncLog(session: UUID().uuidString)
    private var syncWriter: MeetingSyncWriter?
    private var segmentOffset: [MeetingWatchdog.Track: Double] = [:]
    private var micLevel: Float = 0
    private var systemLevel: Float = 0
    private var lastLevelsReport = Date.distantPast

    // Микрофон.
    private var engine: AVAudioEngine?
    private var micConverter: AVAudioConverter?
    private var configObserver: NSObjectProtocol?
    /// Разрыв в дорожке микрофона на время перенастройки входа — заполняется тишиной (`TrackGap`).
    private var micGap = TrackGap()
    /// Когда кончился последний буфер микрофона, монотонные часы; 0 — буферов не было.
    private var micAudioEnd: Double = 0
    private static var uptime: Double { ProcessInfo.processInfo.systemUptime }

    // Звук системы.
    private var systemTap: AnyObject?  // SystemAudioTap, macOS 14.2+
    /// Разрыв в дорожке системы на время пересборки тапа (сменили устройство вывода) — тишиной, как у микрофона.
    private var systemGap = TrackGap()
    private var systemAudioEnd: Double = 0
    /// Когда дорожка системы начата (монотонные часы): от этого момента считается разрыв, если тап
    /// пересобрали раньше, чем он отдал первый буфер.
    private var systemStartedAt: Double = 0

    /// Микрофон из Настроек (`MostikSettings.micDeviceUID`); пусто — системный вход (R3b, `MicChoice`).
    public var micDeviceUID = ""

    /// Bundle id процесса звонка, который держит микрофон (`MeetingDetector.currentMeetingBundleID`);
    /// задаётся до `start()`. nil — звонок неизвестен, системная дорожка пишет весь звук Мака (REC-5).
    public var callBundleID: String?
    /// Режим системной дорожки: tap на процессы звонка или глобальный, и почему глобальный.
    public var systemCapture: SystemCaptureFallback { lock.withLock { capture } }
    private var capture = SystemCaptureFallback(mode: .global)
    /// Семья процессов звонка и bundle id процессов, на которые встал tap.
    public var systemCaptureProcesses: (family: String?, bundles: [String]) { lock.withLock { (captureFamily, captureBundles) } }
    private var captureFamily: String?
    private var captureBundles: [String] = []
    /// Tap на процессы не собрался и дорожка ушла на глобальный — на главной очереди.
    public var onSystemCaptureChanged: (() -> Void)?

    /// Часы записи tap на процессы (без пауз) — секунда перехода на глобальный в манифест. Только под `lock`.
    private var captureClock = MeetingClock(startedAt: 0)

    /// Секунды записи tap на процессы к этому моменту. Только под `lock`.
    private var captureElapsed: Double { captureClock.elapsed(at: Self.uptime) }

    /// Звонок посреди записи перешёл в другое приложение (`SystemCaptureFallback.shouldSwitch(current:…)`):
    /// семья процессов звонка сейчас против той, на которую стоит tap. nil — переключать не надо.
    public func captureSwitchForCallChange(currentBundle: String?) -> (fallback: SystemCaptureFallback, elapsed: Double)? {
        let current = currentBundle.flatMap { CallAudioScope.family(of: $0, knownPrefixes: MeetingDetector.knownPrefixes) }
        return lock.withLock {
            var next = capture
            let elapsed = captureElapsed
            guard next.shouldSwitch(current: current, captured: captureFamily, elapsed: elapsed) else { return nil }
            return (next, elapsed)
        }
    }

    /// Процессы звонка для tap прямо сейчас; пусто — глобальный tap. Пересборка в режиме процессов не нашла
    /// ни одного (клиент закрылся, перезапустил звуковой процесс) — tap молча стал бы глобальным, а манифест
    /// говорил бы «process»: отмечаем переход и сообщаем контроллеру.
    private func callProcessObjects() -> [AudioObjectID] {
        guard lock.withLock({ capture.mode == .process }), let family = lock.withLock({ captureFamily }) else { return [] }
        let chosen = CallAudioScope.select(MeetingDetector.audioProcesses(), family: family, ownPID: getpid())
        let gone: Bool = lock.withLock {
            if !chosen.isEmpty { captureBundles = chosen.map(\.bundleID); return false }
            guard capture.mode == .process else { return false }
            capture.processesGone(at: captureElapsed)
            return true
        }
        if gone {
            NSLog("Mostik: no call processes on tap rebuild, system track is global now")
            DispatchQueue.main.async { [weak self] in self?.onSystemCaptureChanged?() }
        }
        return chosen.map { AudioObjectID($0.object) }
    }

    /// Сколько звонков держат микрофон (`MeetingDetector.currentCallCount`); задаётся до `start()`.
    /// Больше одного — системная дорожка сразу глобальная: чей звук писать, не угадываем.
    public var concurrentCalls = 0

    /// Посреди записи появился второй звонок: tap на процессы одного звонка — переход на глобальный.
    /// nil — уже глобальный.
    public func captureSwitchForMultipleCalls() -> (fallback: SystemCaptureFallback, elapsed: Double)? {
        lock.withLock {
            var next = capture
            let elapsed = captureElapsed
            guard next.multipleCalls(at: elapsed) else { return nil }
            return (next, elapsed)
        }
    }

    /// Выбрать режим системной дорожки перед стартом: приложение звонка известно, звонок один и его
    /// процессы есть — tap на них, иначе глобальный (`CallAudioScope.startCapture`).
    private func chooseCapture() {
        let family = callBundleID.flatMap { CallAudioScope.family(of: $0, knownPrefixes: MeetingDetector.knownPrefixes) }
        let found = family.map { CallAudioScope.select(MeetingDetector.audioProcesses(), family: $0, ownPID: getpid()) } ?? []
        let calls = concurrentCalls
        lock.withLock {
            captureFamily = family
            captureBundles = found.map(\.bundleID)
            captureClock = MeetingClock(startedAt: Self.uptime)
            if paused { captureClock.pause(at: Self.uptime) }
            capture = CallAudioScope.startCapture(family: family, processesFound: !found.isEmpty, concurrentCalls: calls)
        }
    }

    /// Tap на процессы звонка молчит, пока идёт звонок (`SystemCaptureFallback`): дальше пишем глобальным
    /// tap новым сегментом — та же пересборка, что у сторожа. `offset` — секунды записи к этому моменту.
    public func switchSystemToGlobal(_ fallback: SystemCaptureFallback, offset: Double) throws {
        lock.withLock { capture = fallback }
        NSLog("Mostik: call process tap stayed silent, switching system track to the global tap")
        try restart(.system, offset: offset)
    }

    public init(folder: URL, inRoom: Bool = false) {
        self.folder = folder
        self.inRoom = inRoom
    }

    deinit {
        teardown()
    }

    /// Шумо- и эхоподавление Apple (V6) для микрофона встречи; задаётся до `start()`.
    /// При заданном `voiceProcessingMode` значение считает сама запись.
    public var voiceProcessing = false

    /// REC-4: режим политики обработки голоса (`VoiceProcessingPolicy`). Задан — запись решает
    /// при старте и пересобирает микрофон, когда сменился вывод звука (наушники ↔ колонки);
    /// nil — как раньше, по `voiceProcessing` на всю запись.
    public var voiceProcessingMode: String?
    /// Решение политики по выводу; под `lock`.
    private var voiceRoute: VoiceProcessingRoute?
    private var routeListener: OutputRouteListener?
    /// Поколение сигнала смены вывода — пачка сигналов даёт одно решение. Только на `micSignals`.
    private var routeGeneration = 0
    /// Сколько раз обработку голоса переключали посреди записи (для журнала и проверок).
    public var voiceProcessingSwitches: Int { lock.withLock { voiceRoute?.switches ?? 0 } }

    public func start() throws {
        try start(continuing: [], offset: 0)
    }

    /// Продолжить запись той же встречи (W16): прежние сегменты сохраняются, новые пишутся
    /// в следующие файлы (`mic.2.wav`…) со смещением `offset` — секунды уже записанного.
    public func start(continuing previous: [MeetingSegment], offset: Double) throws {
        lock.lock()
        guard !running else {
            lock.unlock()
            throw Failure.alreadyRunning
        }
        running = true
        lock.unlock()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let fresh = previous.isEmpty
                ? [MeetingSegment(track: .mic, file: micURL.lastPathComponent, offset: 0),
                   MeetingSegment(track: .system, file: systemURL.lastPathComponent, offset: 0)]
                : MeetingContinuation.nextSegments(after: previous, offset: offset)
            func url(_ track: MeetingWatchdog.Track) -> URL {
                folder.appendingPathComponent(fresh.first { $0.track == track }?.file ?? "\(track.rawValue).wav")
            }
            let mic = try MeetingWAVStream(url: url(.mic), sampleRate: Int(Self.sampleRate))
            let system = inRoom ? nil : try MeetingWAVStream(url: url(.system), sampleRate: Int(Self.sampleRate))
            for stream in [mic, system].compactMap({ $0 }) {
                stream.onFailure = { [weak self] in self?.reportWriteFailure($0) }
            }
            let sync = MeetingSyncWriter(folder: folder)
            lock.lock()
            micWriter = mic
            systemWriter = system
            segmentList = previous + fresh.filter { tracks.contains($0.track) }
            for segment in fresh { segmentOffset[segment.track] = segment.offset }
            syncLog = TrackSyncLog(session: UUID().uuidString)
            syncWriter = sync
            lock.unlock()
            if let mode = voiceProcessingMode {
                let route = VoiceProcessingRoute(mode: mode, outputIsSpeakers: AudioRoute.outputIsSpeakers())
                voiceProcessing = route.enabled
                lock.withLock { voiceRoute = route }
                if route.followsOutput {
                    let listener = OutputRouteListener(queue: micSignals) { [weak self] in self?.outputRouteChanged() }
                    lock.withLock { routeListener = listener }
                }
            }
            try startMic()
            if !inRoom {
                chooseCapture()
                try startSystem()
            }
            // Мак не засыпает по простою, пока идёт запись (закрытую крышку это не отменяет —
            // её обрабатывает приложение паузой на время сна).
            let activity = ProcessInfo.processInfo.beginActivity(
                options: [.idleSystemSleepDisabled, .userInitiated], reason: "Mostik is recording a meeting")
            lock.withLock { sleepActivity = activity }
        } catch {
            teardown()
            throw error
        }
    }

    /// Пауза (M4): устройства не закрываем, чтобы продолжить без нового запроса доступа
    /// и без щелчка, но сэмплы не пишем. Обе дорожки стоят одинаково — синхронность сохраняется.
    public var isPaused: Bool {
        get { lock.withLock { paused } }
        set {
            lock.withLock {
                guard paused != newValue else { return }
                paused = newValue
                if newValue { micGap.pause(at: Self.uptime); systemGap.pause(at: Self.uptime); captureClock.pause(at: Self.uptime) }
                else { micGap.resume(at: Self.uptime); systemGap.resume(at: Self.uptime); captureClock.resume(at: Self.uptime) }
            }
            if newValue { report(mic: 0, system: 0) }
        }
    }

    /// Сторож (M12): когда дорожки последний раз присылали буферы и пики уровня с прошлого опроса.
    public func poll() -> (lastBuffer: [MeetingWatchdog.Track: Double], peaks: [MeetingWatchdog.Track: Float],
                           stats: [MeetingWatchdog.Track: TrackLevelStats]) {
        lock.withLock {
            let result = (lastBufferAt, peaks, levelStats)
            peaks = [:]
            levelStats = [:]
            return result
        }
    }

    /// `recording.write_drops`: что отброшено на полной очереди записи, по имени файла сегмента (GAP-4).
    /// Ключ — файл, поэтому продолженная встреча и перезапуск дорожки дописывают, а не затирают.
    public var writeDrops: [String: Any] {
        lock.withLock {
            var all = closedDrops
            for writer in [micWriter, systemWriter].compactMap({ $0 }) { all[writer.url.lastPathComponent] = writer.drops }
            return all.compactMapValues { $0.manifestValue(sampleRate: Int(Self.sampleRate)) }
        }
    }

    /// Закрыть сегмент, запомнив его отбросы. Зовётся без `lock`.
    private func closeWriter(_ writer: MeetingWAVStream?) {
        guard let writer else { return }
        let drops = writer.drops
        if drops.droppedChunks > 0 { lock.withLock { closedDrops[writer.url.lastPathComponent] = drops } }
        writer.close()
    }

    /// Перезапустить вставшую дорожку новым сегментом (M12). `offset` — секунды записи к этому моменту.
    public func restart(_ track: MeetingWatchdog.Track, offset: Double) throws {
        controlLock.lock()
        defer { controlLock.unlock() }
        guard tracks.contains(track), lock.withLock({ running }) else { return }
        let index = lock.withLock { segmentList.filter { $0.track == track }.count } + 1
        let name = MeetingSegment.fileName(track, index: index)
        let writer = try MeetingWAVStream(url: folder.appendingPathComponent(name), sampleRate: Int(Self.sampleRate))
        writer.onFailure = { [weak self] in self?.reportWriteFailure($0) }
        switch track {
        case .mic:
            lock.lock()
            let engine = self.engine
            let observer = configObserver
            let old = micWriter
            self.engine = nil
            configObserver = nil
            micConverter = nil
            micWriter = writer
            // Новый сегмент несёт своё смещение — разрыв прежнего в него не переносим.
            micGap = TrackGap(); micAudioEnd = 0
            segmentList.append(MeetingSegment(track: .mic, file: name, offset: offset))
            segmentOffset[.mic] = offset
            syncLog.reset(.mic)
            lock.unlock()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            if let engine {
                engine.inputNode.removeTap(onBus: 0)
                engine.stop()
            }
            closeWriter(old)
            try startMic()
        case .system:
            lock.lock()
            let tap = systemTap
            let old = systemWriter
            systemTap = nil
            systemWriter = writer
            systemGap = TrackGap(); systemAudioEnd = 0
            segmentList.append(MeetingSegment(track: .system, file: name, offset: offset))
            segmentOffset[.system] = offset
            syncLog.reset(.system)
            lock.unlock()
            if #available(macOS 14.2, *), let tap = tap as? SystemAudioTap { tap.stop() }
            closeWriter(old)
            try startSystem()
        }
    }

    @discardableResult
    public func stop() -> (mic: URL, system: URL) {
        teardown()
        return (micURL, systemURL)
    }

    // MARK: - Разбор

    /// Ссылки забираем под замком, а останавливаем без него: `engine.stop()` и
    /// `AudioDeviceStop` ждут колбэк, который сам берёт замок.
    private func teardown() {
        controlLock.lock()
        defer { controlLock.unlock() }
        lock.lock()
        let observer = configObserver
        let engine = self.engine
        let tap = systemTap
        let writers = [micWriter, systemWriter]
        let sync = syncWriter
        syncWriter = nil
        let activity = sleepActivity
        sleepActivity = nil
        let listener = routeListener
        routeListener = nil
        configObserver = nil
        self.engine = nil
        micConverter = nil
        systemTap = nil
        micWriter = nil
        systemWriter = nil
        running = false
        paused = false
        micGap = TrackGap(); micAudioEnd = 0
        systemGap = TrackGap(); systemAudioEnd = 0
        lastBufferAt = [:]
        peaks = [:]
        levelStats = [:]
        lock.unlock()

        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        listener?.stop()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        if #available(macOS 14.2, *), let tap = tap as? SystemAudioTap {
            tap.stop()
        }
        writers.forEach { closeWriter($0) }
        sync?.close()
    }

    // MARK: - Микрофон

    private func startMic() throws {
        let engine = AVAudioEngine()
        lock.lock()
        self.engine = engine
        lock.unlock()
        try installMicTap(on: engine)
        // Смена устройства (наушники, AirPods) останавливает движок и меняет
        // формат: пересоздаём конвертер и тап, запись продолжается в тот же файл.
        // Сам движок трогаем только после `WarmMicPolicy.settleDelay` тишины: уведомление приходит,
        // пока HAL пересобирает агрегат (AirPods уходят в HFP, когда звонок открывает микрофон),
        // и мгновенный `stop` в этот момент роняет IO-поток CoreAudio — как в диктовке 2026-10-19.
        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self, weak engine] _ in
            self?.micInputChanged(engine)
        }
        lock.lock()
        configObserver = observer
        lock.unlock()
        engine.prepare()
        try engine.start()
    }

    private func installMicTap(on engine: AVAudioEngine) throws {
        let input = engine.inputNode
        // Выбранный микрофон — только движку встречи; системный вход не меняется.
        let choice = AudioInputs.resolve(uid: micDeviceUID)
        if choice.pinned, let device = choice.device { AudioInputs.bind(input, to: device) }
        VoiceProcessing.set(input, enabled: voiceProcessing)
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw Failure.noInput }
        guard let converter = AVAudioConverter(from: format, to: Self.targetFormat) else {
            throw Failure.noInput
        }
        converter.downmix = true
        lock.lock()
        micConverter = converter
        lock.unlock()
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, when in
            self?.handleMic(buffer, hostTicks: when.isHostTimeValid ? when.hostTime : 0)
        }
    }

    /// Живая проверка (`MostikMicCheck`): то же, что делает смена устройства посреди встречи
    /// (сразу, без паузы на успокоение — проверка меряет саму перенастройку).
    @_spi(Testing) public func simulateInputChange() { reconfigureMic() }
    /// Живая проверка: сигнал смены конфигурации, как от уведомления движка (с паузой на успокоение).
    @_spi(Testing) public func simulateConfigurationSignal() { micInputChanged(lock.withLock { engine }) }

    /// Сигналы смены входа — пачкой: разрыв открывается сразу (тишина ляжет с момента, когда звук
    /// пропал), а перенастройка — одна, после `settleDelay` тишины. Только на `micSignals`.
    private let micSignals = DispatchQueue(label: "mostik.meeting.mic-settle", qos: .userInitiated)
    private var micSettle = WarmMicPolicy.Settle()

    private func micInputChanged(_ source: AVAudioEngine?) {
        guard let source else { return }  // движка уже нет: дорожку пересоздали или запись остановлена
        lock.lock()
        if engine != nil, running, micAudioEnd > 0 { micGap.open(lastAudioEnd: micAudioEnd, paused: paused) }
        lock.unlock()
        micSignals.async { [weak self] in
            guard let self else { return }
            let generation = self.micSettle.signal(formatChanged: true)
            self.micSignals.asyncAfter(deadline: .now() + WarmMicPolicy.settleDelay) { [weak self] in
                guard let self, self.micSettle.fire(generation) != nil else { return }
                self.reconfigureMic(expected: source)
            }
        }
    }
    /// Живая проверка: false — не заполнять разрыв, как до правки.
    @_spi(Testing) public var fillsGaps = true

    /// `expected` — движок, приславший сигнал: если сторож за это время пересоздал дорожку
    /// (`restart`) или запись остановлена, старый сигнал новый движок не трогает.
    private func reconfigureMic(expected: AVAudioEngine? = nil) {
        controlLock.lock()
        defer { controlLock.unlock() }
        lock.lock()
        let engine = self.engine
        if let expected, engine !== expected {
            lock.unlock()
            return
        }
        let isRunning = running
        if engine != nil, isRunning, micAudioEnd > 0 { micGap.open(lastAudioEnd: micAudioEnd, paused: paused) }
        lock.unlock()
        guard let engine, isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        do {
            try installMicTap(on: engine)
            engine.prepare()
            try engine.start()
        } catch {
            // Микрофон пропал совсем: дорожка системы продолжает писаться,
            // mic.wav остаётся валидным до текущего места.
            NSLog("Mostik: микрофон встречи не перезапустился: \(error)")
        }
    }

    // MARK: - REC-4: обработка голоса следует за выводом

    /// Сигнал смены вывода (на `micSignals`): решение — после `settleDelay` тишины, пока HAL
    /// пересобирает устройства (AirPods приходят несколькими сигналами подряд).
    private func outputRouteChanged() {
        routeGeneration += 1
        let generation = routeGeneration
        micSignals.asyncAfter(deadline: .now() + WarmMicPolicy.settleDelay) { [weak self] in
            guard let self, self.routeGeneration == generation else { return }
            self.applyOutputRoute(outputIsSpeakers: AudioRoute.outputIsSpeakers())
        }
    }

    /// Живая проверка: смена вывода без Core Audio.
    @_spi(Testing) public func simulateOutputRoute(outputIsSpeakers: Bool) {
        applyOutputRoute(outputIsSpeakers: outputIsSpeakers)
    }

    private func applyOutputRoute(outputIsSpeakers: Bool) {
        let decision: Bool? = lock.withLock {
            guard running, var route = voiceRoute else { return nil }
            let next = route.outputChanged(outputIsSpeakers: outputIsSpeakers)
            voiceRoute = route
            return next
        }
        guard let enabled = decision else { return }
        NSLog("Mostik: meeting voice processing \(enabled ? "on" : "off") after output route change")
        rebuildMic(voiceProcessing: enabled)
    }

    /// Обработку голоса с уже созданного `AVAudioEngine` не снять (memory: voice-processing-digital-zeros),
    /// поэтому движок микрофона создаётся заново. Файл тот же: разрыв на время пересборки
    /// заполняется тишиной, как при смене устройства.
    private func rebuildMic(voiceProcessing enabled: Bool) {
        controlLock.lock()
        defer { controlLock.unlock() }
        lock.lock()
        guard running, let old = engine else {
            lock.unlock()
            return
        }
        if micAudioEnd > 0 { micGap.open(lastAudioEnd: micAudioEnd, paused: paused) }
        let observer = configObserver
        engine = nil
        configObserver = nil
        micConverter = nil
        lock.unlock()
        voiceProcessing = enabled
        if let observer { NotificationCenter.default.removeObserver(observer) }
        old.inputNode.removeTap(onBus: 0)
        old.stop()
        startRebuiltMic(attempt: 1)
    }

    /// Сколько раз пробовать поднять микрофон после пересборки: вход приходит позже вывода
    /// (гарнитура Bluetooth переключает профиль), и первая попытка видит формат 0 Гц.
    static let rebuildAttempts = 3

    /// Поднять новый движок микрофона; не вышло — убрать недоделанный движок (без наблюдателя
    /// смены входа он больше не ожил бы) и повторить после `settleDelay`. Под `controlLock`.
    private func startRebuiltMic(attempt: Int) {
        do {
            try startMic()
        } catch {
            dropFailedMic()
            NSLog("Mostik: meeting microphone did not restart after voice processing change (attempt \(attempt)): \(error)")
            guard attempt < Self.rebuildAttempts else { return }
            micSignals.asyncAfter(deadline: .now() + WarmMicPolicy.settleDelay) { [weak self] in
                guard let self else { return }
                self.controlLock.lock()
                defer { self.controlLock.unlock() }
                // Сторож мог уже пересоздать дорожку, а запись — остановиться.
                guard self.lock.withLock({ self.running && self.engine == nil }) else { return }
                self.startRebuiltMic(attempt: attempt + 1)
            }
        }
    }

    private func dropFailedMic() {
        lock.lock()
        let failed = engine
        let observer = configObserver
        engine = nil
        configObserver = nil
        micConverter = nil
        lock.unlock()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if let failed {
            failed.inputNode.removeTap(onBus: 0)
            failed.stop()
        }
    }

    private func handleMic(_ buffer: AVAudioPCMBuffer, hostTicks: UInt64 = 0) {
        lock.lock()
        let converter = micConverter
        let writer = micWriter
        let skip = paused
        lastBufferAt[.mic] = Date().timeIntervalSince1970
        let now = Self.uptime
        let length = Double(buffer.frameLength) / buffer.format.sampleRate
        // Пока вход перенастраивался, звук не шёл: без тишины на месте разрыва дорожка съезжает
        // раньше относительно звука системы, и реплики расходятся по времени.
        let gap = skip ? 0 : micGap.close(bufferStart: now - length)
        micAudioEnd = now
        lock.unlock()
        guard let converter, let writer else { return }
        if gap > 0, fillsGaps { writer.append(Data(count: Int(gap * Self.sampleRate) * 2)) }
        // Конвертер гоняем и на паузе: у ресемплера своё состояние, без входа он «щёлкнет» на продолжении.
        guard let pcm = MeetingAudio.convert(buffer, with: converter), !skip else { return }
        markSync(.mic, writer: writer, hostTicks: hostTicks)
        writer.append(pcm.int16)
        lock.withLock {
            peaks[.mic] = max(peaks[.mic] ?? 0, pcm.level)
            levelStats[.mic, default: TrackLevelStats()].merge(pcm.stats)
        }
        report(mic: pcm.level)
    }

    // MARK: - Система

    private func startSystem() throws {
        guard #available(macOS 14.2, *) else { throw Failure.unsupportedOS }
        let tap = SystemAudioTap { [weak self] buffer, hostTicks in
            self?.handleSystem(buffer, hostTicks: hostTicks)
        }
        tap.clockUID = systemClockUID
        tap.processObjects = { [weak self] in self?.callProcessObjects() ?? [] }
        tap.onProcessTapFailed = { [weak self] _ in
            guard let self else { return }
            self.lock.withLock { self.capture.tapFailed(at: self.captureElapsed) }
            DispatchQueue.main.async { [weak self] in self?.onSystemCaptureChanged?() }
        }
        // Тап пересобирается под новое устройство вывода: пока он стоит, звук не идёт.
        tap.onInterruption = { [weak self] in self?.systemInterrupted() }
        try tap.start()
        lock.lock()
        systemTap = tap
        systemStartedAt = Self.uptime
        lock.unlock()
    }

    private func systemInterrupted() {
        lock.withLock {
            guard running else { return }
            // Буферов ещё не было (агрегат на устройстве, которое молчит) — тишина идёт с начала дорожки.
            systemGap.open(lastAudioEnd: systemAudioEnd > 0 ? systemAudioEnd : systemStartedAt, paused: paused)
        }
    }

    private func handleSystem(_ pcm: MeetingAudio.Converted, hostTicks: UInt64 = 0) {
        lock.lock()
        let writer = systemWriter
        let skip = paused
        lastBufferAt[.system] = Date().timeIntervalSince1970
        if !skip {
            peaks[.system] = max(peaks[.system] ?? 0, pcm.level)
            levelStats[.system, default: TrackLevelStats()].merge(pcm.stats)
        }
        let now = Self.uptime
        let length = Double(pcm.int16.count / 2) / Self.sampleRate
        // Пока тап пересобирался под новое устройство вывода, буферов не было: без тишины на месте
        // разрыва дорожка собеседников съезжает раньше относительно микрофона.
        let gap = skip ? 0 : systemGap.close(bufferStart: now - length)
        systemAudioEnd = now
        lock.unlock()
        guard !skip else { return }
        if gap > 0, fillsGaps { writer?.append(Data(count: Int(gap * Self.sampleRate) * 2)) }
        if let writer { markSync(.system, writer: writer, hostTicks: hostTicks) }
        writer?.append(pcm.int16)
        report(system: pcm.level)
    }

    /// Живая проверка (`MostikMicCheck`): пересобрать тап так же, как при смене устройства вывода.
    @_spi(Testing) public func simulateOutputChange() {
        if #available(macOS 14.2, *) { (lock.withLock { systemTap } as? SystemAudioTap)?.rebuild(reason: "проверка") }  // l10n-guard: журнал
    }
    /// Живая проверка: то, что делает уведомление Core Audio о смене вывода или частоты, — сверить и пересобрать.
    @_spi(Testing) public func checkSystemOutput() {
        if #available(macOS 14.2, *) { (lock.withLock { systemTap } as? SystemAudioTap)?.check() }
    }
    /// Живая проверка: привязать агрегат к этому устройству вместо вывода по умолчанию — так выглядит
    /// запись, начатая на одном устройстве, когда вывод уже сменили. Меняется и на ходу.
    @_spi(Testing) public var systemClockUID: String? {
        didSet {
            if #available(macOS 14.2, *) { (lock.withLock { systemTap } as? SystemAudioTap)?.clockUID = systemClockUID }
        }
    }
    /// Живая проверка: к чему привязан тап и сколько раз пересобирался.
    @_spi(Testing) public var systemTapState: (binding: SystemTapBinding, rebuilds: Int)? {
        guard #available(macOS 14.2, *), let tap = lock.withLock({ systemTap }) as? SystemAudioTap else { return nil }
        return tap.snapshot
    }

    // MARK: - Синхронизация дорожек (REC-2)

    /// Раз в 10 с на дорожку: какой сэмпл дорожки (на её общей шкале) пришёлся на какой `hostTime`.
    /// Зовётся до постановки буфера в очередь: сэмпл — первый в этом буфере.
    private func markSync(_ track: MeetingWatchdog.Track, writer: MeetingWAVStream, hostTicks: UInt64) {
        let host = MeetingSyncWriter.seconds(hostTicks: hostTicks)
        let row: (String, MeetingSyncWriter)? = lock.withLock {
            guard let syncWriter, syncLog.due(track, hostTime: host) else { return nil }
            let sample = TrackSyncLog.sample(segmentOffset: segmentOffset[track] ?? 0,
                                             samplesInSegment: writer.samplesQueued, rate: Int(Self.sampleRate))
            return (syncLog.line(track: track, sample: sample, hostTime: host, rate: Int(Self.sampleRate),
                                 file: writer.url.lastPathComponent), syncWriter)
        }
        if let row { row.1.append(row.0) }
    }

    // MARK: - Уровни

    private func report(mic: Float? = nil, system: Float? = nil) {
        lock.lock()
        if let mic { micLevel = mic }
        if let system { systemLevel = system }
        let now = Date()
        let due = now.timeIntervalSince(lastLevelsReport) >= 0.1
        if due { lastLevelsReport = now }
        let levels = (micLevel, systemLevel)
        let callback = onLevels
        lock.unlock()
        guard due, let callback else { return }
        DispatchQueue.main.async { callback(levels.0, levels.1) }
    }
}

// MARK: - Конвертация

enum MeetingAudio {
    struct Converted {
        let int16: Data
        let level: Float
        /// Нули, перегруз и RMS этого буфера — для `MeetingLevelWatch` (REC-3).
        var stats = TrackLevelStats()
    }

    /// Любой формат → 16 кГц моно → int16 LE. Конвертер хранит состояние
    /// ресемплера между вызовами, поэтому на один поток — один конвертер.
    static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter) -> Converted? {
        let ratio = MeetingRecorder.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: MeetingRecorder.targetFormat, frameCapacity: capacity) else {
            return nil
        }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, let samples = output.floatChannelData?[0] else { return nil }
        return pack(samples, count: Int(output.frameLength))
    }

    static func pack(_ samples: UnsafePointer<Float>, count: Int) -> Converted {
        guard count > 0 else { return Converted(int16: Data(), level: 0) }
        var data = Data(count: count * 2)
        var sumSquares: Float = 0
        var stats = TrackLevelStats()
        data.withUnsafeMutableBytes { raw in
            let out = raw.bindMemory(to: Int16.self)
            for i in 0..<count {
                let value = max(-1, min(1, samples[i]))
                sumSquares += value * value
                stats.add(value)
                out[i] = Int16(value * 32767).littleEndian
            }
        }
        let rms = (sumSquares / Float(count)).squareRoot()
        // Уровень для индикатора: -50…0 dBFS → 0…1.
        let db = 20 * log10(max(rms, 1e-6))
        return Converted(int16: data, level: max(0, min(1, (db + 50) / 50)), stats: stats)
    }
}

// MARK: - Потоковый WAV

/// WAV 16 бит моно, который валиден в любой момент записи.
///
/// Заголовок сразу пишется с заглушкой 0xFFFFFFFF («длина неизвестна» —
/// так пишут потоковые рекордеры, ffmpeg читает до конца файла), затем
/// размеры обновляются каждую секунду звука и точно — на `close()`.
/// Запись идёт на своей последовательной очереди: колбэки звука не ждут диска.
final class MeetingWAVStream: @unchecked Sendable {
    static let headerSize = 44

    let url: URL
    private let sampleRate: Int
    private let handle: FileHandle
    private let queue: DispatchQueue
    private var dataBytes = 0
    private var bytesSincePatch = 0
    private var closed = false
    /// Первая неудачная запись на диск; дальше не повторяется.
    var onFailure: ((String) -> Void)?
    private var failed = false
    /// Предел очереди (GAP-4): диск встал — новые буферы отбрасываются, а не копятся в памяти.
    /// Под `budgetLock`: его берёт колбэк звука, держит мгновения и никогда не ждёт диска.
    private var budget: WriteQueueBudget
    private let budgetLock = NSLock()

    init(url: URL, sampleRate: Int) throws {
        self.url = url
        self.sampleRate = sampleRate
        self.queue = DispatchQueue(label: "mostik.meeting.wav.\(url.lastPathComponent)", qos: .utility)
        self.budget = WriteQueueBudget.forTrack(sampleRate: sampleRate)
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: Self.header(sampleRate: sampleRate, dataBytes: nil))
    }

    /// Сколько отброшено (GAP-4) и на каком сэмпле файла ляжет следующий буфер (REC-2): отброшенное
    /// считается — оно станет тишиной (`WriteQueueBudget.owedBytes`).
    var drops: WriteQueueBudget { budgetLock.withLock { budget } }
    var samplesQueued: Int64 { budgetLock.withLock { Int64(budget.timelineBytes / 2) } }

    /// Поставить звук в очередь записи. false — очередь полна (диск не успевает), буфер отброшен;
    /// его длина допишется нулями перед следующим принятым буфером, шкала дорожки не съезжает.
    @discardableResult
    func append(_ data: Data) -> Bool {
        guard !data.isEmpty else { return true }
        let (padding, firstDrop): (Int?, Bool) = budgetLock.withLock {
            let padding = budget.admitPadded(data.count)
            return (padding, padding == nil && budget.dropRun == 1)
        }
        guard let padding else {
            // В журнал — начало каждой серии отбросов, итог — при закрытии.
            if firstDrop { NSLog("Mostik: write queue full for \(url.lastPathComponent), dropping audio") }
            return false
        }
        queue.async { [self] in
            defer { budgetLock.withLock { budget.finished(padding + data.count) } }
            guard !closed else { return }
            _ = writeZeros(padding) && write(data)
        }
        return true
    }

    /// На очереди записи: дописать данные; false — диск отказал (сказано один раз).
    private func write(_ data: Data) -> Bool {
        do {
            try handle.write(contentsOf: data)
        } catch {
            NSLog("Mostik: запись \(url.lastPathComponent) не удалась: \(error)")
            if !failed { failed = true; onFailure?(error.localizedDescription) }
            return false
        }
        dataBytes += data.count
        bytesSincePatch += data.count
        if bytesSincePatch >= sampleRate * 2 {
            bytesSincePatch = 0
            patchHeader()
        }
        return true
    }

    /// На очереди записи: тишина вместо отброшенного (GAP-4), кусками — без большого буфера в памяти.
    private func writeZeros(_ bytes: Int) -> Bool {
        guard bytes > 0 else { return true }
        let block = Data(count: min(bytes, 64 * 1024))
        var left = bytes
        while left > 0 {
            let n = min(left, block.count)
            guard write(n == block.count ? block : block.prefix(n)) else { return false }
            left -= n
        }
        return true
    }

    func close() {
        let dropped = drops
        if dropped.droppedChunks > 0 {
            NSLog("Mostik: \(url.lastPathComponent) dropped \(dropped.droppedChunks) buffers (\(dropped.droppedSeconds(sampleRate: sampleRate)) s) on a full write queue")
        }
        // Отброшенное в самом конце (диск так и не ожил) — тоже тишиной: длина файла = время записи.
        let owed = budgetLock.withLock { budget.settleOwed() }
        queue.sync {
            guard !closed else { return }
            if owed > 0, !failed { _ = writeZeros(owed) }
            closed = true
            patchHeader()
            try? handle.synchronize()
            try? handle.close()
        }
    }

    private func patchHeader() {
        do {
            let end = try handle.offset()
            try handle.seek(toOffset: 4)
            try handle.write(contentsOf: Self.u32(36 + dataBytes))
            try handle.seek(toOffset: 40)
            try handle.write(contentsOf: Self.u32(dataBytes))
            try handle.seek(toOffset: end)
        } catch {
            NSLog("Mostik: заголовок \(url.lastPathComponent) не обновился: \(error)")
        }
    }

    static func u32(_ value: Int) -> Data {
        var little = UInt32(truncatingIfNeeded: value).littleEndian
        return Data(bytes: &little, count: 4)
    }

    /// `dataBytes == nil` — заглушка «длина неизвестна».
    static func header(sampleRate: Int, dataBytes: Int?) -> Data {
        func u16(_ value: Int) -> Data {
            var little = UInt16(value).littleEndian
            return Data(bytes: &little, count: 2)
        }
        var data = Data()
        data.append(contentsOf: Array("RIFF".utf8))
        data.append(dataBytes.map { u32(36 + $0) } ?? u32(0xFFFF_FFFF))
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        data.append(u32(16))
        data.append(u16(1))  // PCM
        data.append(u16(1))  // моно
        data.append(u32(sampleRate))
        data.append(u32(sampleRate * 2))
        data.append(u16(2))
        data.append(u16(16))
        data.append(contentsOf: Array("data".utf8))
        data.append(dataBytes.map { u32($0) } ?? u32(0xFFFF_FFFF - 36))
        return data
    }
}

// MARK: - Core Audio process tap

/// Глобальный тап на весь вывод системы, кроме собственного процесса,
/// в приватном aggregate-устройстве. Порядок разбора обратный созданию:
/// IOProc → aggregate → tap.
///
/// Тап глобальный и слышит приложения на любом устройстве, но часы и частоту агрегату даёт одно —
/// вывод по умолчанию на момент сборки. Сменили вывод (наушники) или у устройства сменилась частота —
/// тап пересобирается под новое (`SystemTapFollow`); о перерыве узнаёт `onInterruption`.
@available(macOS 14.2, *)
final class SystemAudioTap: @unchecked Sendable {
    /// Звук и метка времени Core Audio его первого кадра (тики `mach_absolute_time`, 0 — нет метки).
    typealias Sink = (MeetingAudio.Converted, UInt64) -> Void

    private let sink: Sink
    private let queue = DispatchQueue(label: "mostik.meeting.system-tap", qos: .userInitiated)
    /// Уведомления Core Audio и отложенная сверка — отдельно от звука.
    private let listenQueue = DispatchQueue(label: "mostik.meeting.system-tap.listen", qos: .utility)
    /// Сборка, пересборка и остановка — по одной. Рекурсивный: остановка зовётся и из `deinit`.
    private let control = NSRecursiveLock()
    /// Формат и пересчёт читает колбэк звука, меняет пересборка.
    private let state = NSLock()
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var converter: AVAudioConverter?
    private var sourceFormat: AVAudioFormat?
    /// Различаются ли каналы звонка — под `state`; в журнал при остановке.
    private var spread = StereoSpread()
    private var active = false
    private var follow = SystemTapFollow(bound: SystemTapBinding(outputUID: nil, rate: 0))
    private var rebuilds = 0
    private var lastRebuildAt: Double = 0
    private var pendingCheck: DispatchWorkItem?
    private struct Listener {
        let object: AudioObjectID
        var address: AudioObjectPropertyAddress
        let block: AudioObjectPropertyListenerBlock
    }
    /// На системном объекте — на всю запись; на агрегате и устройстве вывода — до пересборки.
    private var systemListeners: [Listener] = []
    private var deviceListeners: [Listener] = []

    /// Тап сейчас встанет на пересборку: буферов не будет, пока она идёт.
    var onInterruption: (() -> Void)?
    /// Проверка: устройство, к которому привязать агрегат, вместо вывода по умолчанию.
    var clockUID: String? {
        get { state.withLock { clockOverride } }
        set { state.withLock { clockOverride = newValue } }
    }
    private var clockOverride: String?
    var snapshot: (binding: SystemTapBinding, rebuilds: Int) {
        control.lock(); defer { control.unlock() }
        return (follow.bound, rebuilds)
    }

    init(sink: @escaping Sink) {
        self.sink = sink
    }

    deinit { stop() }

    func start() throws {
        control.lock(); defer { control.unlock() }
        do {
            try build()
            active = true
            listen(on: AudioObjectID(kAudioObjectSystemObject),
                   [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultSystemOutputDevice],
                   into: &systemListeners)
        } catch {
            stop()
            throw error
        }
    }

    func stop() {
        control.lock(); defer { control.unlock() }
        active = false
        pendingCheck?.cancel()
        pendingCheck = nil
        unlisten(&systemListeners)
        dismantle()
        let summary = state.withLock { () -> String? in
            defer { spread = StereoSpread() }
            return spread.summary
        }
        if let summary { AppLog.shared.event("meeting", summary) }
    }

    /// Тап, агрегат, запуск — и привязка, под которую всё собрано.
    private func build() throws {
        try createTap()
        let outputUID = try createAggregate()
        try startIO()
        follow.rebuilt(SystemTapBinding(outputUID: outputUID, rate: state.withLock { sourceFormat?.sampleRate ?? 0 }))
        // Частота агрегата и самого устройства: её меняют и без смены вывода (плеер под файл, «Настройка Audio-MIDI»).
        listen(on: aggregateID, [kAudioDevicePropertyNominalSampleRate], into: &deviceListeners)
        if let outputUID, let device = CoreAudioQuery.device(uid: outputUID) {
            listen(on: device, [kAudioDevicePropertyNominalSampleRate], into: &deviceListeners)
        }
    }

    private func dismantle() {
        unlisten(&deviceListeners)
        if aggregateID != kAudioObjectUnknown, let procID {
            AudioDeviceStop(aggregateID, procID)
            AudioDeviceDestroyIOProcID(aggregateID, procID)
        }
        procID = nil
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
        state.withLock { converter = nil }
    }

    // MARK: слежение за устройством вывода

    private func listen(on object: AudioObjectID, _ selectors: [AudioObjectPropertySelector], into list: inout [Listener]) {
        for selector in selectors {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in self?.scheduleCheck() }
            if AudioObjectAddPropertyListenerBlock(object, &address, listenQueue, block) == noErr {
                list.append(Listener(object: object, address: address, block: block))
            }
        }
    }

    private func unlisten(_ list: inout [Listener]) {
        for var listener in list {
            AudioObjectRemovePropertyListenerBlock(listener.object, &listener.address, listenQueue, listener.block)
        }
        list.removeAll()
    }

    /// Уведомления о смене устройства идут пачкой — сверяемся, когда стихли.
    private func scheduleCheck(after delay: TimeInterval = SystemTapFollow.settle) {
        control.lock(); defer { control.unlock() }
        guard active else { return }
        pendingCheck?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.check() }
        pendingCheck = work
        listenQueue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// Вывод по умолчанию и частота агрегата — те же, под которые собран тап? Нет — пересборка.
    func check() {
        control.lock(); defer { control.unlock() }
        guard active else { return }
        let rate = aggregateID != kAudioObjectUnknown
            ? CoreAudioQuery.float64(aggregateID, kAudioDevicePropertyNominalSampleRate) ?? 0 : 0
        let current = SystemTapBinding(outputUID: wantedOutputUID(), rate: rate)
        guard follow.decide(current: current) == .rebuild else { return }
        let since = ProcessInfo.processInfo.systemUptime - lastRebuildAt
        guard since >= SystemTapFollow.minSpacing else {
            scheduleCheck(after: SystemTapFollow.minSpacing - since)
            return
        }
        rebuild(reason: "вывод \(follow.bound.outputUID ?? "—") на \(follow.bound.rate) Гц → \(current.outputUID ?? "—") на \(rate) Гц")  // l10n-guard: журнал
    }

    private func wantedOutputUID() -> String? { clockUID ?? CoreAudioQuery.defaultOutputUID() }

    /// Разобрать и собрать заново под нынешнее устройство вывода. Не вышло (устройство ещё не готово) —
    /// несколько повторов; дальше замолчавшую дорожку перезапустит сторож встречи новым сегментом.
    func rebuild(reason: String) {
        control.lock(); defer { control.unlock() }
        guard active else { return }
        NSLog("Mostik: звук системы пересобирается — \(reason)")
        lastRebuildAt = ProcessInfo.processInfo.systemUptime
        onInterruption?()
        dismantle()
        do {
            try build()
            rebuilds += 1
        } catch {
            dismantle()
            NSLog("Mostik: звук системы не пересобрался: \(error.localizedDescription)")
            if let retry = follow.failed() {
                pendingCheck?.cancel()
                let work = DispatchWorkItem { [weak self] in self?.rebuild(reason: "повтор") }  // l10n-guard: журнал
                pendingCheck = work
                listenQueue.asyncAfter(deadline: .now() + retry, execute: work)
            }
        }
    }

    // MARK: сборка

    private var tapUUID = UUID()

    /// Процессы звонка для tap (REC-5): пусто — глобальный tap на всё, кроме себя. Спрашивается на каждой
    /// сборке: браузер мог завести новый хелпер.
    var processObjects: () -> [AudioObjectID] = { [] }
    /// Tap на процессы не собрался — эта и следующие сборки глобальные. Зовётся под `control`.
    var onProcessTapFailed: ((OSStatus) -> Void)?

    private func createTap() throws {
        // У каждой сборки свой тап: агрегат ссылается на него по UUID.
        tapUUID = UUID()
        var id = AudioObjectID(kAudioObjectUnknown)
        let processes = processObjects()
        if !processes.isEmpty {
            let status = AudioHardwareCreateProcessTap(describe(CATapDescription(stereoMixdownOfProcesses: processes)), &id)
            if status != noErr || id == kAudioObjectUnknown {
                // Запасной путь — глобальный tap, как до REC-5; решение и запись в манифест — у рекордера.
                NSLog("Mostik: process tap failed (\(status)), falling back to the global tap")
                id = AudioObjectID(kAudioObjectUnknown)
                onProcessTapFailed?(status)
            }
        }
        if id == kAudioObjectUnknown {
            var excluded: [AudioObjectID] = []
            if let own = CoreAudioQuery.processObject(pid: getpid()) {
                excluded.append(own)
            }
            let status = AudioHardwareCreateProcessTap(describe(CATapDescription(stereoGlobalTapButExcludeProcesses: excluded)), &id)
            guard status == noErr, id != kAudioObjectUnknown else {
                throw MeetingRecorder.Failure.coreAudio("AudioHardwareCreateProcessTap", status)
            }
        }
        tapID = id

        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let formatStatus = AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &asbd)
        guard formatStatus == noErr, let format = AVAudioFormat(streamDescription: &asbd) else {
            throw MeetingRecorder.Failure.coreAudio("kAudioTapPropertyFormat", formatStatus)
        }
        guard let converter = AVAudioConverter(from: format, to: MeetingRecorder.targetFormat) else {
            throw MeetingRecorder.Failure.coreAudio(L("AVAudioConverter для тапа", "AVAudioConverter for the tap"), -1)
        }
        converter.downmix = true
        state.withLock {
            sourceFormat = format
            self.converter = converter
        }
    }

    private func describe(_ description: CATapDescription) -> CATapDescription {
        description.uuid = tapUUID
        description.name = "Mostik meeting"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        return description
    }

    /// Возвращает UID устройства, давшего агрегату часы.
    private func createAggregate() throws -> String? {
        let outputUID = wantedOutputUID()
        var description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Mostik Meeting Tap",
            kAudioAggregateDeviceUIDKey: "mostik.meeting.\(UUID().uuidString)",
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapDriftCompensationKey: true,
                    kAudioSubTapUIDKey: tapUUID.uuidString,
                ]
            ],
        ]
        // Устройство вывода как главное даёт часы; без него тап тоже работает.
        if let outputUID {
            description[kAudioAggregateDeviceMainSubDeviceKey] = outputUID
            description[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: outputUID]]
        }
        var id = AudioObjectID(kAudioObjectUnknown)
        let status = AudioHardwareCreateAggregateDevice(description as CFDictionary, &id)
        guard status == noErr, id != kAudioObjectUnknown else {
            throw MeetingRecorder.Failure.coreAudio("AudioHardwareCreateAggregateDevice", status)
        }
        aggregateID = id
        try adoptAggregateRate()
        return outputUID
    }

    /// Буферы приходят с частотой агрегатного устройства (часы устройства вывода), а не с той,
    /// что в описании тапа. При расхождении (динамики на 44,1 кГц, тап назвал 48) звук собеседников
    /// записывался ускоренным на 8,8 %, и дорожка системы уезжала от микрофона — 5 минут за час.
    private func adoptAggregateRate() throws {
        guard let format = state.withLock({ sourceFormat }),
              let rate = CoreAudioQuery.float64(aggregateID, kAudioDevicePropertyNominalSampleRate),
              rate > 0, abs(rate - format.sampleRate) > 0.5 else { return }
        var asbd = format.streamDescription.pointee
        asbd.mSampleRate = rate
        guard let actual = AVAudioFormat(streamDescription: &asbd),
              let converter = AVAudioConverter(from: actual, to: MeetingRecorder.targetFormat) else {
            throw MeetingRecorder.Failure.coreAudio(L("AVAudioConverter для тапа", "AVAudioConverter for the tap"), -1)
        }
        NSLog("Mostik: звук системы идёт на \(rate) Гц, тап назвал \(format.sampleRate) — берём частоту устройства")
        converter.downmix = true
        state.withLock {
            sourceFormat = actual
            self.converter = converter
        }
    }

    private func startIO() throws {
        var proc: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&proc, aggregateID, queue) {
            [weak self] _, inputData, inputTime, _, _ in
            let time = inputTime.pointee
            self?.handle(inputData, hostTicks: time.mFlags.contains(.hostTimeValid) ? time.mHostTime : 0)
        }
        guard status == noErr, let proc else {
            throw MeetingRecorder.Failure.coreAudio("AudioDeviceCreateIOProcIDWithBlock", status)
        }
        procID = proc
        let startStatus = AudioDeviceStart(aggregateID, proc)
        guard startStatus == noErr else {
            throw MeetingRecorder.Failure.coreAudio("AudioDeviceStart", startStatus)
        }
    }

    private func handle(_ inputData: UnsafePointer<AudioBufferList>, hostTicks: UInt64) {
        let (format, converter) = state.withLock { (sourceFormat, self.converter) }
        guard let format, let converter,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: inputData, deallocator: nil),
              buffer.frameLength > 0
        else { return }
        measureSpread(buffer)
        guard let converted = MeetingAudio.convert(buffer, with: converter) else { return }
        sink(converted, hostTicks)
    }

    /// Энергия каналов и их разности по каждому четвёртому кадру, до сведения в моно.
    private func measureSpread(_ buffer: AVAudioPCMBuffer) {
        guard buffer.format.channelCount == 2, let channels = buffer.floatChannelData else { return }
        let frames = Int(buffer.frameLength), stride = buffer.stride
        var left: Float = 0, right: Float = 0, side: Float = 0, count: Float = 0
        var frame = 0
        while frame < frames {
            let l = channels[0][frame * stride], r = channels[1][frame * stride]
            left += l * l; right += r * r; side += (l - r) * (l - r)
            count += 1
            frame += 4
        }
        guard count > 0 else { return }
        let seconds = Double(frames) / buffer.format.sampleRate
        state.withLock {
            spread.add(left: Double(left / count), right: Double(right / count), side: Double(side / count), seconds: seconds)
        }
    }
}

// MARK: - Запросы к Core Audio

enum CoreAudioQuery {
    static func processObject(pid: pid_t) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid = pid
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address,
            UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object
        )
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    /// Устройство, на котором звучат приложения (вывод по умолчанию); нет его — устройство системных звуков.
    static func defaultOutputUID() -> String? {
        for selector in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultSystemOutputDevice] {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var device = AudioObjectID(kAudioObjectUnknown)
            var size = UInt32(MemoryLayout<AudioObjectID>.size)
            guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
                  device != kAudioObjectUnknown, let uid = string(device, kAudioDevicePropertyDeviceUID) else { continue }
            return uid
        }
        return nil
    }

    /// Устройство по UID; nil — такого сейчас нет.
    static func device(uid: String) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfUID = uid as CFString
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafePointer(to: &cfUID) { qualifier in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                       UInt32(MemoryLayout<CFString>.size), qualifier, &size, &device)
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value)
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    static func float64(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Float64? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    static func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    static func objectList(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var list = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &list) == noErr else { return [] }
        return Array(list.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }
}
