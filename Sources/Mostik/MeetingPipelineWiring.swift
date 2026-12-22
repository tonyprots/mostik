import Foundation
import MostikCore
import MostikKit
import MostikUI

/// Очередь встреч (`MeetingPipeline`, MostikCore) шлёт команды настоящему процессу движка.
extension EngineClient: MeetingPipelineEngine {}

extension AppModel.MeetingItem: MeetingPipelineRow {
    public mutating func setProcessing(_ label: String) { state = .processing(label) }
    public mutating func setFailed(_ message: String) { state = .failed(message) }
    public mutating func setDone() { state = .done }

    /// Изменение строки встречи от очереди расшифровки (ARCH-6): смысл — в `MeetingPipeline.Change.apply`.
    /// Подпись хода — фаза и короткое имя модели, без дорожек, полных имён моделей и счётчиков окон.
    mutating func apply(_ change: MeetingPipeline.Change) {
        change.apply(to: &self, progressLabel: MeetingProgressText.label(phase:model:))
        // Решение 6: отменённая расшифровка — «Расшифровать снова» и, если это был повтор, «Вернуть прежнюю».
        // Манифест уже помечен (движок пишет `cancelled` до события, приложение — патчем в журнал до `update`).
        switch change {
        case .failed(_, code: MeetingCancel.code?):
            hasPreviousTranscript = MeetingLibraryScan.previousTranscriptAvailable(folder)
        case .processing(_, _, true), .done:
            hasPreviousTranscript = false
        default:
            break
        }
    }
}
