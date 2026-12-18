import Foundation

enum Period: String, CaseIterable {
    case day = "日", week = "周", month = "月"
    var component: Calendar.Component {
        switch self { case .day: .day; case .week: .weekOfYear; case .month: .month }
    }
    func days(containing date: Date, calendar: Calendar = .current) -> [Date] {
        guard let interval = calendar.dateInterval(of: component, for: date) else { return [] }
        return (0..<32).compactMap { calendar.date(byAdding: .day, value: $0, to: interval.start) }
            .filter { $0 < interval.end }
    }
}
