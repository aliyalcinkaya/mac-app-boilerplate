import ShellCharts
import ShellCore
import ShellSidebar
import ShellTesting
import SwiftUI
import Testing
@testable import ShellUI

/// The main pages and parts in light and dark, against the pictures in References.
@MainActor @Suite(.serialized, .enabled(if: Snapshot.canCompare, Snapshot.whySkipped)) struct SnapshotTests {
    enum Shot: String, CaseIterable {
        case frame, compact = "frame-compact", palette, home, states, charts, table, chat, approval, connections, connect
        case settings, waiting, ai = "settings-ai", list = "list-detail"
        case firstRun = "first-run", update, capture
    }

    @Test(arguments: Shot.allCases, [false, true]) func looksTheSame(_ shot: Shot, dark: Bool) async throws {
        let app = try sample(), window = WindowModel(threadID: "revenue")
        // The Mac's own accent color and whatever runs the tests must not decide the outcome.
        app.settings.accent = .blue
        NSApplication.shared.applicationIconImage = NSImage(systemSymbolName: "app", accessibilityDescription: nil)
        app.start()
        defer { app.stop() }
        func check(_ width: Double, _ height: Double, _ view: some View) async throws {
            try await Snapshot.check(shot.rawValue + (dark ? "-dark" : ""), CGSize(width: width, height: height), dark: dark,
                                     view.tint(app.accentColor).environment(app).environment(window))
        }
        switch shot {
        case .frame:
            app.settings.chatVisible = true
            try await check(1160, 420, ShellRootView(frame: WindowFrame(app: app)))
        case .compact:
            app.settings.chatVisible = false; app.settings.sidebarCompact = true
            try await check(640, 300, ShellRootView(frame: WindowFrame(app: app)))
        case .palette: try await check(620, 480, CommandPalette())
        case .home:
            try await check(640, 380, VStack(alignment: .leading, spacing: 14) {
                HStack { StatTile("Orders", value: "1,204", detail: "Up 6% on last month"); StatTile("Open projects", value: "4") }
                TipCard("tip", "Press **⌘K** to go anywhere.")
                UpdateBanner()
                FirstStepsList()
            }.padding(20))
        case .states:
            (app.services.network as? FakeNetwork)?.isOnline = false
            try await check(720, 460, VStack(spacing: 0) {
                OfflineBanner()
                HStack(spacing: 0) {
                    LoadingState()
                    VStack {
                        EmptyState("No projects yet", symbol: "folder", message: "Projects keep notes and files together.", actionTitle: "New Project") {}
                        ErrorState(ShellError(.signInExpired, "The sign-in has expired.", recovery: "Sign in again to go on.")) {}
                    }
                }
            })
        case .charts:
            let series = [ChartSeries("Shop", ["Q1": 1200, "Q2": 1500, "Q3": 1100, "Q4": 1900]), ChartSeries("Services", ["Q1": 700, "Q2": 650, "Q3": 900, "Q4": 1000])]
            try await check(720, 280, HStack { ChartCard(BarChart("Orders by quarter", series: series)); ChartCard(LineChart("Orders over time", series: series)) }.padding(16))
        case .table:
            let rows = (1...6).map { [JSONValue.string("Project \($0)"), .string(["Sydney", "Berlin", "Austin"][$0 % 3]), .number(Double($0 * 1_250))] }
            let columns = [("Project", "VARCHAR"), ("City", "VARCHAR"), ("Orders", "DOUBLE")].map { TableInfo.Column(name: $0.0, type: $0.1) }
            try await check(520, 240, DataTable("Projects", TableData(columns: columns, rows: rows)).padding(12))
        case .chat: try await check(360, 420, ChatPane())
        case .approval: try await check(380, 380, VStack(spacing: 12) {
            ForEach([Approval.State.pending, .approved, .rejected], id: \.self) { ApprovalCard(approval: approval($0)) }
        }.padding(16))
        case .connections: try await check(760, 520, ConnectionsPage())
        case .connect: try await check(540, 640, ConnectSheet(connectorID: "warehouse"))
        case .waiting:
            app.settings.chatVisible = false
            app.jobs.run("Import orders.csv", route: Route("projects")) { _ in throw ShellError(.failed, "The file ended early.") }
            for id in ["a", "b"] { try app.services.store.save(Approval(id: id, tool: "sync_connection", summary: "Sync Example CRM now", arguments: [:], requestedBy: "Codex")) }
            #expect(await eventually { app.pendingApprovals.count == 2 && app.failedJobs.count == 1 })
            try await check(900, 420, ShellRootView(frame: WindowFrame(app: app)))
        case .settings:
            window.go(Route("settings", item: "general"))
            try await check(720, 420, SettingsPage())
        case .ai:
            window.go(Route("settings", item: "ai"))
            try await check(720, 420, SettingsPage())
        case .list:
            try await check(600, 260, ListDetailPage("list", label: "Projects", sections: [ListSection("all", title: "Open", items: Sample.searchResults)], selection: .constant(["project-1"])) {
                Label($0.title, systemImage: $0.symbol)
            } detail: { Text(verbatim: $0.title).font(.title) } menu: { _ in EmptyView() })
        case .firstRun: try await check(560, 440, FirstRunView())
        case .update: try await check(440, 420, UpdateSheet())
        case .capture: try await check(480, 140, QuickCaptureView(save: { _ in true }, cancel: {}))
        }
    }

    /// Dates count back from now in whole days, so "2 days ago" reads the same on every run.
    private func sample() throws -> AppModel {
        func days(_ count: Double) -> Date { .now.addingTimeInterval(-count * 86_400 - 60) }
        let store = InMemoryStore()
        for (i, var connection) in Sample.connections.enumerated() { connection.lastSyncedAt = days(Double(i + 2)); try store.save(connection) }
        for (i, var thread) in Sample.threads.enumerated() { thread.createdAt = days(Double(i + 2)); thread.updatedAt = thread.createdAt; try store.save(thread) }
        try Sample.messages.forEach(store.save)
        let step = FirstStep("connect", title: "Connect a service", detail: "Ticks itself once something is connected.", isDone: { _ in false }) { _, _ in }
        return frameApp(store: store, steps: [step]) {
            $0.warehouse = InMemoryWarehouse(tables: Sample.tables)
            $0.connections = FakeConnections(connectors: [FakeConnector(), FakeFormConnector()], store: store)
            $0.runtimes = [FakeRuntime(), FakeRuntime(id: "apple", name: "Apple Intelligence", status: .unavailable(
                reason: "Apple Intelligence is turned off. Turn it on in System Settings.", settings: URL(string: "x-apple.systempreferences:")))]
            $0.updates = FakeUpdates(state: .available(UpdateInfo(version: "1.3.0", notes: "- Faster start\n- Smaller fixes")))
        }
    }

    private func approval(_ state: Approval.State) -> Approval {
        var approval = Sample.approval(id: state.rawValue)
        approval.createdAt = .now.addingTimeInterval(30); approval.state = state; approval.decidedAt = state == .pending ? nil : .now
        return approval
    }
}
