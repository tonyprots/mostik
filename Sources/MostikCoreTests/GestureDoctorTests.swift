import Foundation
import MostikCore

/// Жесты клавиши (H1, H4), защёлка в машине, «Проверка» и правила повторов (R7), прогрев (R6).
func runGestureDoctorTests() {
    // H1: удержание при уже зажатом модификаторе — не диктовка.
    var g = HoldGesture()
    equal(g.handle(.holdDown(otherModifiers: true)), [], "⌘ + правый ⌥ — чужое сочетание")
    equal(g.handle(.modifierDown), [], "в чужом сочетании защёлки нет")
    equal(g.handle(.holdUp), [], "отпускание чужого сочетания ничего не значит")
    equal(g.phase, .up)

    // H1: ⌥+буква отменяет запись, начатую удержанием; отпускание потом молчит.
    equal(g.handle(.holdDown(otherModifiers: false)), [.begin])
    g.recordingStarted(true)
    equal(g.handle(.keyDown(space: false)), [.cancel], "⌥+буква")
    equal(g.handle(.keyDown(space: false)), [], "вторая буква — уже ничего")
    equal(g.handle(.holdUp), [])

    // Удержание пришлось на идущую запись (остановка без рук) — буквы её не отменяют.
    equal(g.handle(.holdDown(otherModifiers: false)), [.begin])
    g.recordingStarted(false)
    equal(g.handle(.keyDown(space: false)), [], "чужую запись буква не трогает")
    equal(g.handle(.modifierDown), [], "и защёлки на чужой записи нет")
    equal(g.handle(.holdUp), [.end])

    // H4: модификатор во время удержания — защёлка; отпускание не останавливает.
    g.handle(.holdDown(otherModifiers: false)); g.recordingStarted(true)
    equal(g.handle(.modifierDown), [.latch], "правый ⌥ + ⇧")
    equal(g.phase, .latched)
    equal(g.handle(.modifierDown), [], "второй модификатор — без повтора")
    equal(g.handle(.holdUp), [], "отпущено после защёлки")
    equal(g.phase, .up)

    // ⌥⇧+буква: защёлка была, но это набор символа — отмена.
    g.handle(.holdDown(otherModifiers: false)); g.recordingStarted(true)
    g.handle(.modifierDown)
    equal(g.handle(.keyDown(space: false)), [.cancel], "⌥⇧+буква")
    g.handle(.holdUp)

    // Защёлка выключена — модификатор ничего не делает, отпускание останавливает.
    var off = HoldGesture(latchEnabled: false)
    off.handle(.holdDown(otherModifiers: false)); off.recordingStarted(true)
    equal(off.handle(.modifierDown), [])
    equal(off.handle(.holdUp), [.end])

    // ⌥Space во время удержания: своё удержание отменяется, переключатель решает сам.
    g.handle(.holdDown(otherModifiers: false)); g.recordingStarted(true)
    equal(g.handle(.toggle), [.cancel])
    equal(g.handle(.holdUp), [])
    // Пробел без переключателя — обычная буква.
    g.handle(.holdDown(otherModifiers: false)); g.recordingStarted(true)
    equal(g.handle(.keyDown(space: true)), [], "пробел ловит Carbon")
    equal(g.handle(.escape(recording: true)), [.cancel], "Esc")
    equal(g.handle(.holdUp), [], "после Esc отпускание молчит")
    equal(g.handle(.escape(recording: false)), [], "Esc без записи")

    // ⌘+клик (2026-11-09): клик мышью отменяет запись, начатую удержанием; отпускание молчит.
    g.handle(.holdDown(otherModifiers: false)); g.recordingStarted(true)
    equal(g.handle(.mouseDown), [.cancel], "⌘+клик по вкладке")
    equal(g.handle(.mouseDown), [], "второй клик — уже ничего")
    equal(g.handle(.holdUp), [])
    // Защёлкнутую запись и чужую (остановка без рук) клик не трогает.
    g.handle(.holdDown(otherModifiers: false)); g.recordingStarted(true); g.handle(.modifierDown)
    equal(g.handle(.mouseDown), [], "клик при защёлке")
    g.handle(.holdUp)
    g.handle(.holdDown(otherModifiers: false)); g.recordingStarted(false)
    equal(g.handle(.mouseDown), [], "клик на чужой записи")
    equal(g.handle(.holdUp), [.end])
    equal(g.handle(.mouseDown), [], "клик без удержания")

    // Браузер без поля ввода (2026-11-09): удержание запись не начинает.
    let chrome = "com.google.Chrome"
    check(!BrowserHoldGuard.allowsStart(frontBundleID: chrome, field: FieldSnapshot(bundleID: chrome, role: "AXWebArea")),
          "веб-страница без поля")
    check(!BrowserHoldGuard.allowsStart(frontBundleID: chrome, field: FieldSnapshot(bundleID: chrome)), "фокус не прочитан")
    check(!BrowserHoldGuard.allowsStart(frontBundleID: chrome, field: FieldSnapshot(bundleID: chrome, role: "AXRadioButton")),
          "вкладка")
    check(BrowserHoldGuard.allowsStart(frontBundleID: chrome, field: FieldSnapshot(bundleID: chrome, role: "AXTextArea")),
          "поле ввода")
    check(BrowserHoldGuard.allowsStart(frontBundleID: chrome, field: FieldSnapshot(bundleID: chrome, role: "AXGroup",
                                                                                    valueSettable: true)), "contenteditable")
    check(BrowserHoldGuard.allowsStart(frontBundleID: chrome, field: nil), "без доступа AX — как раньше")
    check(BrowserHoldGuard.allowsStart(frontBundleID: "com.apple.Notes", field: FieldSnapshot(bundleID: "com.apple.Notes")),
          "не браузер — без изменений")
    var refusals = BrowserHoldGuard.Refusals()
    check(!refusals.refused(at: 10, quietFor: 60), "одно нажатие — молча")
    check(refusals.refused(at: 10.3, quietFor: 60), "двойное нажатие — объясняем")
    check(!refusals.refused(at: 12, quietFor: 60), "позже — снова одиночное")
    check(!refusals.refused(at: 12.4, quietFor: 0.2), "между нажатиями был клик: ⌘+клик дважды")

    // Быстрый выключатель причёсывания в меню (2026-11-09): выключить и вернуть тот же бэкенд.
    var polish = PolishSettings(backend: .claude, cloudConsent: true)
    check(polish.quickToggleAvailable)
    polish.setQuickEnabled(false)
    equal(polish.backend, .off); equal(polish.pausedBackend, .claude); equal(polish.quickBackend, .claude)
    check(polish.quickToggleAvailable, "выключенное из меню — включается из меню")
    check(polish.decide(bundleID: "com.apple.Notes", isAgent: false) == nil, "выключено — не причёсываем")
    let saved = try! JSONDecoder().decode(PolishSettings.self, from: JSONEncoder().encode(polish))
    equal(saved.pausedBackend, .claude, "переживает перезапуск")
    polish.setQuickEnabled(true)
    equal(polish.backend, .claude); equal(polish.pausedBackend, nil)
    check(!PolishSettings().quickToggleAvailable, "никогда не включали — в меню строки нет")
    var never = PolishSettings()
    never.setQuickEnabled(true)
    equal(never.backend, .off, "из меню облако без согласия не включается")

    // Машина: защёлка переводит запись в режим без рук, следующее нажатие останавливает.
    var m = DictationMachine(makeSessionID: { "L" })
    equal(m.minimumHold, 0.3, "H1: порог 0,3 с")
    m.handle(.holdBegan(at: 0))
    equal(m.handle(.latch), [])
    check(m.isHandsFree, "после защёлки — без рук")
    equal(m.handle(.holdEnded(at: 0.8)), [], "отпускание после защёлки")
    equal(m.state, .recording(session: "L", startedAt: 0, toggled: true))
    equal(m.handle(.holdBegan(at: 5)), [.stopRecording(session: "L")], "следующее нажатие останавливает")
    equal(m.handle(.latch), [], "защёлка вне записи ничего не делает")

    // Защёлка на втором нажатии двойного (D1) не ломает его: остаётся без рук.
    var d = DictationMachine(makeSessionID: { "D" })
    d.handle(.holdBegan(at: 0)); d.handle(.holdEnded(at: 0.1))
    d.handle(.holdBegan(at: 0.3))
    d.handle(.latch)
    equal(d.handle(.holdEnded(at: 2)), [], "второе нажатие с защёлкой")
    check(d.isHandsFree)
    equal(d.handle(.holdBegan(at: 4)), [.stopRecording(session: "D")])
    // Без двойного нажатия тап 0,28 с теперь отбрасывается (раньше порог был 0,25).
    var plain = DictationMachine(makeSessionID: { "P" })
    plain.doubleTapEnabled = false
    plain.handle(.holdBegan(at: 0))
    equal(plain.handle(.holdEnded(at: 0.28)), [.discardRecording(session: "P")], "тап короче 0,3 с")

    // R7: «Проверка».
    var f = DoctorFacts()
    f.microphone = .denied
    f.accessibility = true
    f.postEvents = false
    f.holdKey = "fn"
    f.fnUsage = 1
    f.engine = .failed("python не найден")
    f.missingModels = ["GigaAM v3"]
    f.freeBytes = 1_500_000_000
    f.llmBackend = "claude"
    f.llmAvailable = false
    f.loginItem = .init(wanted: true, state: .requiresApproval)
    let checks = Doctor.evaluate(f, russian: true)
    func check_(_ kind: DoctorCheck.Kind) -> DoctorCheck? { checks.first { $0.kind == kind } }
    equal(checks.count, DoctorCheck.Kind.allCases.count, "строка на каждую проверку")
    equal(check_(.microphone)?.fix, .openMicrophone, "отказ — в Настройки")
    equal(check_(.postEvents)?.fix, .relaunch, "доступ выдан на ходу — перезапуск")
    equal(check_(.hotkey)?.status, .warning, "fn переключает раскладку")
    equal(check_(.hotkey)?.fix, .openKeyboard)
    var blockedToggle = DoctorFacts()
    blockedToggle.toggleRegistrationError = -9878
    let shortcut = Doctor.evaluate(blockedToggle, russian: true).first { $0.kind == .hotkey }
    equal(shortcut?.status, .warning, "отказ регистрации ⌥Пробел виден и без известных перехватчиков")
    check(shortcut?.detail.contains("-9878") == true, "сохраняется код отказа системы")
    var attempt = RecordingAttempt(.hold)
    attempt.session = "new"
    attempt.receivedBuffer(for: "old")
    attempt.checkedWindow(for: "old", visible: true)
    check(!attempt.receivedAudio && attempt.windowVisible == nil, "признаки старой диктовки не относятся к новому жесту")
    attempt.receivedBuffer(for: "new")
    attempt.checkedWindow(for: "new", visible: true)
    check(attempt.receivedAudio && attempt.windowVisible == true, "видимость и первый буфер подтверждаются независимо")
    equal(check_(.engine)?.fix, .restartEngine)
    check(check_(.models)?.detail.contains("GigaAM v3") == true, "какой модели нет")
    equal(check_(.models)?.fix, .downloadModels, "кнопка «Скачать»")
    // Мало памяти и причёсывание на этом Mac — предупреждение со ссылкой в Настройки; хватает — всё в порядке.
    do {
        var m = DoctorFacts()
        m.llmBackend = "mlx"
        m.llmAvailable = true
        m.lowMemoryGB = 8
        let low = Doctor.evaluate(m, russian: true).first { $0.kind == .llm }
        equal(low?.status, .warning, "8 ГБ и локальная модель")
        equal(low?.fix, .openPolish)
        check(low?.detail.contains("8 ГБ") == true, "в подписи — сколько памяти")
        m.lowMemoryGB = nil
        equal(Doctor.evaluate(m, russian: true).first { $0.kind == .llm }?.status, .ok, "памяти хватает")
        m.lowMemoryGB = 8
        m.llmBackend = "claude"
        equal(Doctor.evaluate(m, russian: true).first { $0.kind == .llm }?.status, .ok, "облаку память Mac не мешает")
    }
    check(check_(.models)?.detail.contains("transcriber") == false, "без внутренних имён")
    equal(check_(.disk)?.status, .failed, "1,5 ГБ — мало")
    check(check_(.disk)?.detail.contains("1,5\u{00A0}ГБ") == true, "размер по-русски")
    equal(check_(.llm)?.status, .warning)
    equal(Doctor.worst(checks), .failed)

    var good = DoctorFacts()
    good.microphone = .authorized; good.accessibility = true; good.postEvents = true; good.systemAudio = true
    good.engine = .ready; good.missingModels = []; good.diarizationAvailable = true; good.freeBytes = 50_000_000_000
    good.fnUsage = 1  // fn занята, но клавиша записи — правый ⌥
    // Без «Записи экрана» — «не проверено» с кнопкой: она по желанию, но без неё нет имён Телемоста и рамки Zoom (VKS-5).
    let noScreen = Doctor.evaluate(good, russian: true).first { $0.kind == .screenCapture }
    equal(noScreen?.status, .unknown); equal(noScreen?.fix, .openScreenCapture)
    check(noScreen?.detail.contains("Телемоста") == true, "не «только для слайдов»")
    good.screenCapture = true
    let fine = Doctor.evaluate(good, russian: false)
    equal(Doctor.worst(fine), .ok, "всё в порядке")
    good.keyGrabbers = ["Punto Switcher"]
    good.freeBytes = 8_000_000_000
    let warned = Doctor.evaluate(good, russian: true)
    equal(Doctor.worst(warned), .warning, "Punto и 8 ГБ — предупреждения")
    good.microphone = .undetermined
    equal(Doctor.evaluate(good, russian: true).first { $0.kind == .microphone }?.fix, .requestMicrophone)

    // Разделение встреч по голосам (fluidaudiocli): строка в «Проверке» — есть или нет на этом Mac.
    var voices = DoctorFacts()
    func split(_ facts: DoctorFacts, _ ru: Bool = true) -> DoctorCheck? { Doctor.evaluate(facts, russian: ru).first { $0.kind == .diarization } }
    equal(split(voices)?.status, .unknown, "движок ещё не ответил")
    voices.diarizationAvailable = true
    equal(split(voices)?.status, .ok)
    voices.diarizationAvailable = false
    equal(split(voices)?.status, .warning, "встречи расшифровываются, но без голосов — не ошибка")
    check(split(voices)?.detail.contains("Собеседник 1") == true, "что будет со встречей")
    check(split(voices, false)?.detail.contains("one speaker") == true,
          "по-английски")
    equal(split(voices)?.fix, nil, "причина не в моделях — качать нечего")
    voices.diarizationDownloadBytes = 34_000_000
    equal(split(voices)?.fix, .downloadDiarization, "модели голосов — по кнопке")
    check(split(voices)?.detail.contains("34\u{00A0}МБ") == true, "размер в мегабайтах")

    // отказ в звуке системы виден в «Проверке».
    var silent = DoctorFacts()
    silent.systemAudioSilent = true
    let audio = Doctor.evaluate(silent, russian: true).first { $0.kind == .systemAudio }
    equal(audio?.status, .warning, "тишина системной дорожки при живом микрофоне — предупреждение")
    equal(audio?.fix, .openSystemAudio)
    check(MeetingAudioText.pane(russian: true, macOS15: true).contains("Запись экрана и системного звука"), "Sequoia: общая панель")
    check(MeetingAudioText.pane(russian: true, macOS15: false).contains("Запись звука системы"), "Sonoma: своя панель")
    check(MeetingAudioText.systemSilent(russian: false).contains("system audio"))

    // R7: отказ в микрофоне — один раз, напоминание через 10 минут, сброс после выдачи.
    var gate = FailureGate()
    equal(gate.permanent("mic", at: 0), .report)
    equal(gate.permanent("mic", at: 5), .silent)
    equal(gate.permanent("mic", at: 599), .silent)
    equal(gate.permanent("mic", at: 601), .report, "напоминание")
    gate.succeeded("mic")
    equal(gate.permanent("mic", at: 602), .report, "после выдачи — снова сообщаем")
    // Временные сбои — повтор с паузой, потом сдаёмся.
    equal(gate.transient("rec"), .retry(after: 0.3))
    equal(gate.transient("rec"), .retry(after: 1.0))
    equal(gate.transient("rec"), .giveUp)
    gate.succeeded("rec")
    equal(gate.transient("rec"), .retry(after: 0.3), "после успеха счётчик заново")

    // R6: прогрев не чаще раза в 2 минуты, не во время работы; после сна — всегда.
    var warm = WarmupPolicy()
    warm.warmed(at: 100)
    check(!warm.shouldWarm(at: 150, busy: false), "только что прогрели")
    check(warm.shouldWarm(at: 150, busy: false, afterSleep: true), "после сна")
    check(!warm.shouldWarm(at: 400, busy: true), "идёт диктовка")
    check(warm.shouldWarm(at: 400, busy: false), "прошло больше 2 минут")
}
