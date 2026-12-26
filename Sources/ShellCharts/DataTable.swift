import ShellCore
import SwiftUI

/// Rows and columns in a native table: sort by clicking a header, select rows and copy them into a spreadsheet.
public struct DataTable: View, Exportable {
    private let title: LocalizedStringResource
    private let data: TableData
    private let formats: [String: ValueFormat]
    private let fitsContent: Bool
    @State private var order: [ColumnOrder] = []
    @State private var selection: Set<Int> = []

    /// `formats` go by column name. With `fitsContent` the table is as tall as its rows, for a short table on a scrolling page.
    public init(_ title: LocalizedStringResource, _ data: TableData, formats: [String: ValueFormat] = [:], fitsContent: Bool = false) {
        self.title = title; self.data = data; self.formats = formats; self.fitsContent = fitsContent
    }

    public var part: ExportPart { ExportPart(title: title, table: data, formats: formats) }

    private struct Row: Identifiable { let id: Int; let values: [JSONValue] }

    public var body: some View {
        if data.columns.isEmpty {
            ContentUnavailableView("No data yet", systemImage: "tablecells")
        } else {
            Table(of: Row.self, selection: $selection, sortOrder: Binding(get: { order.map(RowOrder.init) }, set: { order = $0.map(\.column) })) {
                TableColumnForEach(data.columns.indices, id: \.self) { index in
                    let isNumber = data.isNumber(index)
                    TableColumn(Text(verbatim: data.columns[index].name), sortUsing: RowOrder(column: ColumnOrder(index: index, isNumber: isNumber))) { row in
                        CellText(value: row.values.indices.contains(index) ? row.values[index] : .null, format: Self.format(data.columns[index].name, formats))
                    }
                    .width(min: 60, ideal: isNumber ? 100 : 160)
                    .alignment(isNumber ? .trailing : .leading)
                }
            } rows: {
                ForEach(rows) { TableRow($0) }
            }
            .scrollContentBackground(.hidden)
            .contextMenu(forSelectionType: Int.self) { rows in
                Button("Copy") { copy(rows) }.disabled(rows.isEmpty)
            }
            .onCopyCommand { selection.isEmpty ? [] : [NSItemProvider(object: text(selection) as NSString)] }
            .accessibilityLabel(Text(title))
            .scrollDisabled(fitsContent)
            .frame(height: fitsContent ? 43 + 24 * CGFloat(data.rows.count) : nil)
            // Scroll bars that lie over the table would cover the last column and the last row at the end.
            .safeAreaPadding([.trailing, .bottom], !fitsContent && NSScroller.preferredScrollerStyle == .overlay ? 12 : 0)
        }
    }

    private var rows: [Row] {
        let all = data.rows.enumerated().map { Row(id: $0.offset, values: $0.element) }
        guard let first = order.first, data.columns.indices.contains(first.index) else { return all }
        return all.sorted { a, b in
            let result = first.compare(a.values, b.values)
            return result == .orderedSame ? a.id < b.id : result == .orderedAscending
        }
    }

    private func text(_ ids: Set<Int>) -> String { data.tabbed(rows.filter { ids.contains($0.id) }.map(\.values)) }
    private func copy(_ ids: Set<Int>) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text(ids), forType: .string)
    }

    /// Groups thousands, except where a number is a name: ids, years, codes.
    static func format(_ column: String, _ formats: [String: ValueFormat]) -> ValueFormat {
        formats[column] ?? (column.contains(/(?i)(^|_|\b)(id|year|code|zip|phone)$/) ? .plain : .number)
    }

    private struct RowOrder: SortComparator {
        var column: ColumnOrder
        var order: SortOrder { get { column.order } set { column.order = newValue } }
        nonisolated func compare(_ a: Row, _ b: Row) -> ComparisonResult { column.compare(a.values, b.values) }
    }
}

nonisolated struct ColumnOrder: Hashable, Sendable {
    var index: Int
    var isNumber: Bool
    var order = SortOrder.forward

    /// Empty values stay at the end in both directions.
    func compare(_ a: [JSONValue], _ b: [JSONValue]) -> ComparisonResult {
        let left = a.indices.contains(index) ? a[index] : .null, right = b.indices.contains(index) ? b[index] : .null
        if left == right { return .orderedSame }
        if left == .null { return .orderedDescending }
        if right == .null { return .orderedAscending }
        let result: ComparisonResult = if let x = number(left), let y = number(right) { x < y ? .orderedAscending : x > y ? .orderedDescending : .orderedSame }
            else { left.plainText.localizedStandardCompare(right.plainText) }
        return order == .forward ? result : result == .orderedAscending ? .orderedDescending : result == .orderedDescending ? .orderedAscending : .orderedSame
    }

    /// Numbers too long for a Double arrive as text.
    private func number(_ value: JSONValue) -> Decimal? {
        if let number = value.numberValue { return Decimal(number) }
        return isNumber ? value.stringValue.flatMap { Decimal(string: $0, locale: Locale(identifier: "en_US_POSIX")) } : nil
    }
}

struct CellText: View {
    let value: JSONValue
    let format: ValueFormat

    var body: some View {
        switch value {
        case .null: Text(verbatim: "—").foregroundStyle(.tertiary).accessibilityLabel("Empty")
        case .number(let number): Text(verbatim: format.text(number)).monospacedDigit().lineLimit(1)
        case .bool(let value): value ? Text("Yes") : Text("No")
        default: Text(verbatim: value.plainText.prefix(500).split(whereSeparator: \.isNewline).joined(separator: " ")).lineLimit(1)
        }
    }
}
