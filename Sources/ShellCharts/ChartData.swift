import Foundation
import ShellCore

/// Where a value sits along the bottom of a chart. One chart uses one kind.
public nonisolated enum ChartX: Hashable, Sendable, ExpressibleByStringLiteral {
    case label(String), date(Date), number(Double)
    public init(stringLiteral value: String) { self = .label(value) }
}

/// One value in a chart.
public nonisolated struct ChartPoint: Hashable, Sendable {
    public var x: ChartX
    public var y: Double
    public init(_ x: ChartX, _ y: Double) { self.x = x; self.y = y }
}

/// One line, or one color of bars.
public nonisolated struct ChartSeries: Hashable, Sendable, Identifiable {
    public var id: String { name }
    /// Unique within a chart.
    public var name: String
    public var points: [ChartPoint]
    public init(_ name: String, _ points: [ChartPoint]) { self.name = name; self.points = points }
    public init(_ name: String, _ values: KeyValuePairs<String, Double>) { self.init(name, values.map { ChartPoint(.label($0.key), $0.value) }) }
}

/// How values read on axes, in hover boxes and in tables.
public nonisolated enum ValueFormat: Hashable, Sendable {
    case number, plain, percent, currency(code: String)

    public func text(_ value: Double) -> String {
        switch self {
        // Two decimals would show 0.004 as 0.
        case .number: value.formatted(.number.precision(value != 0 && abs(value) < 1 ? .significantDigits(1...3) : .fractionLength(0...2)))
        // Every digit, so that two long ids never read the same.
        case .plain: Int64(exactly: value).map { $0.formatted(.number.grouping(.never)) }
            ?? value.formatted(.number.grouping(.never).precision(.significantDigits(0...(Double(String(format: "%.15g", value)) == value ? 15 : 17))))
        case .percent: value.formatted(.percent.precision(.fractionLength(0...1)))
        case .currency(let code): value.formatted(.currency(code: code))
        }
    }

    /// Short enough for an axis: 20K, 1.5M.
    func axisText(_ value: Double) -> String {
        switch self {
        case .number, .plain: value.formatted(.number.notation(abs(value) >= 10_000 ? .compactName : .automatic).precision(.significantDigits(1...3)))
        case .percent: text(value)
        case .currency(let code): value.formatted(.currency(code: code).presentation(.narrow).notation(abs(value) >= 10_000 ? .compactName : .automatic).precision(.significantDigits(1...3)))
        }
    }
}

/// Rows and columns: a query's result, or the numbers behind a chart.
public nonisolated struct TableData: Hashable, Sendable {
    public var columns: [TableInfo.Column]
    public var rows: [[JSONValue]]
    public init(columns: [TableInfo.Column], rows: [[JSONValue]]) { self.columns = columns; self.rows = rows }
    public init(_ result: QueryResult) { self.init(columns: result.columns, rows: result.rows) }

    public func isNumber(_ column: Int) -> Bool {
        // Without a size or the parts of a nested type: “DECIMAL(10, 2)” is a number, “STRUCT(a INTEGER)” is not.
        let type = columns[column].type.uppercased()
        return !type.hasSuffix("]") && type.prefix { $0 != "(" }.split(separator: " ").contains { Self.numberTypes.contains(String($0)) }
    }
    private static let numberTypes: Set = [
        "INT", "INTEGER", "TINYINT", "SMALLINT", "MEDIUMINT", "BIGINT", "HUGEINT", "UTINYINT", "USMALLINT", "UINTEGER", "UBIGINT", "UHUGEINT", "BIGNUM", "INT2", "INT4", "INT8",
        "DECIMAL", "NUMERIC", "FLOAT", "FLOAT4", "FLOAT8", "DOUBLE", "REAL",
    ]

    /// Standard CSV with the raw values, so nothing is lost to formatting.
    public var csv: String { text(separator: ",", rows: rows, lineEnd: "\r\n") }

    /// For pasting into a spreadsheet.
    func tabbed(_ rows: [[JSONValue]]) -> String { text(separator: "\t", rows: rows, lineEnd: "\n") }

    private func text(separator: Character, rows: [[JSONValue]], lineEnd: String) -> String {
        func field(_ text: String) -> String {
            text.contains { $0 == separator || $0 == "\"" || $0.isNewline } ? "\"" + text.replacing("\"", with: "\"\"") + "\"" : text
        }
        return ([columns.map(\.name)] + rows.map { $0.map(\.plainText) })
            .map { $0.map(field).joined(separator: String(separator)) + lineEnd }.joined()
    }
}

nonisolated extension JSONValue {
    var plainText: String {
        switch self {
        case .null: ""
        case .string(let text): text
        default: canonicalText
        }
    }
}

extension [ChartSeries] {
    nonisolated var isEmptyChart: Bool { allSatisfy(\.points.isEmpty) }
    /// Counts, such as orders. Their axis has no halves.
    nonisolated var isWhole: Bool { allSatisfy { $0.points.allSatisfy { $0.y == $0.y.rounded() } } }

    /// Every place along the bottom, in the order it reads.
    nonisolated var places: [ChartX] {
        var seen: Set<ChartX> = [], out: [ChartX] = []
        for point in flatMap(\.points) where seen.insert(point.x).inserted { out.append(point.x) }
        return out.contains { if case .label = $0 { true } else { false } } ? out : out.sorted { $0.position < $1.position }
    }

    nonisolated func table(format: ValueFormat) -> TableData {
        let places = places
        let isDate = if case .date = places.first { true } else { false }
        let values = map { Dictionary($0.points.map { ($0.x, $0.y) }, uniquingKeysWith: { $1 }) }
        return TableData(columns: [.init(name: isDate ? String(localized: "Date") : String(localized: "Name"), type: "VARCHAR")] + map { .init(name: $0.name, type: "DOUBLE") },
                         rows: places.map { x in [.string(x.exportText)] + values.map { $0[x].map(JSONValue.number) ?? .null } })
    }
}

nonisolated extension ChartX {
    var position: Double { switch self { case .label: 0; case .date(let date): date.timeIntervalSinceReferenceDate; case .number(let number): number } }

    var text: String {
        switch self {
        case .label(let text): text
        case .number(let number): ValueFormat.number.text(number)
        case .date(let date): date.formatted(isMidnight(date) ? .dateTime.day().month().year() : .dateTime.day().month().hour().minute())
        }
    }

    /// The same in every language, so a spreadsheet reads it.
    var exportText: String {
        guard case .date(let date) = self else { if case .number(let number) = self { return ValueFormat.plain.text(number) }; return text }
        let style = Date.ISO8601FormatStyle(timeZone: .current)
        return isMidnight(date) ? date.formatted(style.year().month().day()) : date.formatted(style)
    }

    private func isMidnight(_ date: Date) -> Bool { Calendar.current.startOfDay(for: date) == date }
}
