import Foundation

/// Проигрыватель встречи: арифметика без звука. Звук — `MeetingPlayer` в MostikKit:
/// дорожки (`mic`, `system` и их сегменты после перезапусков) играются вместе по смещениям
/// из манифеста, позиция — секунды встречи, те же, что у таймкодов реплик.
public enum MeetingPlayback {
    /// Скорости в меню проигрывателя.
    public static let rates: [Float] = [1, 1.25, 1.5, 2]
    /// Шаг кнопок «назад» и «вперёд».
    public static let step: Double = 15

    /// Сегмент дорожки с длиной в секундах.
    public struct Piece: Equatable, Sendable {
        public var file: String
        public var offset: Double
        public var length: Double
        public init(file: String, offset: Double, length: Double) { self.file = file; self.offset = offset; self.length = length }
    }

    /// Что поставить в очередь узла дорожки, чтобы играть с секунды `from`:
    /// с какой секунды файла начать и через сколько секунд от старта.
    public struct Cue: Equatable, Sendable {
        public var file: String
        public var startInFile: Double
        public var delay: Double
        public init(file: String, startInFile: Double, delay: Double) {
            self.file = file; self.startInFile = startInFile; self.delay = delay
        }
    }

    public static func duration(_ pieces: [Piece]) -> Double {
        pieces.map { $0.offset + $0.length }.max() ?? 0
    }

    public static func cues(_ pieces: [Piece], from: Double) -> [Cue] {
        pieces.sorted { $0.offset < $1.offset }.compactMap { piece in
            guard piece.length > 0, piece.offset + piece.length > from else { return nil }
            return Cue(file: piece.file, startInFile: max(0, from - piece.offset), delay: max(0, piece.offset - from))
        }
    }

    /// Позиция после «назад / вперёд» или перемотки — в пределах встречи.
    public static func clamp(_ position: Double, duration: Double) -> Double {
        min(max(position, 0), max(duration, 0))
    }

    /// Реплика, которая звучит в `position`: начавшаяся последней (пометки не в счёт).
    /// `starts` — начала реплик в порядке расшифровки, nil — пометка.
    public static func line(at position: Double, starts: [(id: Int, start: Double?)]) -> Int? {
        var best: (id: Int, start: Double)?
        for item in starts {
            guard let start = item.start, start <= position + 0.05 else { continue }
            if best == nil || start >= best!.start { best = (item.id, start) }
        }
        return best?.id
    }

    /// Подпись скорости: «1×», «1,25×».
    public static func rateLabel(_ rate: Float, russian: Bool) -> String {
        let text = String(format: "%g", rate)
        return (russian ? text.replacingOccurrences(of: ".", with: ",") : text) + "×"
    }
}
