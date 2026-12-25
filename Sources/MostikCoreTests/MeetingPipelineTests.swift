import Foundation
import MostikCore

/// ARCH-6: очередь расшифровки встреч вынесена из `AppController` в MostikCore — здесь её поведение
/// на поддельном движке: постановка, сопоставление `meeting_done` по id команды, отмена, повтор после
/// перезапуска движка, восстановление брошенных встреч, разбор списка и `transcript.json`.
private final class FakeMeetingEngine: MeetingPipelineEngine {
    struct Sent: Equatable {
        var command: Int
        var outDir: URL
        var title: String?
        var attendees: [String]
        var marks: [MeetingMarkPayload]
        var diarize: Bool
        var language: String
    }

    /// Номер живого процесса; `isRunning = true` и `relaunch()` — новый процесс с новым номером.
    var liveProcess: Int? = 1
    private var launches = 1
    var isRunning: Bool {
        get { liveProcess != nil }
        set { if newValue { relaunch() } else { liveProcess = nil } }
    }
    func relaunch() { launches += 1; liveProcess = launches }
    var sent: [Sent] = []
    private var next = 100
    // `meetingCancel` идёт вне главного потока (async без изоляции): общие с ним поля — под замком.
    private let lock = NSLock()
    private var cancelled: [URL] = []
    private var reply: String? = "none"
    var cancels: [URL] { lock.lock(); defer { lock.unlock() }; return cancelled }
    var cancelReply: String? {
        get { lock.lock(); defer { lock.unlock() }; return reply }
        set { lock.lock(); reply = newValue; lock.unlock() }
    }

    func meeting(mic: URL, system: URL, outDir: URL, language: String, speakers: Int?,
                             marks: [MeetingMarkPayload], title: String?, attendees: [String], diarize: Bool) -> Int {
        next += 1
        sent.append(Sent(command: next, outDir: outDir, title: title, attendees: attendees, marks: marks,
                         diarize: diarize, language: language))
        return next
    }

    func meetingCancel(outDir: URL) async throws -> String? {
        lock.withLock {
            cancelled.append(outDir)
            return reply
        }
    }
}

/// Строка встречи, как её видит интерфейс: только поля, которые трогает очередь. Смысл изменений —
/// настоящий `MeetingPipeline.Change.apply`, тот же, что у `AppModel.MeetingItem`.
private struct Row: Equatable, MeetingPipelineRow {
    var state = ""
    var progress: Double?
    var failureCode: String?
    var speakers = 0
    var transcriptPath: URL?
    var diarizationUnavailable = false
    var diarizationFailed = false

    mutating func setProcessing(_ label: String) { state = "processing:" + label }
    mutating func setFailed(_ message: String) { state = "failed:" + message }
    mutating func setDone() { state = "done" }
}

@MainActor
private final class PipelineHarness {
    let engine = FakeMeetingEngine()
    let pipeline: MeetingPipeline
    var rows: [String: Row] = [:]
    var changes: [(String, MeetingPipeline.Change)] = []
    var cancellable: Set<String> = []
    var finished: [(String, URL)] = []
    var logged: [String] = []
    var failure: String?

    init() {
        let engine = self.engine
        pipeline = MeetingPipeline(engine: { engine })
        pipeline.update = { [unowned self] id, change in
            self.changes.append((id, change))
            var row = self.rows[id] ?? Row()
            change.apply(to: &row) { phase, model in "\(phase)/\(model)" }
            self.rows[id] = row
        }
        pipeline.cancellableChanged = { [unowned self] in self.cancellable = $0 }
        pipeline.transcriptDone = { [unowned self] in self.finished.append(($0, $1)) }
        pipeline.log = { [unowned self] in self.logged.append($0) }
        pipeline.engineFailure = { [unowned self] in self.failure }
    }
}

/// `meeting_done` как его присылает движок (у структуры нет публичного init).
private func meetingDone(_ md: String, speakers: Int, id: Int?) -> MeetingDone {
    var fields: [String: Any] = ["transcript_md": md, "transcript_json": "", "speakers": speakers, "seconds": 1]
    if let id { fields["id"] = id }
    return try! JSONDecoder().decode(MeetingDone.self, from: JSONSerialization.data(withJSONObject: fields))
}

@MainActor
private func spin(until done: () -> Bool, timeout: TimeInterval = 2) {
    let deadline = Date().addingTimeInterval(timeout)
    while !done() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
}

@MainActor
func runMeetingPipelineTests() {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("mostik-pipeline-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    func folder(_ name: String) -> URL {
        let url = root.appendingPathComponent(name)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    let a = folder("2026-12-01-100000"), b = folder("2026-12-01-110000"), c = folder("2026-12-01-120000")
    func record(_ h: PipelineHarness, _ dir: URL, title: String? = nil, attendees: [String] = []) {
        h.pipeline.enqueueRecorded(meeting: dir.lastPathComponent, mic: dir.appendingPathComponent("mic.wav"),
                                   system: dir.appendingPathComponent("system.wav"), outDir: dir, language: "ru",
                                   marks: [MeetingMarkPayload(at: 5, text: "важно")], title: title, attendees: attendees)
    }

    // MARK: постановка в очередь
    do {
        let h = PipelineHarness()
        record(h, a, title: "Синк", attendees: ["Иван"])
        equal(h.engine.sent.count, 1, "команда meeting ушла движку")
        equal(h.engine.sent.first?.title, "Синк", "название из календаря")
        equal(h.engine.sent.first?.attendees, ["Иван"], "участники")
        equal(h.engine.sent.first?.diarize, true, "записанная встреча — с голосами")
        equal(h.pipeline.queue.first?.attempts, 1, "живому движку — первая попытка")
        equal(h.rows[a.lastPathComponent]?.state, "processing:В очереди", "строка «В очереди»")
        equal(h.cancellable, [a.lastPathComponent], "встречу в очереди можно отменить")
        check(!h.pipeline.isEmpty && h.pipeline.contains(a.lastPathComponent), "очередь не пуста")

        // Движок ещё не поднялся: попытка не тратится, задание ждёт запуска.
        h.engine.isRunning = false
        record(h, b)
        equal(h.pipeline.queue.last?.attempts, 0, "без процесса — попытка не тратится")
        equal(h.pipeline.queuedMeetings, [a.lastPathComponent, b.lastPathComponent], "порядок отправки")

        // Движок окончательно не запустился: вся очередь в сбой, «В очереди» не висит вечно.
        h.failure = "движок не запустился"
        record(h, c)
        check(h.pipeline.isEmpty, "очередь снята целиком")
        equal(h.rows[c.lastPathComponent]?.state, "failed:движок не запустился", "сообщение статуса")
        equal(h.rows[a.lastPathComponent]?.state, "failed:движок не запустился", "и у встреч, ждавших раньше")
        check(h.cancellable.isEmpty, "отменять больше нечего")
    }

    // MARK: meeting_done и error — по id команды
    do {
        let h = PipelineHarness()
        record(h, a); record(h, b)
        let second = h.pipeline.queue[1].command
        // Итог второй встречи пришёл раньше — первой он не достаётся.
        check(h.pipeline.meetingDone(meetingDone(b.appendingPathComponent("transcript.md").path, speakers: 3, id: second)),
              "итог сопоставлен")
        equal(h.pipeline.queuedMeetings, [a.lastPathComponent], "снято только второе задание")
        equal(h.rows[b.lastPathComponent], Row(state: "done", speakers: 3,
                                               transcriptPath: b.appendingPathComponent("transcript.md")),
              "готово, говорящие из события без манифеста")
        equal(h.finished.map(\.0), [b.lastPathComponent], "хозяину сообщено о готовой расшифровке")
        equal(h.finished.first?.1, b, "с папкой встречи")
        // Итог для задания, которого нет (снято отменой), — пропускается.
        check(!h.pipeline.meetingDone(meetingDone("/x", speakers: 1, id: 9999)),
              "чужой итог не забирается")
        equal(h.pipeline.queuedMeetings, [a.lastPathComponent], "очередь не тронута")
        check(h.logged.contains("meeting_done for a job no longer queued"), "и это видно в журнале")
        // Старый движок без id — первое задание.
        record(h, c)
        check(h.pipeline.meetingDone(meetingDone("/t.md", speakers: 2, id: nil)),
              "без id — первое задание")
        equal(h.pipeline.queuedMeetings, [c.lastPathComponent], "снята первая встреча")

        // error по id команды — сбой встречи с кодом и упавшее задание для повтора.
        let command = h.pipeline.queue[0].command
        check(!h.pipeline.engineError(id: 12345, code: "internal", message: "x"), "чужая ошибка не про очередь")
        check(!h.pipeline.engineError(id: nil, code: "internal", message: "x"), "ошибка без id — тоже")
        check(h.pipeline.engineError(id: command, code: EngineErrorText.diarizationMemory, message: "oom"), "ошибка встречи")
        check(h.pipeline.isEmpty, "задание снято")
        equal(h.rows[c.lastPathComponent]?.failureCode, EngineErrorText.diarizationMemory, "код сбоя у строки")
        equal(h.rows[c.lastPathComponent]?.state, "failed:Не хватило памяти для модели голосов", "короткая причина")
        check(h.pipeline.failedJobs[c.lastPathComponent] != nil, "задание сохранено для повтора")
    }

    // MARK: повтор упавшей встречи
    do {
        let h = PipelineHarness()
        record(h, a, title: "Синк", attendees: ["Иван"])
        _ = h.pipeline.engineError(id: h.pipeline.queue[0].command, code: EngineErrorText.diarizationMemory, message: "")
        h.pipeline.retry(a.lastPathComponent, folder: a, title: "Другое", language: "en", diarize: false)
        let sent = h.engine.sent.last
        equal(sent?.title, "Синк", "название из упавшего задания, не из строки")
        equal(sent?.attendees, ["Иван"], "участники тоже")
        equal(sent?.marks.map(\.text), ["важно"], "и пометки")
        equal(sent?.language, "ru", "язык задания, а не текущих настроек")
        equal(sent?.diarize, false, "без голосов после нехватки памяти")
        equal(h.rows[a.lastPathComponent]?.state, "processing:В очереди, без разделения по голосам", "подпись повтора")
        equal(h.rows[a.lastPathComponent]?.failureCode, nil, "код прошлого сбоя снят")
        check(h.pipeline.failedJobs.isEmpty, "упавшее задание израсходовано")
        let count = h.engine.sent.count
        h.pipeline.retry(a.lastPathComponent, folder: a, title: nil, language: "ru", diarize: true)
        equal(h.engine.sent.count, count, "встречу в очереди второй раз не ставим")

        // После перезапуска приложения упавшего задания нет: пометки — из marks.json, название — из строки.
        MeetingMarksFile.save([MeetingMarkPayload(at: 1, text: "с диска")], in: b)
        h.pipeline.retry(b.lastPathComponent, folder: b, title: "Строка", language: "en", diarize: true)
        equal(h.engine.sent.last?.marks.map(\.text), ["с диска"], "пометки с диска")
        equal(h.engine.sent.last?.title, "Строка", "название строки")
        equal(h.engine.sent.last?.language, "en", "язык настроек")
        equal(h.rows[b.lastPathComponent]?.state, "processing:В очереди", "обычная подпись")
    }

    // MARK: повтор после перезапуска движка
    do {
        let h = PipelineHarness()
        record(h, a)
        h.engine.isRunning = false
        record(h, b)  // ушло, пока процесса не было: attempts 0
        h.pipeline.retry(c.lastPathComponent, folder: c, title: nil, language: "ru", diarize: false)
        let before = h.pipeline.queue.map(\.command)
        h.engine.isRunning = true
        h.pipeline.engineRunning()  // процесс поднялся после падения
        equal(h.pipeline.queue.map(\.attempts), [2, 1, 1], "первое — второй заход, остальные — первый")
        check(Set(h.pipeline.queue.map(\.command)).isDisjoint(with: before), "у заданий новые id команд")
        equal(h.engine.sent.suffix(3).map(\.diarize), [true, true, false], "повтор помнит «без голосов»")
        // Повторное падение: встреча, которая сама роняет движок, по кругу не ходит.
        h.engine.relaunch()
        h.pipeline.engineRunning()
        equal(h.pipeline.queuedMeetings, [b.lastPathComponent, c.lastPathComponent], "первая снята")
        equal(h.rows[a.lastPathComponent]?.state, "failed:Расшифровка прервалась из-за сбоя", "с понятной причиной")
        // Перезапуск затеяли мы (Настройки, «Проверка»): попытка возвращается.
        h.pipeline.engineRestartPlanned()
        equal(h.pipeline.queue.map(\.attempts), [1, 1], "плановый перезапуск не тратит попытку")
        h.engine.relaunch()
        h.pipeline.engineRunning()
        equal(h.pipeline.queuedMeetings.count, 2, "обе ушли заново")
        // Задание отдано новому процессу между его запуском и доставкой `.running` на главный поток:
        // этому процессу второй раз не шлём и повтор после падения не тратим.
        let race = PipelineHarness()
        race.engine.isRunning = false
        record(race, a)                 // процесса нет — задание ждёт запуска
        race.engine.relaunch()          // процесс поднялся, `.running` ещё в пути
        record(race, b)                 // ушло живому процессу сразу
        let raced = race.pipeline.queue[1].command
        race.pipeline.engineRunning()   // `.running` дошёл
        equal(race.engine.sent.map(\.outDir), [a, b, a], "заново ушла только ждавшая встреча")
        equal(race.pipeline.queue.map(\.attempts), [1, 1], "у отданной живому процессу повтор цел")
        equal(race.pipeline.queue[1].command, raced, "id команды прежний: её meeting_done сопоставится")
        // Тот процесс упал, поднялся следующий — теперь обе уходят заново, каждая со вторым заходом.
        race.engine.relaunch()
        race.pipeline.engineRunning()
        equal(race.engine.sent.count, 5, "новому процессу — обе")
        equal(race.pipeline.queue.map(\.attempts), [2, 2], "второй заход у обеих")

        // Пустая очередь — ничего не шлём.
        let empty = PipelineHarness()
        empty.pipeline.engineRunning()
        check(empty.engine.sent.isEmpty, "пустая очередь — без команд")
    }

    // MARK: отмена (ARCH-4)
    do {
        let h = PipelineHarness()
        record(h, a); record(h, b)
        // Движок знает задание — ждём его error cancelled.
        h.engine.cancelReply = "running"
        h.pipeline.cancel(a.lastPathComponent)
        equal(h.rows[a.lastPathComponent]?.state, "processing:" + MeetingCancel.cancellingLabel, "подпись «Отменяю…»")
        equal(h.cancellable, [b.lastPathComponent], "кнопка отмены у отменяемой пропала")
        h.pipeline.cancel(a.lastPathComponent)
        // Второе нажатие отбрасывается до запроса: подпись «Отменяю…» выставлена один раз.
        equal(h.changes.filter { $0.0 == a.lastPathComponent
                                 && $0.1 == .processing(MeetingCancel.cancellingLabel, progress: nil, clearFailure: false) }.count,
              1, "повторное нажатие не запускает вторую отмену")
        spin { !h.engine.cancels.isEmpty }
        equal(h.engine.cancels.count, 1, "движку ушла одна отмена")
        equal(h.pipeline.queuedMeetings.count, 2, "задание ждёт ответа движка")
        check(h.pipeline.engineError(id: h.pipeline.queue[0].command, code: MeetingCancel.code, message: ""), "error cancelled")
        equal(h.rows[a.lastPathComponent]?.state, "failed:Расшифровка отменена", "встреча отменена")
        check(h.pipeline.cancelling.isEmpty, "отмена больше не идёт")
        equal(h.cancellable, [b.lastPathComponent], "остальные можно отменять")

        // Движок о встрече не знает (перезапустился) — снимаем сами и пишем манифест, как движок.
        h.engine.cancelReply = "none"
        h.pipeline.cancel(b.lastPathComponent)
        spin { h.pipeline.isEmpty }
        check(h.pipeline.isEmpty, "задание снято у себя")
        equal(h.rows[b.lastPathComponent]?.failureCode, MeetingCancel.code, "код «отменена»")
        let summary = MeetingFolder.summary(b)
        equal(summary?.transcript, MeetingCancel.status, "манифест: расшифровка cancelled (решение 6)")
        check(summary?.cancelled == true, "свой статус, а не сбой")
        equal(MeetingRecovery.decide(summary: summary, hasAudio: true, hasTranscript: false, isRecordingNow: false), .none,
              "восстановление не вернёт отменённую встречу")
        check(h.pipeline.failedJobs[b.lastPathComponent] != nil, "повтор после отмены возможен")
        // Отмена встречи вне очереди — ничего.
        h.pipeline.cancel("нет-такой")
        check(h.pipeline.cancelling.isEmpty, "чужая отмена не запускается")
    }

    // MARK: поздний ответ на отмену
    do {
        // Ответ «none» пришёл, а задание уже ушло (meeting_done раньше ответа) — готовую расшифровку не трогаем.
        let h = PipelineHarness()
        record(h, a)
        let command = h.pipeline.queue[0].command
        h.pipeline.meetingDone(meetingDone(a.appendingPathComponent("transcript.md").path, speakers: 2, id: command))
        let updates = h.changes.count
        h.pipeline.cancelReplied(a.lastPathComponent, command: command, reply: "none")
        h.pipeline.cancelReplied(a.lastPathComponent, command: command, reply: nil)
        equal(h.rows[a.lastPathComponent]?.state, "done", "строка осталась «готово»")
        equal(h.changes.count, updates, "строку не трогали")
        check(MeetingFolder.summary(a)?.transcript != "failed", "манифест не помечен отменённым")
        check(h.pipeline.failedJobs.isEmpty, "в упавшие не попала")
    }
    do {
        // Задание той же встречи отправлено заново (повтор): ответ на отмену старого его не снимает.
        let h = PipelineHarness()
        record(h, b)
        let old = h.pipeline.queue[0].command
        _ = h.pipeline.engineError(id: old, code: "internal", message: "")
        h.pipeline.retry(b.lastPathComponent, folder: b, title: nil, language: "ru", diarize: true)
        h.pipeline.cancelReplied(b.lastPathComponent, command: old, reply: nil)
        equal(h.pipeline.queuedMeetings, [b.lastPathComponent], "новое задание в очереди")
        equal(h.rows[b.lastPathComponent]?.state, "processing:В очереди", "строка не «отменена»")
        h.pipeline.cancelReplied(b.lastPathComponent, command: h.pipeline.queue[0].command, reply: "none")
        check(h.pipeline.isEmpty, "ответ на отмену своего задания снимает его")
    }
    do {
        // Движок упал, пока отмена ждала ответа: новый процесс о задании не знает. Отменяемую встречу
        // не шлём заново (иначе ответ «none» снял бы живое задание, а движок дорасшифровал бы зря).
        let h = PipelineHarness()
        let x = folder("2026-12-01-130000"), y = folder("2026-12-01-140000")
        record(h, x); record(h, y)
        h.engine.cancelReply = "running"
        h.pipeline.cancel(x.lastPathComponent)
        spin { !h.engine.cancels.isEmpty }
        let sent = h.engine.sent.count
        h.engine.relaunch()
        h.pipeline.engineRunning()
        equal(h.engine.sent.count, sent + 1, "заново ушла только неотменяемая встреча")
        equal(h.engine.sent.last?.outDir, y, "это вторая встреча")
        equal(h.pipeline.queuedMeetings, [y.lastPathComponent], "отменяемая снята")
        equal(h.rows[x.lastPathComponent]?.failureCode, MeetingCancel.code, "строка «отменена»")
        equal(MeetingFolder.summary(x)?.transcript, MeetingCancel.status, "манифест: cancelled")
        check(h.pipeline.cancelling.isEmpty, "отмена больше не идёт")
        equal(h.cancellable, [y.lastPathComponent], "кнопка отмены — у оставшейся")
    }

    // MARK: восстановление брошенных встреч (M12)
    do {
        let h = PipelineHarness()
        MeetingMarksFile.save([MeetingMarkPayload(at: 3, text: "брошено")], in: c)
        h.pipeline.recover(folder: c, title: "Из манифеста", language: "ru", recordingID: nil)
        equal(h.engine.sent.last?.marks.map(\.text), ["брошено"], "пометки брошенной записи — с диска")
        equal(h.engine.sent.last?.attendees, [], "участников у брошенной нет")
        equal(h.rows[c.lastPathComponent]?.state, "processing:Дорасшифровка", "подпись «Дорасшифровка»")
        h.pipeline.recover(folder: c, title: nil, language: "ru", recordingID: nil)
        equal(h.engine.sent.count, 1, "уже в очереди — второй раз не ставим")
        h.pipeline.recover(folder: a, title: nil, language: "ru", recordingID: a.lastPathComponent)
        equal(h.engine.sent.count, 1, "идущую запись не трогаем")
    }
    do {
        let h = PipelineHarness()
        h.pipeline.recover(folder: c, title: "Запись", language: "ru", recordingID: nil, imported: true)
        equal(h.rows[c.lastPathComponent]?.state, "processing:В очереди", "импорт — «В очереди», а не «Дорасшифровка»")
    }

    // MARK: ход расшифровки
    do {
        let h = PipelineHarness()
        h.pipeline.progress(task: "meeting", stage: "transcribe", done: 1, total: 2, detail: "Whisper")
        check(h.changes.isEmpty, "пустая очередь — прогресс некому")
        record(h, a); record(h, b)
        h.pipeline.progress(task: "meeting", stage: "transcribe", done: 1, total: 4, detail: "Whisper")
        equal(h.rows[a.lastPathComponent], Row(state: "processing:transcribe/Whisper", progress: 0.25), "доля первой встрече")
        h.pipeline.progress(task: "meeting", stage: "merge", done: 9, total: 4, detail: "")
        equal(h.rows[a.lastPathComponent]?.progress, 1, "доля не больше 1")
        h.pipeline.progress(task: "diarize", stage: "voices", done: 1, total: 4, detail: "")
        equal(h.rows[a.lastPathComponent]?.progress, nil, "у других задач доля неизвестна")
        h.pipeline.progress(task: "meeting", stage: "load", done: 0, total: 0, detail: "")
        equal(h.rows[a.lastPathComponent]?.progress, nil, "итог неизвестен — доли нет")
        equal(h.rows[b.lastPathComponent]?.state, "processing:В очереди", "вторая ждёт")
    }

    runMeetingLibraryScanTests()
}

func runMeetingLibraryScanTests() {
    // transcript.json: реплики в turns, пометки — перед первой репликой не раньше пометки.
    let json = #"{"turns": [{"speaker": "Я", "start": 0, "text": "Привет"}, {"speaker": "Иван", "start": 10.5, "text": "Да"},"#
        + #" {"speaker": "Я", "start": 20, "end": 21}], "marks": [{"at": 5, "text": "решение"}, {"at": 99, "text": "в конце"},"#
        + #" {"at": 1, "text": ""}]}"#
    let lines = MeetingTranscriptFile.lines(data: Data(json.utf8))
    equal(lines.map(\.speaker), ["Я", MeetingTranscriptFile.markSpeaker, "Иван", MeetingTranscriptFile.markSpeaker],
          "реплика без текста пропущена, пометки на местах, пустая пометка отброшена")
    equal(lines[1], MeetingTranscriptFile.Line(speaker: "📌", start: 5, text: "решение"), "пометка со временем")
    equal(lines[2].start, 10.5, "время реплики")
    equal(MeetingTranscriptFile.lines(data: Data(#"{"segments": [{"text": "старое", "start": 1}]}"#.utf8)).map(\.text),
          ["старое"], "старый формат segments")
    equal(MeetingTranscriptFile.lines(data: Data(#"[{"speaker": "A", "text": "массив"}]"#.utf8)).map(\.speaker), ["A"],
          "массив без обёртки")
    check(MeetingTranscriptFile.lines(data: Data("не json".utf8)).isEmpty, "битый файл — пусто")
    check(MeetingTranscriptFile.lines(json: URL(fileURLWithPath: "/nonexistent/transcript.json")).isEmpty, "нет файла — пусто")

    // Список встреч с диска.
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("mostik-scan-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    let done = root.appendingPathComponent("2026-12-02-093000")
    let memory = root.appendingPathComponent("2026-12-02-110000")
    for dir in [done, memory] { try? fm.createDirectory(at: dir, withIntermediateDirectories: true) }
    try? fm.createDirectory(at: root.appendingPathComponent(".hidden"), withIntermediateDirectories: true)
    try? Data().write(to: root.appendingPathComponent("stray.txt"))
    try? Data("# t".utf8).write(to: done.appendingPathComponent("transcript.md"))
    MeetingFolder.update(done, ["title": "Синк", "duration_seconds": 1800,
                                "transcript": ["status": "done", "code": EngineErrorText.diarizationUnavailable, "speaker_count": 4]])
    MeetingFolder.update(memory, ["duration_seconds": 600,
                                  "transcript": ["status": "failed", "code": EngineErrorText.diarizationMemory]])
    let entries = MeetingLibraryScan.scan(root: root) { $0.deletingLastPathComponent().lastPathComponent == memory.lastPathComponent ? 42 : nil }
        .sorted { $0.id < $1.id }
    equal(entries.map(\.id), [done.lastPathComponent, memory.lastPathComponent], "только папки, без скрытых")
    let first = entries[0], second = entries[1]
    check(first.done, "transcript.md — готово")
    equal(first.manifestTitle, "Синк", "название из манифеста")
    equal(first.speakers, 4, "говорящие из манифеста")
    equal(first.duration, 1800, "звука нет — длительность из манифеста")
    check(first.diarizationUnavailable && !first.diarizationFailed, "без разделения по голосам")
    equal(first.transcript.lastPathComponent, "transcript.md", "путь к расшифровке")
    equal(first.folder.lastPathComponent, done.lastPathComponent, "в папке встречи")
    var parts = DateComponents(); parts.year = 2026; parts.month = 12; parts.day = 2; parts.hour = 9; parts.minute = 30
    equal(first.startedAt, Calendar.current.date(from: parts), "начало — из имени папки")
    check(!second.done && second.memoryFailure, "сбой на модели голосов переживает перезапуск")
    equal(second.duration, 42, "длительность по заголовку WAV важнее манифеста")
    check(!second.diarizationUnavailable, "не готовая встреча — без отметок диаризации")
    check(MeetingLibraryScan.scan(root: root.appendingPathComponent("нет")) { _ in nil }.isEmpty, "нет каталога — пусто")
}
