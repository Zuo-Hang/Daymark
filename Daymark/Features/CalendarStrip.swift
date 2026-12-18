import SwiftUI

struct CalendarStrip: View {
    @Environment(\.daymarkTheme) private var theme
    let dates: [Date]
    let events: [LifeEvent]
    let select: (Date) -> Void
    private let calendar = Calendar.current
    var body: some View {
        let counts = Dictionary(grouping: events) { calendar.startOfDay(for: $0.occurredAt) }
        let offset = ((dates.first.map { calendar.component(.weekday, from: $0) } ?? 1) - calendar.firstWeekday + 7) % 7
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 7), spacing: DS.gap / 2) {
            ForEach(0..<7, id: \.self) { i in
                Text(calendar.veryShortStandaloneWeekdaySymbols[(calendar.firstWeekday - 1 + i) % 7])
                    .font(DS.meta).foregroundStyle(.secondary)
            }
            ForEach(0..<offset, id: \.self) { _ in Color.clear.frame(height: 1) }
            ForEach(dates, id: \.self) { date in
                let count = counts[date]?.count ?? 0
                Button { select(date) } label: {
                    VStack(spacing: 3) {
                        Text(String(calendar.component(.day, from: date))).font(.body.monospacedDigit())
                        Circle().fill(count > 0 ? theme.accent : .clear).frame(width: 5, height: 5)
                    }.frame(maxWidth: .infinity, minHeight: DS.control)
                    .background(calendar.isDateInToday(date) ? theme.accent.opacity(0.13) : .clear, in: Circle())
                }.buttonStyle(.plain)
                .accessibilityLabel(date.formatted(date: .complete, time: .omitted) + "，\(count) 条记录")
            }
        }
    }
}
