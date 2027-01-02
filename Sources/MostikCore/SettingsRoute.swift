import Foundation

/// Откуда открывают Настройки и в каком разделе (раунд 3, R3b).
/// Настройки — вкладка главного окна с боковой панелью разделов (отзыв автора, B1), ⌘, ведёт туда же.
/// Любой переход «в Настройки» идёт через `AppModel.openSettings(_:)` с одной из этих ссылок;
/// раздел — сырое значение `SettingsPane` (MostikUI), здесь — строкой, чтобы проверять без UI.
public enum SettingsRoute: Equatable, Sendable {
    /// Прямо в раздел: «Подключить…» агента в сводке приватности, «Выбрать модель» в свёрнутой группе.
    case pane(String)
    /// Карточка «Нужны модели» над вкладками главного окна.
    case modelsNeeded
    /// «Вся диагностика» на последнем шаге онбординга.
    case fullCheckup
    /// Пустая история диктовок: «Настройки клавиши».
    case hotkey
    /// «Модель причёсывания» в «Проверке»: раздел «Текст».
    case chooseModel
    /// «Выбрать модель» у встречи: раздел «Встречи», сразу у строки «Модель для встреч».
    case chooseMeetingModel
    /// Строка меню и ⌘, — открыть на том разделе, где Настройки закрыли.
    case menu

    /// Разделы в порядке боковой панели; совпадает с `SettingsPane.allCases`.
    public static let panes = ["general", "text", "meetings", "agents", "recognition", "privacy"]

    /// Группы «Распознавания», к которым прокручивают: модели, для разработчиков, диагностика.
    public static let models = "models"
    public static let developer = "developer"
    public static let doctor = "doctor"
    /// Группа «После встречи» в разделе «Встречи»: к ней прокручивают.
    public static let meetingModel = "meetingModel"
    /// Свои скрипты в разделе «Встречи».
    public static let meetingDeveloper = "meetingDeveloper"

    /// Прежние разделы (9 штук) → новый раздел и что в нём раскрыть.
    /// Старое имя могло остаться в ссылке из кода или в памяти окна — ведём туда, где теперь его настройки.
    public static let legacy: [String: (pane: String, reveal: String?)] = [
        "polish": ("text", nil),
        "speechRules": ("text", nil),
        "scenarios": ("text", nil),
        "advanced": ("recognition", developer),
    ]

    /// Раздел, который откроется; nil — остаётся прежний.
    public var pane: String? {
        switch self {
        case let .pane(name):
            if Self.panes.contains(name) { return name }
            return Self.legacy[name]?.pane
        case .modelsNeeded: return "recognition"
        case .fullCheckup: return "recognition"
        case .hotkey: return "general"
        case .chooseModel: return "text"
        case .chooseMeetingModel: return "meetings"
        case .menu: return nil
        }
    }

    /// Какой блок раскрыть или показать сразу; nil — ничего.
    public var reveal: String? {
        switch self {
        case let .pane(name): return Self.panes.contains(name) ? nil : Self.legacy[name]?.reveal
        case .modelsNeeded: return Self.models
        case .fullCheckup: return Self.doctor
        case .chooseMeetingModel: return Self.meetingModel
        case .hotkey, .chooseModel, .menu: return nil
        }
    }

    /// Разделы боковой панели. «Агенты» видны, только если на Mac найден агент
    /// (Claude Code или Codex) — иначе там нечего настраивать.
    public static func visiblePanes(agentFound: Bool) -> [String] {
        agentFound ? panes : panes.filter { $0 != "agents" }
    }
}
