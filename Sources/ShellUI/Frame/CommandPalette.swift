import ShellCore
import SwiftUI

/// One box for pages, commands and records. Type, move with the arrows, press Return.
struct CommandPalette: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window
    @State private var query = ""
    @State private var records = Found()
    @State private var selection: String?
    @FocusState private var focused: Bool

    struct Row: Identifiable {
        var id: String
        var title: String
        var detail: String
        var symbol: String
        var run: @MainActor () -> Void
    }

    /// Records with the words they answer. Until the search for new words ends, the old records are not shown: Return would open one of them.
    struct Found {
        var words = ""
        var records: [SearchResult] = []
        func answer(to words: String) -> [SearchResult]? { words.isEmpty ? [] : words == self.words ? records : nil }
    }

    static func commandRows(_ app: AppModel, _ window: WindowModel, query: String) -> [Row] {
        let shortcuts = app.activeShortcuts
        let pages = app.commands.filter { $0.id.hasPrefix("page.") }, others = app.commands.filter { !$0.id.hasPrefix("page.") }
        let rows = (pages + others).filter { $0.id != ShellCommandID.palette && app.canRun($0, in: window) }.map { command in
            Row(id: "command:" + command.id, title: String(localized: command.title), detail: shortcuts[command.id]?.display ?? "",
                symbol: command.symbol) { app.run(command, in: window) }
        }
        let sections = query.isEmpty ? [] : SettingsSection.groups(for: app).joined().map { section in
            Row(id: "settings:" + section.id, title: String(localized: "\(String(localized: section.title)) settings"),
                detail: String(localized: "Settings"), symbol: section.symbol) { window.go(Route(ShellPageID.settings, item: section.id)) }
        }
        return SearchMatch.filter(rows + sections, query, title: \.title)
    }

    var body: some View {
        let words = query.trimmingCharacters(in: .whitespaces)
        let commands = Self.commandRows(app, window, query: words)
        let answer = records.answer(to: words), searching = answer == nil
        let found = (answer ?? []).map { record in
            Row(id: "record:" + record.id, title: record.title, detail: record.subtitle, symbol: record.symbol) { window.go(record.route) }
        }
        let rows = commands + found
        let selected = rows.first { $0.id == selection } ?? rows.first
        ZStack(alignment: .top) {
            Color.black.opacity(0.12).ignoresSafeArea().onTapGesture(perform: close).accessibilityHidden(true)
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("Search pages, commands and records", text: $query)
                        .textFieldStyle(.plain)
                        .font(.title3)
                        .focused($focused)
                        .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                            move(press.key == .downArrow ? 1 : -1, in: rows, from: selected)
                            return .handled
                        }
                        .onSubmit { if let selected { run(selected) } }
                    if searching { ProgressView().controlSize(.small) }
                }
                .padding(14)
                Divider()
                if rows.isEmpty {
                    Text(searching ? "Searching…" : "No match").foregroundStyle(.secondary).padding(20)
                } else {
                    ScrollViewReader { scroll in
                        List(selection: Binding(get: { selected?.id }, set: { selection = $0 })) {
                            ForEach(commands) { row($0) }
                            if !found.isEmpty { Section("Records") { ForEach(found) { row($0) } } }
                        }
                        // New words make a new list; updating rows in place trips a warning in the system table.
                        .id(words)
                        .listStyle(.inset)
                        .scrollContentBackground(.hidden)
                        .frame(height: min(360, Double(rows.count) * 32 + (found.isEmpty ? 16 : 72)))
                        .onChange(of: selection) { if let selection { scroll.scrollTo(selection) } }
                    }
                }
            }
            .frame(width: 560)
            .background(.regularMaterial, in: .rect(cornerRadius: 14))
            .clipShape(.rect(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.separator) }
            .shadow(color: .black.opacity(0.2), radius: 20, y: 8)
            .padding(.top, 60)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityLabel("Search")
        }
        .onExitCommand(perform: close)
        .onAppear { focused = true }
        .onChange(of: query) { selection = nil }
        .task(id: words) { await search(words) }
    }

    private func row(_ row: Row) -> some View {
        Button { run(row) } label: {
            HStack(spacing: 8) {
                Image(systemName: row.symbol).foregroundStyle(.secondary).frame(width: 20)
                Text(verbatim: row.title).lineLimit(1)
                Spacer()
                Text(verbatim: row.detail).foregroundStyle(.secondary).lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .frame(height: 24)
        .tag(row.id)
        .id(row.id)
    }

    private func move(_ step: Int, in rows: [Row], from selected: Row?) {
        guard let now = rows.firstIndex(where: { $0.id == selected?.id }) else { return }
        selection = rows[(now + step + rows.count) % rows.count].id
    }

    private func close() { window.paletteOpen = false }

    private func run(_ row: Row) { close(); row.run() }

    private func search(_ words: String) async {
        guard !words.isEmpty else { return }
        // Wait for a pause in the typing.
        guard (try? await Task.sleep(for: .milliseconds(150))) != nil else { return }
        let found = await app.configuration.search(words)
        guard !Task.isCancelled else { return }
        records = Found(words: words, records: found.filter { app.canOpen($0.route) })
    }
}
