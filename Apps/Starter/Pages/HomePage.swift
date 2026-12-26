import ShellCharts
import ShellCore
import ShellUI
import StarterCore
import SwiftUI

struct HomePage: View {
    @Environment(AppModel.self) private var model
    @Environment(Library.self) private var library

    var body: some View {
        if library.isLoaded { content } else { WaitingForRecords() }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let palette = model.activeShortcuts[ShellCommandID.palette] {
                    TipCard("palette", "**Tip.** Press \(palette.display) to search pages, commands and records.")
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("Home").font(.title.bold()).accessibilityAddTraits(.isHeader)
                    Text(Date.now, format: .dateTime.weekday(.wide).day().month(.wide)).foregroundStyle(.secondary)
                }
                tiles
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12, alignment: .top)], alignment: .leading, spacing: 12) {
                    if !library.isEmpty { ChartCard(BarChart("Added in the last 6 weeks", series: library.added(.sixWeeks))) }
                    FirstStepsList()
                }
                RecentItems()
            }
            .padding(24)
            .frame(maxWidth: 1100, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .task {
            await library.refreshTables()
            await library.checkAIStep(model)
        }
    }

    private var tiles: some View {
        let open = library.projects.filter { $0.status != .done }, waiting = open.count { $0.status == .waiting }
        let problems = model.connections.count { $0.status != .connected }
        return LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
            StatTile("Open projects", value: open.count.formatted(), detail: waiting == 0 ? nil : String(localized: "\(waiting) waiting on you"))
            StatTile("Rows of data", value: library.tables.reduce(0) { $0 + $1.rows }.formatted(.number.notation(.compactName)),
                     detail: library.tables.isEmpty ? nil : String(AttributedString(localized: "In ^[\(library.tables.count) table](inflect: true)").characters))
            StatTile("Connections", value: model.connections.count.formatted(),
                     detail: model.connections.isEmpty ? nil : problems == 0 ? String(localized: "All working") : problems == 1 ? String(localized: "1 needs attention") : String(localized: "\(problems) need attention"))
        }
    }
}

private struct RecentItems: View {
    @Environment(Library.self) private var library
    @Environment(WindowModel.self) private var window

    var body: some View {
        let recent = (library.projects.map { ($0.updatedAt, $0.searchResult) } + library.notes.map { ($0.updatedAt, $0.searchResult) }).sorted { $0.0 > $1.0 }.prefix(6)
        if !recent.isEmpty {
            Text("Recent").font(.headline).accessibilityAddTraits(.isHeader)
            GroupBox {
                VStack(spacing: 0) {
                    ForEach(Array(recent.enumerated()), id: \.element.1.id) { index, item in
                        if index > 0 { Divider() }
                        Button { window.go(item.1.route) } label: {
                            HStack {
                                Label { Text(verbatim: item.1.title).lineLimit(1) } icon: { Image(systemName: item.1.symbol).foregroundStyle(.tint).frame(width: 20) }
                                Spacer()
                                Text(verbatim: item.1.subtitle).foregroundStyle(.secondary)
                                Text(item.0.formatted(.relative(presentation: .named))).foregroundStyle(.secondary).frame(width: 110, alignment: .trailing)
                            }
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 8)
            }
        }
    }
}

extension Library {
    var isEmpty: Bool { projects.isEmpty && notes.isEmpty }

    /// New projects and notes per day, week or month.
    func added(_ period: ReportPeriod) -> [ChartSeries] {
        [(String(localized: "Projects"), projects.map(\.createdAt)), (String(localized: "Notes"), notes.map(\.createdAt))].map { name, dates in
            ChartSeries(name, period.counts(dates).map { ChartPoint(.label(period.label($0.start)), Double($0.count)) })
        }
    }
}

extension ReportPeriod {
    func label(_ start: Date) -> String {
        start.formatted(self == .year ? .dateTime.month(.abbreviated) : self == .week ? .dateTime.weekday(.abbreviated) : .dateTime.day().month(.abbreviated))
    }
}
