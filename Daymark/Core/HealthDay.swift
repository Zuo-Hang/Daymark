import Foundation

/// Health totals use civil days. Group overnight sleep by the morning it precedes.
struct HealthDay: Equatable {
    let activity: DateInterval
    let sleep: DateInterval

    init(date: Date, calendar: Calendar = .current) {
        let start = calendar.startOfDay(for: date)
        let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: start)!
        activity = DateInterval(start: start, end: calendar.date(byAdding: .day, value: 1, to: start)!)
        sleep = DateInterval(start: calendar.date(byAdding: .day, value: -1, to: noon)!, end: noon)
    }

    /// Multiple sources can describe the same night. Count each instant only once.
    func asleep(_ intervals: [DateInterval]) -> TimeInterval? {
        var cursor = sleep.start
        var total: TimeInterval = 0
        for interval in intervals.sorted(by: { $0.start < $1.start }) {
            let start = max(cursor, interval.start)
            let end = min(sleep.end, interval.end)
            guard start < end else { continue }
            total += end.timeIntervalSince(start)
            cursor = end
        }
        return total > 0 ? total : nil
    }
}
