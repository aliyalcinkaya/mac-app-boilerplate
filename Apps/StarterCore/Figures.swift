import Foundation

/// How far back a chart looks, and the steps it counts in.
public enum ReportPeriod: String, CaseIterable, Sendable {
    case week, sixWeeks, year

    private var step: (Calendar.Component, Int) { switch self { case .week: (.day, 7); case .sixWeeks: (.weekOfYear, 6); case .year: (.month, 12) } }

    /// The start of each step, oldest first; the last one holds today.
    public func steps(now: Date = .now, calendar: Calendar = .current) -> [Date] {
        let (unit, count) = step
        guard let last = calendar.dateInterval(of: unit, for: now)?.start else { return [] }
        return (0..<count).reversed().compactMap { calendar.date(byAdding: unit, value: -$0, to: last) }
    }

    /// How many of the dates fall in each step.
    public func counts(_ dates: [Date], now: Date = .now, calendar: Calendar = .current) -> [(start: Date, count: Int)] {
        let steps = steps(now: now, calendar: calendar), unit = step.0
        let byStep = Dictionary(grouping: dates) { calendar.dateInterval(of: unit, for: $0)?.start }
        return steps.map { ($0, byStep[$0]?.count ?? 0) }
    }
}
