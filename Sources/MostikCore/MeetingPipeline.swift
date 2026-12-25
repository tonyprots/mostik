import Foundation

/// Что очередь встреч шлёт процессу движка (ARCH-6). `EngineClient` подписывается под этот договор
/// в приложении; тесты подставляют поддельный движок.
public protocol MeetingPipelineEngine: AnyObject {
    /// Номер живого процесса движка (не повторяется за жизнь приложения); nil — процесса нет и команда
    /// `meeting` никуда не уйдёт. По номеру `engineRunning()` не шлёт задание второй раз тому же процессу.
    var liveProcess: Int? { get }
    /// Команда `meeting`; ответ — id команды, по нему приходят `meeting_done` и `error`.
    func meeting(mic: URL, system: URL, outDir: URL, language: String, speakers: Int?,
                 marks: [MeetingMarkPayload], title: String?, attendees: [String], diarize: Bool) -> Int
    /// Команда `meeting_cancel`; ответ — поле `cancelled` («running», «queued», «none»).
    func meetingCancel(outDir: URL) async throws -> String?
}

/// Встреча, отправленная движку. Параметры храним, чтобы повторить после перезапуска движка.
public struct MeetingJob: Equatable {
    public var command: Int
    public let meeting: String
    public let mic: URL
    public let system: URL
    public let outDir: URL
    public let language: String
    public let marks: [MeetingMarkPayload]
    public let title: String?
    public let attendees: [String]
    /// Сколько раз задание ушло живому процессу (`MeetingRetryPolicy`).
    public var attempts: Int
    /// false — повтор после нехватки памяти: без модели голосов (R3a).
    public var diarize: Bool
    /// Процесс движка, которому ушла последняя команда задания (`liveProcess`); nil — процесса не было.
    public var process: Int?

    public init(command: Int, meeting: String, mic: URL, system: URL, outDir: URL, language: String,
                marks: [MeetingMarkPayload], title: String?, attendees: [String], attempts: Int = 1, diarize: Bool = true,
                process: Int? = nil) {
        self.command = command; self.meeting = meeting; self.mic = mic; self.system = system; self.outDir = outDir
        self.language = language; self.marks = marks; self.title = title; self.attendees = attendees
        self.attempts = attempts; self.diarize = diarize; self.process = process
    }
}

/// Строка встречи, которую правит очередь: только поля, которые трогает `MeetingPipeline.Change`.
/// `AppModel.MeetingItem` подписан в `Sources/Mostik/MeetingPipelineWiring.swift`, тесты — своей строкой; смысл изменений — в `Change.apply`.
public protocol MeetingPipelineRow {
    mutating func setProcessing(_ label: String)
    mutating func setFailed(_ message: String)
    mutating func setDone()
    var progress: Double? { get set }
    var failureCode: String? { get set }
    var transcriptPath: URL? { get set }
    var speakers: Int { get set }
    var diarizationUnavailable: Bool { get set }
    var diarizationFailed: Bool { get set }
}

/// Очередь расшифровки встреч (ARCH-6): отправка, повтор после падения движка, сопоставление
/// `meeting_done` и `error` с заданием по id команды, отмена, восстановление брошенных встреч.
/// Живёт на главном потоке; строку встречи в интерфейсе правит хозяин через `update`.
@MainActor
public final class MeetingPipeline {
    /// Что поменять в строке встречи. Поля, которых изменение не называет, остаются как были.
    public enum Change: Equatable {
        /// Состояние «идёт»: подпись, доля (nil — неизвестна); `clearFailure` снимает код прошлого сбоя.
        case processing(String, progress: Double?, clearFailure: Bool)
        /// Ход расшифровки от движка: фаза и короткое имя модели — подпись собирает интерфейс.
        case progress(phase: String, model: String, share: Double?)
        /// Сбой. `code` nil — код сбоя у строки не меняется.
        case failed(String, code: String?)
        /// Готово: путь к `transcript.md` и сведения из манифеста.
        case done(transcript: URL, speakers: Int, diarizationUnavailable: Bool, diarizationFailed: Bool)

        /// Применить изменение к строке: поля, которых изменение не называет, не трогаем.
        /// `progressLabel` собирает подпись хода из фазы и короткого имени модели (язык интерфейса — у хозяина).
        public func apply<Row: MeetingPipelineRow>(to row: inout Row, progressLabel: (_ phase: String, _ model: String) -> String) {
            switch self {
            case let .processing(label, progress, clearFailure):
                row.setProcessing(label)
                row.progress = progress
                if clearFailure { row.failureCode = nil }
            case let .progress(phase, model, share):
                row.setProcessing(progressLabel(phase, model))
                row.progress = share
            case let .failed(message, code):
                row.setFailed(message)
                if let code { row.failureCode = code }
            case let .done(transcript, speakers, unavailable, failed):
                row.setDone()
                row.transcriptPath = transcript
                row.speakers = speakers
                row.diarizationUnavailable = unavailable
                row.diarizationFailed = failed
            }
        }
    }

    /// Встречи, ждущие расшифровки, по порядку отправки.
    public private(set) var queue: [MeetingJob] = [] { didSet { refreshCancellable() } }
    /// Упавшие встречи этой сессии: задание целиком (с пометками) — для повтора.
    public private(set) var failedJobs: [String: MeetingJob] = [:]
    /// Встречи, чья отмена отправлена движку и ждёт `error cancelled` (ARCH-4).
    public private(set) var cancelling: Set<String> = [] { didSet { refreshCancellable() } }

    private let engine: () -> MeetingPipelineEngine
    /// Строка встречи в интерфейсе.
    public var update: (_ meeting: String, _ change: Change) -> Void = { _, _ in }
    /// Встречи, у которых показывать «Отменить расшифровку» (`MeetingCancel.cancellable`).
    public var cancellableChanged: (Set<String>) -> Void = { _ in }
    /// Расшифровка готова — вызывается после `update(.done)`.
    public var transcriptDone: (_ meeting: String, _ folder: URL) -> Void = { _, _ in }
    /// Сообщение, если движок окончательно не запустился (статус «ошибка»); nil — жив или поднимается.
    public var engineFailure: () -> String? = { nil }
    /// Журнал событий очереди (без содержимого встреч).
    public var log: (String) -> Void = { _ in }
    /// Часы для патча манифеста отменённой встречи.
    public var now: () -> Date = { Date() }

    public init(engine: @escaping () -> MeetingPipelineEngine) {
        self.engine = engine
    }

    public var isEmpty: Bool { queue.isEmpty }
    public var queuedMeetings: [String] { queue.map(\.meeting) }
    public func contains(_ meeting: String) -> Bool { queue.contains { $0.meeting == meeting } }

    // MARK: постановка в очередь

    /// Только что записанная встреча.
    public func enqueueRecorded(meeting: String, mic: URL, system: URL, outDir: URL, language: String,
                                marks: [MeetingMarkPayload], title: String?, attendees: [String]) {
        update(meeting, .processing(UIText.pick("В очереди", "Queued"), progress: nil, clearFailure: false))
        let process = engine().liveProcess
        let command = engine().meeting(mic: mic, system: system, outDir: outDir, language: language, speakers: nil,
                                       marks: marks, title: title, attendees: attendees, diarize: true)
        queue.append(MeetingJob(command: command, meeting: meeting, mic: mic, system: system, outDir: outDir,
                                language: language, marks: marks, title: title, attendees: attendees,
                                attempts: MeetingRetryPolicy.initialAttempts(engineLive: process != nil), process: process))
        // Движок окончательно не запустился — команда никуда не ушла, не держим «В очереди» вечно.
        failIfEngineDown()
    }

    /// Брошенная встреча (M12): приложение упало посреди записи или до конца расшифровки — в очередь заново.
    /// `recordingID` — встреча, которая пишется сейчас: её не трогаем.
    /// `imported` — готовая запись с диска (`MeetingImport`): первая расшифровка, а не дорасшифровка.
    public func recover(folder: URL, title: String?, language: String, recordingID: String?, imported: Bool = false) {
        let id = folder.lastPathComponent
        guard !contains(id), recordingID != id else { return }
        let mic = folder.appendingPathComponent("mic.wav")
        let system = folder.appendingPathComponent("system.wav")
        let marks = MeetingMarksFile.load(from: folder)  // пометки брошенной записи — с диска
        let process = engine().liveProcess
        let command = engine().meeting(mic: mic, system: system, outDir: folder, language: language, speakers: nil,
                                       marks: marks, title: title, attendees: [], diarize: true)
        queue.append(MeetingJob(command: command, meeting: id, mic: mic, system: system, outDir: folder,
                                language: language, marks: marks, title: title, attendees: [],
                                attempts: MeetingRetryPolicy.initialAttempts(engineLive: process != nil), process: process))
        let label = imported ? UIText.pick("В очереди", "Queued") : UIText.pick("Дорасшифровка", "Resuming")
        update(id, .processing(label, progress: nil, clearFailure: false))
        if imported { failIfEngineDown() }
    }

    /// Повтор упавшей расшифровки («Повторить расшифровку») или без голосов после нехватки памяти (R3a).
    /// Пометки и название — из упавшего задания этой сессии; после перезапуска пометки — из `marks.json`,
    /// название — `title` строки.
    public func retry(_ id: String, folder: URL, title: String?, language: String, diarize: Bool) {
        guard !contains(id) else { return }
        let failed = failedJobs.removeValue(forKey: id)
        let mic = failed?.mic ?? folder.appendingPathComponent("mic.wav")
        let system = failed?.system ?? folder.appendingPathComponent("system.wav")
        let language = failed?.language ?? language
        let marks = failed?.marks ?? MeetingMarksFile.load(from: folder)
        let title = failed?.title ?? title
        let attendees = failed?.attendees ?? []
        let process = engine().liveProcess
        let command = engine().meeting(mic: mic, system: system, outDir: folder, language: language, speakers: nil,
                                       marks: marks, title: title, attendees: attendees, diarize: diarize)
        queue.append(MeetingJob(command: command, meeting: id, mic: mic, system: system, outDir: folder,
                                language: language, marks: marks, title: title, attendees: attendees,
                                attempts: MeetingRetryPolicy.initialAttempts(engineLive: process != nil), diarize: diarize,
                                process: process))
        let label = diarize ? UIText.pick("В очереди", "Queued")
                            : UIText.pick("В очереди, без разделения по голосам", "Queued, without splitting by voice")
        update(id, .processing(label, progress: nil, clearFailure: true))
        failIfEngineDown()
    }

    private func failIfEngineDown() {
        if let message = engineFailure(), engine().liveProcess == nil { failAll(message) }
    }

    // MARK: движок

    /// Перезапуск затеяли мы, а не встреча в очереди: её повтор после падения остаётся при ней.
    public func engineRestartPlanned() {
        for index in queue.indices {
            queue[index].attempts = MeetingRetryPolicy.afterPlannedRestart(attempts: queue[index].attempts)
        }
    }

    /// Движок упал посреди расшифровки: процесс новый, его очередь встреч пуста — шлём заново.
    /// Один повтор: встреча, которая сама роняет движок, не должна гонять его по кругу.
    /// Задание, отданное, пока процесса не было, уходит здесь впервые и повтора не тратит (S7).
    /// Задание, уже отданное этому процессу (поставлено между его запуском и доставкой `.running` на главный
    /// поток), второй раз не шлём: иначе движок расшифровал бы встречу дважды и потратил бы её повтор.
    public func engineRunning() {
        guard !queue.isEmpty else { return }
        let current = engine().liveProcess
        var kept: [MeetingJob] = []
        for var job in queue {
            if let current, job.process == current {
                kept.append(job)
                continue
            }
            // Отмена ждала ответа, а процесс сменился: новый о задании не знает — снимаем сами, не шлём заново.
            if cancelling.contains(job.meeting) {
                dropCancelled(job)
                continue
            }
            guard MeetingRetryPolicy.mayResend(attempts: job.attempts) else {
                update(job.meeting, .failed(UIText.pick("Расшифровка прервалась из-за сбоя", "Transcription stopped after a crash"),
                                            code: nil))
                continue
            }
            job.attempts += 1
            job.process = current
            job.command = engine().meeting(mic: job.mic, system: job.system, outDir: job.outDir,
                                           language: job.language, speakers: nil, marks: job.marks,
                                           title: job.title, attendees: job.attendees, diarize: job.diarize)
            kept.append(job)
        }
        queue = kept
    }

    /// Движок не поднимется: все ждущие встречи — в сбой с этим сообщением.
    public func failAll(_ message: String) {
        for job in queue { update(job.meeting, .failed(message, code: nil)) }
        queue.removeAll()
    }

    // MARK: события движка

    /// `progress` расшифровки — первой встрече очереди. Доля только у задачи `meeting` с известным итогом.
    public func progress(task: String, stage: String, done: Int, total: Int, detail: String) {
        guard let first = queue.first else { return }
        let share = task == "meeting" && total > 0 ? min(max(Double(done) / Double(total), 0), 1) : nil
        update(first.meeting, .progress(phase: stage, model: detail, share: share))
    }

    /// `meeting_done`: по id команды — задание, снятое отменой, пока движок его дорасшифровывал, чужой итог
    /// не забирает. false — задания уже нет в очереди.
    @discardableResult
    public func meetingDone(_ done: MeetingDone) -> Bool {
        guard let index = MeetingCancel.jobIndex(commands: queue.map(\.command), eventID: done.id) else {
            log("meeting_done for a job no longer queued")
            return false
        }
        let item = queue.remove(at: index)
        let summary = MeetingFolder.summary(item.outDir)
        update(item.meeting, .done(transcript: URL(fileURLWithPath: done.transcriptMd),
                                   speakers: summary?.speakerCount ?? done.speakers,
                                   diarizationUnavailable: summary?.diarizationUnavailable == true,
                                   diarizationFailed: summary?.diarizationFailed == true))
        transcriptDone(item.meeting, item.outDir)
        return true
    }

    /// `error` с id команды встречи. false — ошибка не про задание очереди: её журналирует хозяин.
    @discardableResult
    public func engineError(id: Int?, code: String, message: String) -> Bool {
        guard let id, let index = queue.firstIndex(where: { $0.command == id }) else { return false }
        let item = queue.remove(at: index)
        // Пометки и название упавшего задания нужны повтору («Повторить расшифровку», «без голосов»).
        failedJobs[item.meeting] = item
        update(item.meeting, .failed(EngineErrorText.short(code: code, message: message), code: code))
        return true
    }

    // MARK: отмена (ARCH-4)

    /// Отмена расшифровки. Движок знает задание — ждём его `error` с кодом `cancelled`; не знает — снимаем сами.
    public func cancel(_ id: String) {
        guard let job = queue.first(where: { $0.meeting == id }), !cancelling.contains(id) else { return }
        cancelling.insert(id)
        update(id, .processing(MeetingCancel.cancellingLabel, progress: nil, clearFailure: false))
        let command = job.command
        Task { [weak self] in
            guard let self else { return }
            let reply = try? await self.engine().meetingCancel(outDir: job.outDir)
            self.cancelReplied(id, command: command, reply: reply)
        }
    }

    /// Ответ движка на `meeting_cancel` (nil — ответа нет). `command` — id команды задания, которое отменяли:
    /// задание той же встречи, отправленное заново (повтор), чужой ответ не снимает.
    public func cancelReplied(_ id: String, command: Int, reply: String?) {
        guard MeetingCancel.outcome(reply: reply) == .dropLocally,
              let index = queue.firstIndex(where: { $0.meeting == id && $0.command == command }) else { return }
        dropCancelled(queue.remove(at: index))
    }

    /// Снять задание как отменённое без ответа движка.
    private func dropCancelled(_ item: MeetingJob) {
        failedJobs[item.meeting] = item
        // Как движок: «отменена» в манифесте, чтобы восстановление не вернуло встречу в очередь.
        MeetingFolder.update(item.outDir, MeetingCancel.manifestPatch(now: now()))
        update(item.meeting, .failed(EngineErrorText.short(code: MeetingCancel.code, message: ""), code: MeetingCancel.code))
    }

    private func refreshCancellable() {
        let queued = queue.map(\.meeting)
        // Задание ушло из очереди (готово, ошибка, отмена) — его отмена больше не «идёт».
        if !cancelling.isSubset(of: Set(queued)) { cancelling.formIntersection(queued) }
        cancellableChanged(MeetingCancel.cancellable(queued: queued, cancelling: cancelling))
    }
}
