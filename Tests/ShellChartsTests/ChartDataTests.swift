import AppKit
import Foundation
import PDFKit
import ShellCore
import SwiftUI
import Testing
@testable import ShellCharts

private let sources = TableData(columns: [.init(name: "source", type: "VARCHAR"), .init(name: "rows", type: "BIGINT"), .init(name: "share", type: "DOUBLE")],
                                rows: [["Example CRM", 1_204_881, 0.74], ["Example, \"Store\"", 318_402, 0.2], ["Example\nAds", .null, 0.06]])
private let weeks = ChartSeries("Rows", ["W47": 12, "W48": 18, "W49": 15, "W50": 22, "W51": 19, "W52": 27])

@Suite struct ChartDataTests {
    @Test func csvQuotesOnlyWhatNeedsIt() {
        #expect(sources.csv == "source,rows,share\r\nExample CRM,1204881,0.74\r\n\"Example, \"\"Store\"\"\",318402,0.2\r\n\"Example\nAds\",,0.06\r\n")
    }

    @Test func numberTypes() {
        for (type, isNumber) in ["BIGINT": true, "DECIMAL(18,2)": true, "UINTEGER": true, "DOUBLE": true, "INTERVAL": false, "INTEGER[]": false,
                                 "STRUCT(a INTEGER)": false, "VARCHAR": false, "TIMESTAMP": false, "MAP(VARCHAR, INTEGER)": false] {
            #expect(TableData(columns: [.init(name: "x", type: type)], rows: []).isNumber(0) == isNumber, "\(type)")
        }
    }

    @Test func sortsNumbersTextAndEmptyValues() {
        func sorted(_ values: [JSONValue], number: Bool, _ order: SortOrder) -> [JSONValue] {
            values.sorted { ColumnOrder(index: 0, isNumber: number, order: order).compare([$0], [$1]) == .orderedAscending }
        }
        #expect(sorted([.null, 10, 9, "100000000000000000001", "-5"], number: true, .forward) == ["-5", 9, 10, "100000000000000000001", .null])
        #expect(sorted([.null, "b10", "b9", "A"], number: false, .reverse) == ["b10", "b9", "A", .null])
    }

    @Test func seriesBecomeOneTable() {
        let table = [ChartSeries("a", [.init(.number(2), 1), .init(.number(1), 5)]), ChartSeries("b", [.init(.number(3), 7)])].table(format: .number)
        #expect(table.csv == "Name,a,b\r\n1,5,\r\n2,1,\r\n3,,7\r\n")
        let day = Calendar.current.date(from: DateComponents(year: 2026, month: 3, day: 9))!
        #expect([ChartSeries("a", [.init(.date(day), 1.5)])].table(format: .number).csv == "Date,a\r\n2026-03-09,1.5\r\n")
    }

    @MainActor @Test func fileNamesAreSafe() {
        #expect(ExportDocument.fileName("Q1/Q2: ads") == "Q1-Q2- ads")
        #expect(ExportDocument.fileName("..") == "Export")
    }

    @MainActor @Test func oneMoreRowIsSingular() {
        #expect([1, 2].map { String(ExportDocument.moreRows($0).characters) } == ["1 more row", "2 more rows"])
    }

    @MainActor @Test func idsKeepTheirDigits() {
        #expect(DataTable.format("user_id", [:]) == .plain && DataTable.format("paid", [:]) == .number && DataTable.format("year", [:]) == .plain)
        #expect(ValueFormat.plain.text(2026) == "2026")
    }

    @Test func smallNumbersAreNotZero() {
        #expect(ValueFormat.number.text(0.004) == 0.004.formatted() && ValueFormat.number.text(-0.00123) == (-0.00123).formatted(.number.precision(.significantDigits(3))))
        #expect(ValueFormat.number.text(0) == "0" && ValueFormat.number.text(1.239) == 1.24.formatted())
    }
}

@MainActor @Suite struct ExportTests {
    private func document(_ parts: [ExportPart], _ title: String = "Reports") -> ExportDocument { ExportDocument(title: title, parts: parts, accent: .blue) }
    private var line: LineChart {
        func point(_ series: Int, _ week: Int) -> ChartPoint {
            ChartPoint(.date(Date(timeIntervalSince1970: 1_767_225_600 + Double(week) * 604_800)), Double((week * (series + 2) + series * 5) % 17))
        }
        return LineChart("Trend", series: (0..<3).map { one in ChartSeries("Series \(one + 1)", (0..<8).map { point(one, $0) }) })
    }

    @Test func pdfHoldsEveryRowUnderItsHeader() throws {
        let many = TableData(columns: [.init(name: "row", type: "BIGINT"), .init(name: "name", type: "VARCHAR")], rows: (1...200).map { [.number(Double($0)), .string("item-\($0)-end")] })
        let pdf = try #require(PDFDocument(data: document([BarChart("Weekly total", series: [weeks]).part, line.part, DataTable("Items", many).part]).pdf()))
        #expect(pdf.pageCount > 4)
        let pages = (0..<pdf.pageCount).compactMap { pdf.page(at: $0)?.string }, text = pages.joined()
        for row in 1...200 { #expect(text.contains("item-\(row)-end"), "row \(row)") }
        #expect(pages.filter { $0.contains("item-") }.allSatisfy { $0.contains("name") })
        #expect(text.contains("Weekly total") && text.contains("Trend"))
    }

    @Test func filesAreReal() throws {
        let one = document([DataTable("Same", sources).part, DataTable("Same", sources).part])
        let csv = try one.temporaryFiles(.csv)
        defer { csv.first.map { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) } }
        #expect(csv.map(\.lastPathComponent) == ["Reports - Same.csv", "Reports - Same 2.csv"])
        #expect(try String(contentsOf: csv[1], encoding: .utf8) == sources.csv)
        let png = try #require(NSBitmapImageRep(data: one.png()))
        #expect(png.pixelsWide > 1000)
        // Not a blank picture.
        #expect((0..<png.pixelsWide / 4).contains { x in (50..<90).contains { (png.colorAt(x: x, y: $0)?.brightnessComponent ?? 1) < 0.5 } })
    }

    @Test func copies() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let one = document([BarChart("Weekly total", series: [weeks]).part])
        try one.copyImage(to: board)
        #expect(board.data(forType: .png)?.isEmpty == false)
        one.copyCSV(to: board)
        #expect(board.string(forType: .string)?.hasPrefix("Name,Rows\r\nW47,12\r\n") == true)
    }

    @Test func sharedFileCarriesItsData() async throws {
        let file = ExportFile(document([DataTable("Sources", sources).part]), .csv)
        let provider = NSItemProvider(); provider.register(file)
        #expect(provider.registeredTypeIdentifiers == ["public.comma-separated-values-text"])
        let data = try await withCheckedThrowingContinuation { (done: CheckedContinuation<Data, any Error>) in
            _ = provider.loadDataRepresentation(forTypeIdentifier: "public.comma-separated-values-text") { data, error in
                if let data { done.resume(returning: data) } else { done.resume(throwing: error ?? CocoaError(.fileReadUnknown)) }
            }
        }
        #expect(String(decoding: data, as: UTF8.self) == sources.csv)
    }

    /// Reads the axis from the PDF, where text stays text.
    @Test func countsHaveNoHalvesOnTheirAxis() throws {
        func axis(_ highest: Double) throws -> [String] {
            let bars = BarChart("Total", series: [ChartSeries("Orders", [.init("A", highest), .init("B", (highest / 2).rounded(.down))])])
            let text = try #require(PDFDocument(data: document([bars.part]).pdf())?.page(at: 0)?.string)
            return text.split(whereSeparator: \.isWhitespace).map(String.init).filter { Double($0) != nil }
        }
        for highest in 1...26 {
            let labels = try axis(Double(highest))
            #expect(labels.count >= 2 && labels.allSatisfy { Int($0) != nil }, "\(highest): \(labels)")
        }
        #expect(try axis(1.5).contains { Int($0) == nil }, "a value with a part keeps its fractions")
    }

    /// Gives `check` the system table inside, laid out as on a page.
    private func withTable(_ rows: Int, width: Double, columns: Int = 3, fitsContent: Bool = true, _ check: (NSTableView) -> Void) async throws {
        let data = TableData(columns: (0..<columns).map { .init(name: "c\($0)", type: "DOUBLE") }, rows: (0..<rows).map { row in (0..<columns).map { .number(Double(row * $0)) } })
        let host = NSHostingView(rootView: VStack(spacing: 0) { DataTable("Rows", data, fitsContent: fitsContent); Spacer(minLength: 0) }.frame(width: width, height: 500))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: 500), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()
        func find(_ view: NSView) -> NSTableView? { view as? NSTableView ?? view.subviews.lazy.compactMap(find).first }
        // The window has to live as long as the table is asked something.
        try withExtendedLifetime(window) { check(try #require(find(host))) }
    }

    @Test(arguments: [1, 3, 12]) func aTableAsTallAsItsRowsCutsNone(rows: Int) async throws {
        try await withTable(rows, width: 600) { table in
            #expect(table.numberOfRows == rows && table.visibleRect.contains(table.rect(ofRow: rows - 1)))
        }
    }

    @Test func scrollBarsLeaveTheLastColumnAndRowFree() async throws {
        try await withTable(60, width: 300, columns: 6, fitsContent: false) { table in
            table.scrollColumnToVisible(5); table.scrollRowToVisible(59)
            #expect(table.visibleRect.maxX - table.rect(ofColumn: 5).maxX >= 10)
            #expect(table.visibleRect.maxY - table.rect(ofRow: 59).maxY >= 10)
        }
    }

    @Test func soundGraphDescribesTheChart() {
        let chart = Descriptor(title: "Weekly total", series: [weeks], format: .number, isBar: true).makeChartDescriptor()
        #expect(chart.series.first?.dataPoints.count == 6 && chart.title == "Weekly total")
        #expect((chart.xAxis as? AXCategoricalDataAxisDescriptor)?.categoryOrder.first == "W47")
    }

    /// Lays every chart out in a window that is never shown. With `SHELL_SNAPSHOTS=<folder>` it also writes pictures there.
    @Test func looks() async throws {
        let folder = ProcessInfo.processInfo.environment["SHELL_SNAPSHOTS"].map { URL(filePath: $0) }
        let two = [weeks, ChartSeries("Earlier", ["W47": 9, "W48": 12, "W49": 17, "W50": 11, "W51": 14, "W52": 16])]
        func day(_ series: Int, _ day: Int) -> ChartPoint {
            let wave: Double = sin(Double(day + series * 7) / 6) * 8_000
            return ChartPoint(.date(Date(timeIntervalSince1970: 1_767_225_600 + Double(day) * 86_400)), 30_000 + Double(series) * 9_000 + wave)
        }
        let many = (0..<8).map { one in ChartSeries("Source \(one + 1)", (0..<60).map { day(one, $0) }) }
        for dark in [false, true] {
            let view = Grid(horizontalSpacing: 20, verticalSpacing: 20) {
                GridRow { BarChart("Weekly total", series: [weeks]); BarChart("Compared", series: two) }
                GridRow { LineChart("Trend", series: [many[0]], format: .currency(code: "USD")); line }
                GridRow { LineChart("Many", series: many); LineChart("Empty", series: []) }
                GridRow { DataTable("Sources", sources, formats: ["share": .percent], fitsContent: true).gridCellColumns(2) }
            }.padding().tint(.purple).background(.background)
            let size = CGSize(width: 900, height: 900), host = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); window.contentView = host
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(400))
            let picture = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: picture)
            if let folder { try picture.representation(using: .png, properties: [:])?.write(to: folder.appending(path: "charts\(dark ? "-dark" : "").png")) }
        }
        if let folder {
            let all = document([BarChart("Weekly total", series: two).part, line.part, DataTable("By source", sources, formats: ["share": .percent]).part])
            try all.write(.pdf, to: folder); try all.write(.png, to: folder)
        }
    }
}
