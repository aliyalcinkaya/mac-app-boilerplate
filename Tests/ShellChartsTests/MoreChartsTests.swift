import AppKit
import ShellCore
import SwiftUI
import Testing
@testable import ShellCharts

@Suite @MainActor struct MoreChartsTests {
    let first = ChartSeries("One", ["a": 1, "b": 2]), second = ChartSeries("Two", ["b": 3, "c": 4])

    /// A place that one series lacks counts as nothing, or the parts above it would drop.
    @Test func stackedChartsFillGaps() {
        let table = AreaChart("Parts", series: [first, second]).part.table
        #expect(table.columns.map(\.name) == ["Name", "One", "Two"])
        #expect(table.rows == [["a", 1, 0], ["b", 2, 3], ["c", 0, 4]])
        #expect(StackedBarChart("Parts", series: [first, second]).part.table.rows == table.rows)
    }

    @Test func piesHaveAtMostEightParts() {
        let parts = PieChart.parts((1...12).map { ChartPoint(.label("n\($0)"), Double($0)) } + [ChartPoint("minus", -3), ChartPoint("zero", 0)])
        #expect(parts.count == 8 && parts[0] == ChartPoint("n12", 12) && parts[7] == ChartPoint("Other", 15))
        #expect(PieChart.parts((1...12).map { ChartPoint(.label($0 == 12 ? "Other" : "n\($0)"), Double($0)) }).map(\.x.text).suffix(1) == ["Other "])
        #expect(PieChart.parts([ChartPoint("a", 1), ChartPoint("b", 2)]) == [ChartPoint("b", 2), ChartPoint("a", 1)])
    }

    @Test func draws() throws {
        let day = Calendar.current.startOfDay(for: Date(timeIntervalSinceReferenceDate: 0))
        let days = ChartSeries("Days", (0..<5).map { ChartPoint(.date(day + Double($0) * 86_400), Double($0 + 1)) })
        let charts: [any Exportable] = [AreaChart("A", series: [days]), StackedBarChart("B", series: [first, second]), PieChart("C", slices: first.points)]
        for chart in charts {
            let renderer = ImageRenderer(content: chart.part.chart.frame(width: 400, height: 240))
            #expect(renderer.cgImage?.width == 400)
        }
    }
}
