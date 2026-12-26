import Charts
import ShellCore
import SwiftUI

/// Bars on top of each other, for parts of a whole. Use it for values of zero and more.
public struct StackedBarChart: View, Exportable {
    private let chart: StackedChart
    public init(_ title: LocalizedStringResource, series: [ChartSeries], format: ValueFormat = .number) {
        chart = StackedChart(title: title, series: series, format: format, isBar: true)
    }
    public var body: some View { chart }
    public var part: ExportPart { chart.part }
}

/// Filled lines on top of each other over time, for how a whole and its parts change. Use it for values of zero and more.
public struct AreaChart: View, Exportable {
    private let chart: StackedChart
    public init(_ title: LocalizedStringResource, series: [ChartSeries], format: ValueFormat = .number) {
        chart = StackedChart(title: title, series: series, format: format, isBar: false)
    }
    public var body: some View { chart }
    public var part: ExportPart { chart.part }
}

/// A whole in at most eight parts, the largest first. The rest become one part. Values below zero have no place in it and are left out.
public struct PieChart: View, Exportable {
    private let title: LocalizedStringResource
    private let slices: [ChartPoint]
    private let format: ValueFormat
    @State private var angle: Double?
    @Environment(\.colorScheme) private var scheme

    public init(_ title: LocalizedStringResource, slices: [ChartPoint], format: ValueFormat = .number) {
        self.title = title; self.format = format; self.slices = Self.parts(slices)
    }

    nonisolated static func parts(_ points: [ChartPoint]) -> [ChartPoint] {
        let sorted = points.filter { $0.y > 0 }.sorted { $0.y > $1.y }
        guard sorted.count > 8 else { return sorted }
        var rest = String(localized: "Other")
        while sorted.prefix(7).contains(where: { $0.x.text == rest }) { rest += " " }
        return sorted.prefix(7) + [ChartPoint(.label(rest), sorted.dropFirst(7).reduce(0) { $0 + $1.y })]
    }

    private var total: Double { slices.reduce(0) { $0 + $1.y } }
    private var series: [ChartSeries] { [ChartSeries(String(localized: "Value"), slices)] }
    private var selected: ChartPoint? {
        guard var left = angle else { return nil }
        for slice in slices { left -= slice.y; if left <= 0 { return slice } }
        return nil
    }

    public var part: ExportPart { ExportPart(title: title, table: series.table(format: format), chart: AnyView(self)) }

    public var body: some View {
        if slices.isEmpty {
            ContentUnavailableView("No data yet", systemImage: "chart.pie")
        } else {
            HStack(spacing: 24) {
                Chart(slices, id: \.x) { slice in
                    SectorMark(angle: .value(Text("Value"), slice.y), innerRadius: .ratio(0.6), angularInset: 1)
                        .cornerRadius(3)
                        .foregroundStyle(by: .value(Text("Name"), slice.x.text))
                        .opacity(selected == nil || selected == slice ? 1 : 0.5)
                }
                .chartForegroundStyleScale(domain: slices.map(\.x.text), range: slices.indices.map { ChartPalette.color($0, dark: scheme == .dark) })
                .chartLegend(.hidden)
                .chartAngleSelection(value: $angle)
                .chartBackground { _ in
                    VStack {
                        Text(verbatim: format.text(selected?.y ?? total)).font(.title2.weight(.semibold)).monospacedDigit()
                        Text(verbatim: selected?.x.text ?? String(localized: "Total")).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .accessibilityHidden(true)
                }
                .frame(minWidth: 160, maxWidth: 420)
                // The values stand beside the ring, so nobody has to compare angles.
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    ForEach(Array(slices.enumerated()), id: \.element.x) { index, slice in
                        GridRow {
                            Circle().fill(ChartPalette.color(index, dark: scheme == .dark)).frame(width: 8, height: 8)
                            Text(verbatim: slice.x.text).lineLimit(1)
                            Text(verbatim: format.text(slice.y)).monospacedDigit().gridColumnAlignment(.trailing)
                            Text(verbatim: (slice.y / total).formatted(.percent.precision(.fractionLength(0...1)))).monospacedDigit().foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                        }
                    }
                }
                .frame(maxWidth: 360)
                .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text(title))
            .accessibilityChartDescriptor(Descriptor(title: String(localized: title), series: series, format: format, isBar: true))
        }
    }
}

private struct StackedChart: View {
    let title: LocalizedStringResource
    let series: [ChartSeries]
    let format: ValueFormat
    let isBar: Bool
    @State private var hovered: ChartX?
    @Environment(\.colorScheme) private var scheme

    /// Swift Charts stacks by place, so every series has a value at every place.
    init(title: LocalizedStringResource, series: [ChartSeries], format: ValueFormat, isBar: Bool) {
        self.title = title; self.format = format; self.isBar = isBar
        let places = series.places
        self.series = places.isEmpty ? series : series.map { one in
            let values = Dictionary(one.points.map { ($0.x, $0.y) }, uniquingKeysWith: { $1 })
            return ChartSeries(one.name, places.map { ChartPoint($0, values[$0] ?? 0) })
        }
    }

    var part: ExportPart { ExportPart(title: title, table: series.table(format: format), chart: AnyView(self)) }
    private var unit: Calendar.Component { SeriesChart.unit(series.places) }

    var body: some View {
        if series.isEmptyChart {
            ContentUnavailableView("No data yet", systemImage: isBar ? "chart.bar.xaxis" : "chart.xyaxis.line")
        } else {
            Chart {
                ForEach(series) { one in
                    ForEach(one.points, id: \.x) { point in
                        if isBar { bar(point).foregroundStyle(by: .value(Text("Series"), one.name)).opacity(hovered == nil || hovered == point.x ? 1 : 0.5) }
                        else { area(point, one.name).foregroundStyle(by: .value(Text("Series"), one.name)).opacity(0.85) }
                    }
                }
                if let hovered {
                    rule(hovered).foregroundStyle(isBar ? AnyShapeStyle(.clear) : AnyShapeStyle(.tertiary)).lineStyle(StrokeStyle(lineWidth: 1))
                        .annotation(position: .top, spacing: 0, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) { values(at: hovered) }
                }
            }
            .chartForegroundStyleScale(domain: series.map(\.name), range: series.indices.map { ChartPalette.color($0, dark: scheme == .dark) })
            .chartLegend(.visible)
            .chartYAxis {
                AxisMarks(position: .leading, values: series.isWhole && format != .percent ? .automatic(minimumStride: 1) : .automatic) { value in
                    AxisGridLine()
                    AxisValueLabel { if let number = value.as(Double.self) { Text(verbatim: format.axisText(number)) } }
                }
            }
            .chartXAxis { AxisMarks { _ in AxisValueLabel(centered: isBar ? nil : false) } }
            .chartOverlay { proxy in
                GeometryReader { space in
                    Color.clear.contentShape(Rectangle()).onContinuousHover { phase in
                        guard case .active(let location) = phase, let frame = proxy.plotFrame.map({ space[$0] }), frame.contains(location) else { hovered = nil; return }
                        let place = nearest(to: location.x - frame.minX, proxy)
                        if hovered != place { hovered = place }
                    }
                }
            }
            .accessibilityLabel(Text(title))
            .accessibilityChartDescriptor(Descriptor(title: String(localized: title), series: series, format: format, isBar: isBar))
        }
    }

    private func y(_ point: ChartPoint) -> PlottableValue<Double> { .value(Text("Value"), point.y) }

    private func bar(_ point: ChartPoint) -> BarMark {
        switch point.x {
        case .label(let text): BarMark(x: .value(Text("Name"), text), y: y(point), width: .ratio(0.6))
        case .date(let date): BarMark(x: .value(Text("Date"), date, unit: unit), y: y(point), width: .ratio(0.6))
        case .number(let number): BarMark(x: .value(Text("Name"), number), y: y(point), width: .automatic)
        }
    }

    private func area(_ point: ChartPoint, _ name: String) -> AreaMark {
        let series: PlottableValue<String> = .value(Text("Series"), name)
        return switch point.x {
        case .label(let text): AreaMark(x: .value(Text("Name"), text), y: y(point), series: series)
        case .date(let date): AreaMark(x: .value(Text("Date"), date), y: y(point), series: series)
        case .number(let number): AreaMark(x: .value(Text("Name"), number), y: y(point), series: series)
        }
    }

    private func rule(_ x: ChartX) -> RuleMark {
        switch x {
        case .label(let text): RuleMark(x: .value(Text("Name"), text))
        case .date(let date): isBar ? RuleMark(x: .value(Text("Date"), date, unit: unit)) : RuleMark(x: .value(Text("Date"), date))
        case .number(let number): RuleMark(x: .value(Text("Name"), number))
        }
    }

    private func nearest(to x: CGFloat, _ proxy: ChartProxy) -> ChartX? {
        let places = series.places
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
        Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 3) {
            Text(verbatim: x.text).foregroundStyle(.secondary)
            ForEach(Array(series.enumerated()), id: \.element.id) { index, one in
                if let point = one.points.first(where: { $0.x == x }), point.y != 0 {
                    GridRow {
                        Circle().fill(ChartPalette.color(index, dark: scheme == .dark)).frame(width: 8, height: 8)
                        Text(verbatim: one.name)
                        Text(verbatim: format.text(point.y)).fontWeight(.semibold).monospacedDigit().gridColumnAlignment(.trailing)
                    }
                }
            }
            GridRow {
                Color.clear.frame(width: 8, height: 1)
                Text("Total")
                Text(verbatim: format.text(series.reduce(0) { $0 + ($1.points.first { $0.x == x }?.y ?? 0) })).fontWeight(.semibold).monospacedDigit()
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
