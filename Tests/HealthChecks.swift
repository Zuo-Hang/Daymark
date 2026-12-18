import Foundation

extension JournalChecks {
    static func healthChecks() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        func day(_ month: Int, _ number: Int) -> HealthDay {
            let date = calendar.date(from: DateComponents(year: 2026, month: month, day: number, hour: 9))!
            return HealthDay(date: date, calendar: calendar)
        }
        let spring = day(3, 8)
        let fall = day(11, 1)
        precondition(spring.activity.duration == 23 * 3600 && spring.sleep.duration == 23 * 3600)
        precondition(fall.activity.duration == 25 * 3600 && fall.sleep.duration == 25 * 3600)
        let today = day(12, 18)
        precondition(today.activity.end == day(12, 19).activity.start)
        precondition(today.sleep.end == day(12, 19).sleep.start)
        precondition(calendar.component(.hour, from: today.sleep.start) == 12)
        func interval(_ start: Double, _ end: Double) -> DateInterval {
            DateInterval(start: today.activity.start.addingTimeInterval(start*3600),
                         end: today.activity.start.addingTimeInterval(end*3600))
        }
        precondition(today.asleep([]) == nil)
        precondition(today.asleep([interval(-15,-12), interval(12,14)]) == nil)
        precondition(today.asleep([interval(-14,-10), interval(11,13)]) == 3 * 3600)
        let night = [interval(3,7), interval(-1,2), interval(-1,2), interval(0,1), interval(5,8)]
        precondition(today.asleep(night) == 8 * 3600)
        print("PASS — Health windows, DST, overnight deduplication, gaps, clipping and missing data")
    }
}
