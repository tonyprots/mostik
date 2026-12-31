import Foundation

/// Срок хранения встреч: отдельно для звука и для встречи целиком. По умолчанию — всегда, и тогда ничего
/// само не удаляется. Всё, что вышло по сроку, уходит в Корзину, а не стирается: оттуда его можно вернуть.
public enum MeetingRetention {
    /// Сроки на выбор, в днях.
    public static let choices = [30, 90, 180, 365]

    /// Срок из файла настроек: не из списка — «всегда». Опечатка в файле не должна ничего удалить.
    public static func period(_ days: Int??) -> Int? {
        guard let days = days ?? nil, choices.contains(days) else { return nil }
        return days
    }

    public struct Meeting: Equatable, Sendable {
        public var id: String
        /// Позднейшая из дат: начало встречи и появление папки на этом Mac. Старая запись, которую импортировали
        /// вчера, живёт полный срок со вчерашнего дня.
        public var since: Date
        public var transcribed: Bool
        public var hasAudio: Bool

        public init(id: String, since: Date, transcribed: Bool, hasAudio: Bool) {
            self.id = id; self.since = since; self.transcribed = transcribed; self.hasAudio = hasAudio
        }
    }

    public struct Plan: Equatable, Sendable {
        /// Встречи, которые уходят в Корзину целиком.
        public var meetings: [String]
        /// Встречи, у которых уходит только звук.
        public var audio: [String]
        public var isEmpty: Bool { meetings.isEmpty && audio.isEmpty }
    }

    /// `busy` — встречи, которые сейчас нельзя трогать: пишутся, стоят в очереди, по ним идёт команда или сжатие.
    /// Звук без расшифровки не удаляется: кроме него от встречи ничего нет.
    public static func plan(_ meetings: [Meeting], audioDays: Int?, meetingDays: Int?, now: Date,
                            busy: Set<String> = []) -> Plan {
        func expired(_ meeting: Meeting, _ days: Int?) -> Bool {
            guard let days = period(days) else { return false }
            return now.timeIntervalSince(meeting.since) > Double(days) * 86_400
        }
        let free = meetings.filter { !busy.contains($0.id) }
        let whole = free.filter { expired($0, meetingDays) }.map(\.id)
        let audio = free.filter { $0.transcribed && $0.hasAudio && expired($0, audioDays) && !whole.contains($0.id) }.map(\.id)
        return Plan(meetings: whole, audio: audio)
    }
}
