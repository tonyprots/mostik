import Foundation

/// Список по дням: новые дни сверху, внутри дня — от поздних к ранним.
public enum DayGroups {
    public struct Group<Item> {
        public let day: Date
        public let items: [Item]
    }

    public static func split<Item>(_ items: [Item], by date: (Item) -> Date, calendar: Calendar = .current) -> [Group<Item>] {
        let days = Dictionary(grouping: items) { calendar.startOfDay(for: date($0)) }
        return days.keys.sorted(by: >).map { day in
            Group(day: day, items: (days[day] ?? []).sorted { date($0) > date($1) })
        }
    }
}
