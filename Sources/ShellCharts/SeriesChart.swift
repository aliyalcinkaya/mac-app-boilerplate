import Charts
import ShellCore
import SwiftUI

/// Bars side by side per place. One series follows the app's accent; several use fixed colors.
public struct BarChart: View, Exportable {
    private let chart: SeriesChart
    public init(_ title: LocalizedStringResource, series: [ChartSeries], format: ValueFormat = .number) {
        chart = SeriesChart(title: title, series: series, format: format, isBar: true)
    }
    public var body: some View { chart }
    public var part: ExportPart { chart.part }
}

/// Lines over time or a number, one per series.
public struct LineChart: View, Exportable {
    private let chart: SeriesChart
    public init(_ title: LocalizedStringResource, series: [ChartSeries], format: ValueFormat = .number) {
        chart = SeriesChart(title: title, series: series, format: format, isBar: false)
    }
    public var body: some View { chart }
    public var part: ExportPart { chart.part }
}

/// Eight colors in a fixed order that keeps neighbors apart for color-blind readers, in light and in dark.
/// Checked for color-blind and normal vision distance; more series than this turn gray and are told apart by name.
enum ChartPalette {
    static let light: [UInt32] = [0x257DE0, 0xF47230, 0x00B894, 0xF2A600, 0xEE7FAC, 0x008A17, 0x6A4CE2, 0xEC4647]
    static let dark: [UInt32] = [0x338CED, 0xE76624, 0x00A888, 0xD28E05, 0xE24D8B, 0x0AAC23, 0x9887EF, 0xEB6263]

    static func color(_ index: Int, dark isDark: Bool) -> Color {
        let colors = isDark ? dark : light
        guard index < colors.count else { return .gray }
        let hex = colors[index]
        return Color(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

struct SeriesChart: View {
    let title: LocalizedStringResource
    let series: [ChartSeries]
    let format: ValueFormat
    let isBar: Bool
    @State private var hovered: ChartX?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var part: ExportPart { ExportPart(title: title, table: series.table(format: format), chart: AnyView(self)) }

    private var isSingle: Bool { series.count == 1 }
    private var showsSymbols: Bool { !isSingle && series.allSatisfy { $0.points.count <= 30 } }

    var body: some View {
        if series.isEmptyChart {
            ContentUnavailableView("No data yet", systemImage: isBar ? "chart.bar" : "chart.xyaxis.line")
        } else {
            let places = series.places
            Chart {
                ForEach(Array(series.enumerated()), id: \.element.id) { index, one in
                    ForEach(one.points, id: \.x) { point in
                        if isBar { bar(point, one, isLast: point.x == places.last) } else { line(point, one) }
                    }
                    if !isBar, !showsSymbols, let last = one.points.max(by: { $0.x.position < $1.x.position }) ?? one.points.last {
                        dot(places.first.map { if case .label = $0 { one.points[one.points.count - 1] } else { last } } ?? last, one)
                    }
                }
                if let hovered {
                    rule(hovered)
                        .foregroundStyle(isBar ? AnyShapeStyle(.clear) : AnyShapeStyle(.tertiary))
                        .lineStyle(StrokeStyle(lineWidth: 1))
                        .annotation(position: .top, spacing: 0, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) { values(at: hovered) }
                }
            }
            .chartForegroundStyleScale(domain: series.map(\.name), range: series.indices.map { ChartPalette.color($0, dark: scheme == .dark) })
            .chartLegend(isSingle ? .hidden : .visible)
            .chartYAxis {
                AxisMarks(position: .leading, values: series.isWhole && format != .percent ? .automatic(minimumStride: 1) : .automatic) { value in
                    AxisGridLine()
                    AxisValueLabel { if let number = value.as(Double.self) { Text(verbatim: format.axisText(number)) } }
                }
            }
            .chartXAxis {
                AxisMarks { _ in AxisValueLabel(centered: isBar ? nil : false) }
            }
            .chartOverlay { proxy in
                GeometryReader { space in
                    Color.clear.contentShape(Rectangle()).onContinuousHover { phase in
                        guard case .active(let location) = phase, let frame = proxy.plotFrame.map({ space[$0] }), frame.contains(location) else { hovered = nil; return }
                        let place = nearest(to: location.x - frame.minX, proxy, places)
                        if hovered != place { hovered = place }
                    }
                }
            }
            .accessibilityLabel(Text(title))
            .accessibilityChartDescriptor(Descriptor(title: String(localized: title), series: series, format: format, isBar: isBar))
        }
    }

    // MARK: Marks

    private func y(_ value: Double) -> PlottableValue<Double> { .value(Text("Value"), value) }
    private var unit: Calendar.Component { Self.unit(series.places) }

    /// How wide a bar for a date is: the smallest step between two dates.
    static func unit(_ places: [ChartX]) -> Calendar.Component {
        let gap = zip(places.dropFirst(), places).map { $0.position - $1.position }.min() ?? 86_400
        return switch gap { case ..<60: .second; case ..<3_600: .minute; case ..<82_800: .hour; case ..<600_000: .day; case ..<2_400_000: .weekOfYear; case ..<31_000_000: .month; default: .year }
    }

    @ChartContentBuilder private func bar(_ point: ChartPoint, _ one: ChartSeries, isLast: Bool) -> some ChartContent {
        // Over time the newest bar stands out; the last name in a list is no more than the others. Under the pointer, that bar does.
        let isDate = if case .date = point.x { true } else { false }
        let isStrong = contrast == .increased || point.x == hovered || hovered == nil && (!isSingle || !isDate || isLast)
        let mark = switch point.x {
        case .label(let text): BarMark(x: .value(Text("Name"), text), y: y(point.y), width: .ratio(0.6))
        case .date(let date): BarMark(x: .value(Text("Date"), date, unit: unit), y: y(point.y), width: .ratio(0.6))
        case .number(let number): BarMark(x: .value(Text("Name"), number), y: y(point.y), width: .automatic)
        }
        if isSingle {
            mark.cornerRadius(4).foregroundStyle(.tint).opacity(isStrong ? 1 : 0.5)
        } else {
            mark.cornerRadius(3).foregroundStyle(by: .value(Text("Series"), one.name)).position(by: .value(Text("Series"), one.name)).opacity(isStrong ? 1 : 0.5)
        }
    }

    @ChartContentBuilder private func line(_ point: ChartPoint, _ one: ChartSeries) -> some ChartContent {
        let mark = switch point.x {
        case .label(let text): LineMark(x: .value(Text("Name"), text), y: y(point.y), series: .value(Text("Series"), one.name))
        case .date(let date): LineMark(x: .value(Text("Date"), date), y: y(point.y), series: .value(Text("Series"), one.name))
        case .number(let number): LineMark(x: .value(Text("Name"), number), y: y(point.y), series: .value(Text("Series"), one.name))
        }
        let stroke = StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
        if isSingle {
            area(point).foregroundStyle(.tint.opacity(0.1))
            mark.lineStyle(stroke).foregroundStyle(.tint)
        } else if showsSymbols {
            mark.lineStyle(stroke).foregroundStyle(by: .value(Text("Series"), one.name)).symbol(by: .value(Text("Series"), one.name))
        } else {
            mark.lineStyle(stroke).foregroundStyle(by: .value(Text("Series"), one.name))
        }
    }

    private func area(_ point: ChartPoint) -> AreaMark {
        switch point.x {
        case .label(let text): AreaMark(x: .value(Text("Name"), text), y: y(point.y))
        case .date(let date): AreaMark(x: .value(Text("Date"), date), y: y(point.y))
        case .number(let number): AreaMark(x: .value(Text("Name"), number), y: y(point.y))
        }
    }

    @ChartContentBuilder private func dot(_ point: ChartPoint, _ one: ChartSeries) -> some ChartContent {
        let mark = switch point.x {
        case .label(let text): PointMark(x: .value(Text("Name"), text), y: y(point.y))
        case .date(let date): PointMark(x: .value(Text("Date"), date), y: y(point.y))
        case .number(let number): PointMark(x: .value(Text("Name"), number), y: y(point.y))
        }
        if isSingle { mark.symbolSize(50).foregroundStyle(.tint) }
        else { mark.symbolSize(60).foregroundStyle(by: .value(Text("Series"), one.name)).symbol(by: .value(Text("Series"), one.name)) }
    }

    private func rule(_ x: ChartX) -> RuleMark {
        switch x {
        case .label(let text): RuleMark(x: .value(Text("Name"), text))
        case .date(let date): isBar ? RuleMark(x: .value(Text("Date"), date, unit: unit)) : RuleMark(x: .value(Text("Date"), date))
        case .number(let number): RuleMark(x: .value(Text("Name"), number))
        }
    }

    // MARK: Hover

    private func nearest(to x: CGFloat, _ proxy: ChartProxy, _ places: [ChartX]) -> ChartX? {
        switch places.first {
        case .label: return proxy.value(atX: x, as: String.self).map(ChartX.label)
        case .date:
            guard let date = proxy.value(atX: x, as: Date.self) else { return nil }
            if isBar, let found = places.last(where: { if case .date(let d) = $0 { Calendar.current.isDate(d, equalTo: date, toGranularity: unit) } else { false } }) { return found }
            return places.min { abs($0.position - ChartX.date(date).position) < abs($1.position - ChartX.date(date).position) }
        case .number:
            guard let number = proxy.value(atX: x, as: Double.self) else { return nil }
            return places.min { abs($0.position - number) < abs($1.position - number) }
        case nil: return nil
        }
    }

    private func values(at x: ChartX) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: x.text).foregroundStyle(.secondary)
            ForEach(Array(series.enumerated()), id: \.element.id) { index, one in
                if let point = one.points.last(where: { $0.x == x }) {
                    HStack(spacing: 6) {
                        if !isSingle {
                            Circle().fill(ChartPalette.color(index, dark: scheme == .dark)).frame(width: 8, height: 8)
                            Text(verbatim: one.name)
                            Spacer(minLength: 8)
                        }
                        Text(verbatim: format.text(point.y)).fontWeight(.semibold).monospacedDigit()
                    }
                }
            }
        }
        .font(.callout)
        .fixedSize()
        .padding(8)
        .background(.regularMaterial, in: .rect(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.separator) }
        .accessibilityHidden(true)
    }
}

/// Lets VoiceOver play the chart as sound and read each value.
struct Descriptor: AXChartDescriptorRepresentable {
    let title: String
    let series: [ChartSeries]
    let format: ValueFormat
    let isBar: Bool

    func makeChartDescriptor() -> AXChartDescriptor {
        let places = series.places, values = series.flatMap(\.points).map(\.y), format = format
        let isLabel = if case .label = places.first { true } else { false }
        let isDate = if case .date = places.first { true } else { false }
        let positions = places.map(\.position)
        let x: any AXDataAxisDescriptor = isLabel
            ? AXCategoricalDataAxisDescriptor(title: String(localized: "Name"), categoryOrder: places.map(\.text))
            : AXNumericDataAxisDescriptor(title: isDate ? String(localized: "Date") : String(localized: "Name"), range: (positions.min() ?? 0)...(positions.max() ?? 0), gridlinePositions: []) {
                isDate ? ChartX.date(Date(timeIntervalSinceReferenceDate: $0)).text : ChartX.number($0).text
            }
        let y = AXNumericDataAxisDescriptor(title: String(localized: "Value"), range: min(0, values.min() ?? 0)...max(0, values.max() ?? 0), gridlinePositions: []) { format.text($0) }
        var summary: String?
        if let low = values.min(), let high = values.max() {
            summary = String(localized: "From \(format.text(low)) to \(format.text(high)).")
        }
        return AXChartDescriptor(title: title, summary: summary, xAxis: x, yAxis: y, additionalAxes: [], series: series.map { one in
            AXDataSeriesDescriptor(name: one.name, isContinuous: !isBar, dataPoints: one.points.map {
                isLabel ? AXDataPoint(x: $0.x.text, y: $0.y) : AXDataPoint(x: $0.x.position, y: $0.y)
            })
        })
    }
}
