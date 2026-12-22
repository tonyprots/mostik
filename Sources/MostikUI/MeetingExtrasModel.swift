import Foundation
import SwiftUI
import MostikCore

/// Состояние встреч вокруг записи (M11–M13, W2, W9, W11, W13, W14). Своя модель, чтобы правки
/// параллельных фич не сталкивались в `AppModel`. Наполняет `MeetingFolderController`.
@MainActor
public final class MeetingExtrasModel: ObservableObject {
    /// Плавающая карточка поверх всех окон: одна за раз, важнее — отсчёт автоостановки.
    public enum Prompt: Equatable {
        /// W14: звонок держит микрофон 10 с, а мы не пишем.
        case callSuggestion(app: String)
        /// M13: встреча из календаря начинается через минуту.
        case reminder(UpcomingMeeting)
        /// M13: событие кончилось или звонок закрылся — остановка через `deadline`.
        case autoStop(deadline: Date)
        /// M12: «нет звука» или дорожка не перезапустилась.
        case warning(title: String, detail: String)
        /// микрофон звучит, звук системы — тишина: похоже на отказ в разрешении.
        case systemAudioMissing
        /// REC-6: запись упала посреди звонка, а звонок ещё идёт — продолжить в той же папке?
        case resumeRecording(title: String)
    }

    @Published public var prompt: Prompt? = nil
    /// В прошлом звонке Телемоста шёл его собственный конспект: напоминание о такой встрече запись не предлагает.
    @Published public var telemostSummaryHabit = false
    /// Ближайшая встреча календаря для карточки «Скоро» во вкладке «Встречи» (W2).
    @Published public var upcoming: UpcomingMeeting? = nil
    /// Заметки до встречи по id события (W2).
    @Published public var prep: [String: String] = [:]
    /// Повестка текущей записи: пункты становятся пометками M1 по нажатию.
    @Published public var agenda: [String] = []
    @Published public var agendaUsed: Set<String> = []
    /// Флаг «чувствительная» по id встречи (W13).
    @Published public var sensitive: Set<String> = []
    /// Метрики говорения по id встречи (W11) — только про «Я».
    @Published public var metrics: [String: SpeakingMetrics] = [:]
    /// Статус записи по id встречи: recovered / incomplete (M12).
    @Published public var recordingStatus: [String: String] = [:]
    /// Аудио встречи ушло в Корзину (W13).
    @Published public var audioTrashed: Set<String> = []
    /// Ссылка на звонок по id встречи (M13).
    @Published public var links: [String: String] = [:]
    /// Звук дорожки посреди встречи (REC-3): нули у микрофона, пропали собеседники. Снимается само.
    @Published public var trackAlerts: [MeetingWatchdog.Track: MeetingLevelWatch.Alert] = [:]
    /// Откуда сейчас имена говорящих и что сделать (VKS-5); nil — звонка нет или запись не идёт.
    @Published public var nameStatus: SpeakerNameStatus.Line? = nil
    /// «Системные настройки…» у строки источника имён: панель «Запись экрана».
    public var onOpenScreenSettings: () -> Void = {}
    /// Событие календаря и вопрос «Это …?» по id встречи (из манифеста).
    @Published public var calendar: [String: CalendarInfo] = [:]
    /// События дня для «Выбрать событие…» по id встречи; nil — ещё не загружены.
    @Published public var eventChoices: [String: [UpcomingMeeting]] = [:]

    /// Что окну встречи нужно о календаре: событие, способ, вопрос и откуда название.
    public struct CalendarInfo: Equatable, Sendable {
        /// Название события, если оно привязано.
        public var eventTitle: String?
        /// `calendar.match`: call_id, title, time, manual.
        public var match: String?
        /// Название события из вопроса «Это …?»; nil — вопроса нет.
        public var suggestion: String?
        public var titleSource: String?

        public init(eventTitle: String? = nil, match: String? = nil, suggestion: String? = nil, titleSource: String? = nil) {
            self.eventTitle = eventTitle; self.match = match; self.suggestion = suggestion; self.titleSource = titleSource
        }

        public init(manifest: [String: Any]) {
            let calendar = manifest["calendar"] as? [String: Any]
            let suggestion = manifest["calendar_suggestion"] as? [String: Any]
            self.init(eventTitle: calendar.map { ($0["title"] as? String) ?? "" },
                      match: calendar?["match"] as? String,
                      suggestion: suggestion.map { ($0["title"] as? String) ?? "" },
                      titleSource: manifest["title_source"] as? String)
        }

        public var hasEvent: Bool { eventTitle != nil }
    }

    /// Итог последнего экспорта фрагмента (W9): путь к `.md` или текст ошибки.
    @Published public var clipResult: ClipResult? = nil

    public struct ClipResult: Equatable {
        public var meeting: String
        public var folder: URL?
        public var message: String
        public var ok: Bool
        public init(meeting: String, folder: URL?, message: String, ok: Bool) {
            self.meeting = meeting; self.folder = folder; self.message = message; self.ok = ok
        }
    }

    public init() {}

    // Намерения.
    public var onRecordNow: () -> Void = {}
    /// «Локально»: записать и сразу пометить «Только на этом Mac» — без облака, агентов и скриптов.
    public var onRecordLocal: () -> Void = {}
    public var onDismissPrompt: () -> Void = {}
    /// «Продолжить запись» после падения посреди звонка (REC-6); «Нет» — `onDismissPrompt`.
    public var onResumeRecording: () -> Void = {}
    /// «Открыть настройки» у предупреждения о звуке системы.
    public var onOpenSystemAudio: () -> Void = {}
    public var onCancelAutoStop: () -> Void = {}
    /// «Завершить сейчас» в отсчёте автоостановки: обычная остановка записи, не отмена.
    public var onFinishNow: () -> Void = {}
    public var onJoin: (String) -> Void = { _ in }
    public var onUseAgendaItem: (String) -> Void = { _ in }
    public var onSetPrep: (_ eventID: String, _ text: String) -> Void = { _, _ in }
    public var onSetSensitive: (_ meeting: String, _ value: Bool) -> Void = { _, _ in }
    /// Выделенные реплики встречи → `.m4a` + `.md` в `clips/`.
    public var onExportClip: (_ meeting: String, _ lines: [AppModel.TranscriptLine]) -> Void = { _, _ in }
    public var onRevealClip: (URL) -> Void = { _ in }
    /// Переименовать встречу: название становится введённым человеком и больше не меняется само.
    public var onRenameMeeting: (_ meeting: String, _ title: String) -> Void = { _, _ in }
    /// Ответ на вопрос «Это …?»: «Да» ставит событие, «Нет» убирает вопрос.
    public var onAnswerCalendarSuggestion: (_ meeting: String, _ accept: Bool) -> Void = { _, _ in }
    /// «Не эта встреча»: снять событие календаря.
    public var onDetachCalendarEvent: (_ meeting: String) -> Void = { _ in }
    /// «Выбрать событие…»: загрузить события дня в `eventChoices`.
    public var onLoadEventChoices: (_ meeting: String) -> Void = { _ in }
    public var onChooseCalendarEvent: (_ meeting: String, _ eventID: String) -> Void = { _, _ in }
}
