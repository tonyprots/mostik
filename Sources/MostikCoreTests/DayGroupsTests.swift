import Foundation
import MostikCore

/// Список встреч по дням: день не теряется, порядок — от поздних к ранним.
func runDayGroupsTests() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Moscow")!
    func at(_ day: Int, _ hour: Int) -> Date {
        calendar.date(from: DateComponents(year: 2027, month: 1, day: day, hour: hour))!
    }
    let items = [at(1, 9), at(2, 0), at(1, 23), at(2, 18)]
    let groups = DayGroups.split(items, by: { $0 }, calendar: calendar)
    equal(groups.map(\.day), [at(2, 0), at(1, 0)], "дни: новые сверху, полночь — уже новый день")
    equal(groups.map(\.items), [[at(2, 18), at(2, 0)], [at(1, 23), at(1, 9)]], "дни: внутри — от поздних к ранним")
    check(DayGroups.split([Date](), by: { $0 }).isEmpty, "дни: пустой список — ни одной группы")
}
