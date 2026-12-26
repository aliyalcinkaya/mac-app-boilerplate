import AppKit
import ShellCore
import ShellTesting
import SwiftUI
import Testing
@testable import ShellUI

@MainActor @Suite struct JobsTests {
    private let store = InMemoryStore()

    @Test func whoAskedIsKeptWhenTheAppStartsTheWork() async throws {
        try store.save(Job(id: "j", title: "Sync", state: .queued, request: "sync:1", trigger: .agent))
        let jobs = JobCenter(store: store)
        jobs.run("Sync", id: "j", request: "sync:1") { _ in "" }
        await jobs.waitUntilIdle()
        #expect(try store.jobs(limit: 1).first?.trigger == .agent)
        #expect(jobs.run("Mine") { _ in "" }.trigger == .person)
    }

    /// Lays the panel out. With `SHELL_SNAPSHOTS=<folder>` it also writes pictures there.
    @Test(arguments: [false, true]) func layout(dark: Bool) async throws {
        try store.save(Connection(id: "crm", connectorID: "crm", label: "Example CRM"))
        for i in 0..<30 {
            let state: Job.State = i == 1 ? .failed : i == 2 ? .cancelled : .finished, end = Date.now.addingTimeInterval(-Double(i) * 4000 - 20)
            try store.save(Job(id: "\(i)", title: i % 3 == 0 ? "Sync Example CRM" : "Import orders.csv", state: state, request: "sync:crm",
                               detail: i == 1 ? "The sign-in has expired. Reconnect on the Integrations page." : "1,204 rows", route: Route("integrations"),
                               trigger: i % 4 == 0 ? .agent : .person, startedAt: end.addingTimeInterval(-70), endedAt: end))
        }
        try store.save(Approval(tool: "save_note", summary: "Create the note “Plan”.", arguments: [:], requestedBy: "Codex"))
        let page = ShellPage("integrations", title: "Integrations", symbol: "square.grid.2x2") { _ in EmptyView() }
        let model = testApp(store, configuration: ShellConfiguration(pages: [page], menuBarRows: { _ in
            [MenuBarRow("w", title: "Waiting projects", detail: "3", symbol: "folder", route: Route("projects")), MenuBarRow("s", title: "Last sync", detail: "2 hours ago", symbol: "arrow.triangle.2.circlepath")]
        }))
        model.settings.firstRunDone = true
        model.start()
        defer { model.stop() }
        let running = model.jobs.run("Sync Example Store") { progress in progress(0.4, "400 of 1,000 orders"); try await Task.sleep(for: .seconds(60)); return "" }
        #expect(await eventually { model.pendingApprovals.count == 1 && model.connections.count == 1 && model.jobs.running.first?.progress != nil })
        try await draw("menu-bar-panel", nil, dark, MenuBarPanel(open: { _ in }, run: { _ in }).environment(model))
        model.jobs.cancel(running.id)
    }

    private func draw(_ name: String, _ size: CGSize?, _ dark: Bool, _ view: some View) async throws {
        let host = NSHostingView(rootView: view.frame(width: size?.width, height: size?.height).background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size ?? host.fittingSize), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(400))
        host.layoutSubtreeIfNeeded()
        let picture = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: picture)
        #expect(picture.pixelsHigh > 100)
        if let folder = ProcessInfo.processInfo.environment["SHELL_SNAPSHOTS"] {
            try picture.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: "\(name)\(dark ? "-dark" : "").png"))
        }
    }
}
