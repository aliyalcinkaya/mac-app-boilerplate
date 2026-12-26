import ShellCharts
import ShellCore
import ShellUI
import SwiftUI

struct NumberParts: View {
    @Environment(AppModel.self) private var app
    @State private var count = 2
    @State private var format = ValueFormat.currency(code: "USD")
    @State private var fitsContent = true
    @State private var tip = false
    @State private var month = 48_200.0

    var body: some View {
        Entry(.stats, "One number each. The value animates when it changes.") {
            Button("Change Value") { withAnimation { month = Double(Int.random(in: 30...60)) * 1_000 } }
        } live: {
            HStack(spacing: 14) {
                StatTile("Revenue", value: month.formatted(.currency(code: "USD").precision(.fractionLength(0))), detail: "Up 6% on last month")
                StatTile("Orders", value: "1,204", detail: "This month")
                StatTile("Open projects", value: "4")
            }
        }
        Entry(.tip, "Stays until the person closes it, and never comes back.") {
            Button("Show Again") { app.settings.dismissedTips.remove("gallery-tip") }.disabled(!app.settings.dismissedTips.contains("gallery-tip"))
        } live: { TipCard("gallery-tip", "Drag a chart’s title into another app to use its **picture**.") }
        Entry(.steps, "The setup tasks you register. They tick themselves, or by a click.") {
            Button("Start Over") { app.settings.dismissedTips.remove("first-steps"); app.settings.finishedSteps = [] }
        } live: { FirstStepsList() }
        Entry(.barChart, "Point at a bar for its values. Right-click to copy.") {
            seriesPicker
            Picker("Values", selection: $format) {
                Text("Money").tag(ValueFormat.currency(code: "USD")); Text("Numbers").tag(ValueFormat.number)
            }
        } live: { ChartCard(bars).frame(height: 300) }
        Entry(.lineChart, "The same series over time.") { seriesPicker } live: { ChartCard(lines).frame(height: 300) }
        Entry(.stackedBarChart, "Parts of a whole. Point at a bar for the total.") { seriesPicker } live: {
            ChartCard(StackedBarChart("Revenue in each quarter", series: quarters, format: format)).frame(height: 300)
        }
        Entry(.areaChart, "How a whole and its parts change over time.") { seriesPicker } live: {
            ChartCard(AreaChart("Revenue over the year", series: months, format: format)).frame(height: 300)
        }
        Entry(.pieChart, "A whole in at most eight parts, the largest first.") {
            ChartCard(PieChart("Revenue by service", slices: Self.names.indices.map { ChartPoint(.label(Self.names[$0]), Self.value($0, 12)) }, format: format)).frame(height: 300)
        }
        Entry(.table, "Click a column to sort. Select rows and copy them into a spreadsheet.") {
            Toggle("As tall as its rows", isOn: $fitsContent)
        } live: {
            if fitsContent { table.framed(height: nil) } else { table.framed(height: 180) }
        }
        Entry(.export, "PDF, CSV, a picture, sharing and Quick Look for whatever is on the page. File, Export Page does the same.") {
            ExportMenu("Sample report", parts: [bars.part, lines.part, table.part])
        }
    }

    private var seriesPicker: some View { Stepper("Series: \(count)", value: $count, in: 1...4) }

    private var quarters: [ChartSeries] {
        (0..<count).map { n in ChartSeries(Self.names[n], (1...4).map { ChartPoint(.label("Q\($0)"), Self.value(n, $0 * 3)) }) }
    }
    private var months: [ChartSeries] {
        (0..<count).map { n in
            ChartSeries(Self.names[n], (0..<12).map { month in
                ChartPoint(.date(Calendar.current.date(byAdding: .month, value: month - 12, to: .now) ?? .now), Self.value(n, month))
            })
        }
    }
    private var bars: BarChart { BarChart("Revenue by quarter", series: quarters, format: format) }
    private var lines: LineChart { LineChart("Revenue by month", series: months, format: format) }
    private var table: DataTable {
        DataTable("Projects", TableData(columns: [.init(name: "Project", type: "VARCHAR"), .init(name: "City", type: "VARCHAR"), .init(name: "Revenue", type: "DOUBLE")],
                                        rows: (1...8).map { [.string("Project \($0)"), .string(["Sydney", "Berlin", "Austin"][$0 % 3]), .number(Self.value($0 % 4, $0))] }),
                  formats: ["Revenue": .currency(code: "USD")], fitsContent: fitsContent)
    }
    private static let names = ["Shop", "Services", "Events", "Courses"]
    private static func value(_ series: Int, _ x: Int) -> Double { Double(31_900 - series * 6_500 + x * 700 + (x * 37 + series * 11) % 5 * 900) }
}
