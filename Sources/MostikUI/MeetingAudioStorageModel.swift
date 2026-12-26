import Foundation
import MostikCore

/// REC-8: состояние строки «Формат звука встреч» и разового «Сжать старые записи».
/// Своя модель, чтобы не толкаться в `AppModel` с соседними фичами; связка — `MeetingAudioStorageController`.
@MainActor
public final class MeetingAudioStorageModel: ObservableObject {
    /// Старые встречи, чей звук ещё в WAV и может быть сжат.
    public struct Backlog: Equatable, Sendable {
        public var meetings: Int
        public var wavBytes: Int64
        public init(meetings: Int, wavBytes: Int64) { self.meetings = meetings; self.wavBytes = wavBytes }
    }

    public struct Progress: Equatable, Sendable {
        public var done: Int
        public var total: Int
        public init(done: Int, total: Int) { self.done = done; self.total = total }
    }

    /// nil — ещё не считали.
    @Published public var backlog: Backlog?
    /// Идёт сжатие старых записей.
    @Published public var progress: Progress?
    /// Итог последнего сжатия: «Сжато 12 встреч, освобождено 4,1 ГБ».
    @Published public var result: String?

    public init() {}

    public var onRefresh: () -> Void = {}
    public var onCompressOld: () -> Void = {}
    public var onStop: () -> Void = {}
}
