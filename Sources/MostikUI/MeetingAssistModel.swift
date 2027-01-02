import SwiftUI
import MostikCore

/// П7: вопросы по ходу встречи (M19), подсказки (M9), кадры окна звонка (W26).
/// Своя модель, чтобы не толкаться в `AppModel` с соседними фичами.
@MainActor
public final class MeetingAssistModel: ObservableObject {
    /// Что сейчас с кадрами идущей встречи — для строки в окне встречи и в пилюле.
    public enum FramesState: Equatable {
        /// Согласия на эту встречу нет (по умолчанию).
        case off
        /// Согласие есть, кадр снимается только при заметной смене.
        case watching
        case blocked(FrameDecision)
        /// Окна звонка не нашлось — и почему.
        case noWindow(CallWindow.Missing)
    }

    // MARK: M19 — вопросы

    /// Вопросы идущей записи.
    @Published public var questions: [MeetingQuestion] = []
    /// Журналы готовых встреч из `questions.json` — по `MeetingItem.id`.
    @Published public var journals: [String: [MeetingQuestion]] = [:]
    /// Подпись про судью: «модель не загружена — решают правила» и т. п.
    @Published public var judgeNote: String?

    // MARK: M9 — подсказка

    @Published public var hint: MeetingHint?

    // MARK: W26 — кадры

    /// Согласие на кадры ЭТОЙ встречи. Сбрасывается в начале и в конце каждой записи.
    @Published public var framesConsent = false
    @Published public var framesState: FramesState = .off
    @Published public var framesCount = 0
    /// Снимается окно мессенджера, где может быть и переписка; nil — окно звонка.
    @Published public var framesChatApp: String?

    /// Снятые слайды встреч из папки `frames/` — по `MeetingItem.id`. Читаются при каждом показе встречи.
    @Published public var slides: [String: [MeetingSlide]] = [:]

    /// Почему у встречи нет слайдов или их части — по `MeetingItem.id`, из манифеста.
    @Published public var slidesMissed: [String: SlidesMissed] = [:]

    /// Встречи, в слайды которых могла попасть переписка, — и чья.
    @Published public var slidesChatApp: [String: String] = [:]

    public init() {}

    // MARK: Намерения

    public var onLoadSlides: (String) -> Void = { _ in }
    /// Слайд и его распознанный текст — в Корзину.
    public var onDeleteSlide: (String, MeetingSlide) -> Void = { _, _ in }

    public var onToggleFrames: () -> Void = {}
    public var onDismissHint: () -> Void = {}
    public var onOpenHint: (MeetingHint) -> Void = { _ in }
    /// Панель «Запись экрана» в Системных настройках — разрешение выдаёт пользователь.
    public var onOpenScreenSettings: () -> Void = {}
    /// Слайды включили в Настройках: нет разрешения «Запись экрана» — внести Mostik в список и открыть его.
    public var onEnableSlides: () -> Void = {}
    /// «Проверка» в Настройках Mostik.
    /// «Снимать и здесь»: окно мессенджера с перепиской — с согласия человека.
    public var onAllowMessenger: () -> Void = {}
    public var onOpenCheckup: () -> Void = {}
    public var onLoadJournal: (String) -> Void = { _ in }
    public var onOpenFrames: () -> Void = {}

    // MARK: Помощники видов

    public var counts: (answered: Int, unanswered: Int, pending: Int) { Self.counts(questions) }

    public static func counts(_ items: [MeetingQuestion]) -> (answered: Int, unanswered: Int, pending: Int) {
        (items.filter { $0.status == .answered }.count, items.filter { $0.status == .unanswered }.count,
         items.filter { $0.status == .pending }.count)
    }

    /// Строка на странице готовой встречи: почему слайдов нет (`none`) или часть пропала. Nil — сказать нечего.
    static func missedLine(_ missed: SlidesMissed?, none: Bool) -> String? {
        guard let missed else { return nil }
        let minutes = max(1, Int((min(missed.seconds, 360_000) / 60).rounded()))
        let time = L("\(minutes) мин", "\(minutes) min")
        switch missed.reason {
        case .noCall:
            return nil
        case .tab(let app):
            return none
                ? L("Слайдов нет: вкладка звонка в \(app) была не на виду или этот сервис Mostik не знает.",
                    "No slides: the call tab in \(app) wasn’t in front, or Mostik doesn’t know this service.")
                : L("Часть слайдов могла пропасть: \(time) в \(app) была открыта другая вкладка.",
                    "Some slides may be missing: for \(time) another tab was open in \(app).")
        case .messenger(let app):
            return none
                ? L("Слайдов нет: не слышно было, что звонок идёт в \(app).", "No slides: Mostik couldn’t tell that the call was in \(app).")
                : L("Часть слайдов могла пропасть: \(time) не слышно было, что звонок идёт в \(app).",
                    "Some slides may be missing: for \(time) Mostik couldn’t tell that the call was in \(app).")
        case .chats(let app):
            return none
                ? L("Слайдов нет: звонок шёл в \(app), а снимать его окно с перепиской вы не разрешали.",
                    "No slides: the call was in \(app), and you haven’t allowed capturing its window with your chats.")
                : L("Часть слайдов могла пропасть: \(time) звонок шёл в \(app), а снимать его окно вы не разрешали.",
                    "Some slides may be missing: for \(time) the call was in \(app), and you hadn’t allowed capturing its window.")
        case .window(let app):
            return none
                ? L("Слайдов нет: окно звонка в \(app) не нашлось.", "No slides: no call window was found in \(app).")
                : L("Часть слайдов могла пропасть: \(time) окна звонка в \(app) не было.",
                    "Some slides may be missing: for \(time) there was no call window in \(app).")
        }
    }

    /// Строка под слайдами, снятыми из окна мессенджера.
    static func chatLine(_ app: String) -> String {
        L("Снималось окно \(app): в слайды могла попасть переписка. Откройте лишний слайд и нажмите ⌫.",
          "The \(app) window was captured, so your chats may be in the slides. Open an extra slide and press ⌫.")
    }

    /// Строка состояния кадров; nil — показывать нечего.
    public var framesLine: String? {
        switch framesState {
        case .off:
            return nil
        case .watching:
            if let app = framesChatApp {
                return L("Снимается окно \(app): в слайды может попасть переписка. Съёмку этой встречи можно выключить.",
                         "Capturing the \(app) window: your chats may end up in the slides. You can turn capture off for this meeting.")
            }
            return framesCount == 0
                ? L("Слайды звонка: ждём смены слайда.", "Call slides: waiting for a slide change.")
                : L("Слайды звонка: снято \(framesCount).", "Call slides: \(framesCount) captured.")
        case .noWindow(.noCall):
            return L("Звонка не видно — слайды не снимаются.", "No call found, so no slides are captured.")
        case .noWindow(.tab(let app)):
            return L("Слайды не снимаются: в \(app) открыта не вкладка звонка. Вернитесь на неё, и съёмка продолжится.",
                     "No slides now: the call tab isn’t open in \(app). Go back to it and capture will resume.")
        case .noWindow(.messenger(let app)):
            return L("Слайды не снимаются: не слышно, что звонок идёт в \(app). Начнутся, когда там будут и микрофон, и звук.",
                     "No slides now: can’t tell that the call is in \(app). They start once it uses both the microphone and sound.")
        case .noWindow(.chats(let app)):
            return L("Слайды не снимаются: звонок в \(app), а в его окне видна переписка.",
                     "No slides: the call is in \(app), and its window shows your chats.")
        case .noWindow(.window(let app)):
            return L("Слайды не снимаются: окно звонка в \(app) не найдено. Откройте его.",
                     "No slides now: no call window found in \(app). Open it.")
        case .blocked(let reason):
            switch reason {
            case .textOnly: return L("Звук не хранится — слайды тоже не сохраняются.", "Audio isn’t kept, so slides aren’t either.")
            case .noPermission:
                return L("Нужно разрешение «Запись экрана»: включите Mostik в Системных настройках и перезапустите его.",
                         "Screen Recording permission is needed: turn Mostik on in System Settings and relaunch it.")
            case .noConsent, .capture: return nil
            }
        }
    }
}
