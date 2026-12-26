import AppKit
import ShellCore
import ShellTesting
import SwiftUI
import Testing
@testable import ShellUI

/// Lays every screen out in a window that is never shown. With `SHELL_SNAPSHOTS=<folder>` it also writes pictures there.
@MainActor @Suite struct ChatSnapshotTests {
    private func render(_ name: String, _ size: CGSize, _ model: AppModel, _ window: WindowModel = WindowModel(threadID: "t"), dark: Bool = false,
                        @ViewBuilder _ view: () -> some View) async throws {
        let host = NSHostingView(rootView: view().frame(width: size.width, height: size.height).environment(model).environment(window))
        let panel = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        panel.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()
        let picture = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: picture)
        #expect(picture.pixelsWide > 0)
        if let folder = ProcessInfo.processInfo.environment["SHELL_SNAPSHOTS"] {
            try picture.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: "\(name).png"))
        }
    }

    private func sample(long: Bool = false) throws -> AppModel {
        let store = InMemoryStore(), start = Date.now.addingTimeInterval(-300)
        try store.save(ChatThread(id: "t", title: "What changed this week?", runtimeID: "claude"))
        try store.save(ChatThread(id: "u", title: "Draft a summary for Sam", runtimeID: "claude", updatedAt: start.addingTimeInterval(-90_000)))
        let lines: [(ChatMessage.Role, String)] = [
            (.user, "What changed this week?"), (.tool, "mcp__starter__list_projects"), (.tool, "mcp__starter__run_query"),
            (.assistant, "Three projects moved forward:\n\n- **Website refresh** has 4 open tasks\n- Partner onboarding\n\n| Project | State |\n|---|---|\n| Spring campaign | Waiting |\n\n```\nselect 1\n```"),
            (.user, "Sync the CRM"), (.error, "You’re offline. Check your connection, then try again.")]
        for round in 0..<(long ? 8 : 1) {
            for (i, line) in lines.enumerated() where line.0 != .error || round == (long ? 7 : 0) {
                try store.save(ChatMessage(threadID: "t", role: line.0, text: line.1, failed: line.1.hasSuffix("run_query"), createdAt: start.addingTimeInterval(Double(round * 10 + i))))
            }
        }
        try store.save(Approval(id: "D1", tool: "sync_connection", summary: "Sync Example CRM now.", arguments: ["connection": "crm", "full": false], requestedBy: "Codex"))
        try store.save(Connection(id: "c1", connectorID: "crm", label: "dana@example.com", lastSyncedAt: start))
        try store.save(Connection(id: "c2", connectorID: "shop", label: "Example Store", status: .expired, lastError: "The sign-in has expired."))
        let token = ConnectorAuth.token(label: "Access token", help: "Create a token in your account settings.", helpURL: URL(string: "https://example.com"))
        let oauth = ConnectorAuth.oauth(OAuthProvider(authorizeURL: URL(string: "https://example.com/a")!, tokenURL: URL(string: "https://example.com/t")!,
                                                      scopes: ["read"], needsClientSecret: true, registerURL: URL(string: "https://example.com")))
        let manager = FakeConnections(connectors: [
            FakeConnector(id: "crm", name: "Example CRM", summary: "Contacts, companies and deals", symbol: "person.2", auth: token),
            FakeConnector(id: "shop", name: "Example Store", summary: "Orders, products and customers", symbol: "cart", auth: oauth),
            FakeConnector(id: "ads", name: "Example Ads", summary: "Campaigns, spend and clicks", symbol: "megaphone", auth: oauth)], store: store)
        let model = chatApp(store, [ChatTestRuntime(), ChatTestRuntime("codex", name: "Codex", state: .notInstalled)], connections: manager)
        model.start()
        return model
    }

    @Test func chat() async throws {
        let model = try sample()
        #expect(await eventually { model.pendingApprovals.count == 1 })
        try await render("pane", CGSize(width: 340, height: 760), model) { ChatPane() }
        try await render("pane-dark", CGSize(width: 340, height: 760), model, dark: true) { ChatPane() }
        try await render("page", CGSize(width: 1000, height: 700), model) { ChatPage() }
        try await render("pane-long", CGSize(width: 340, height: 500), try sample(long: true)) { ChatPane() }
        let empty = chatApp(InMemoryStore(), [ChatTestRuntime(state: .notInstalled)])
        try await render("pane-empty", CGSize(width: 340, height: 600), empty) { ChatPane() }
        let off = RuntimeStatus.unavailable(reason: "Apple Intelligence is turned off. Turn it on in System Settings.", settings: URL(string: "x-apple.systempreferences:"))
        try await render("pane-unavailable", CGSize(width: 340, height: 600), chatApp(InMemoryStore(), [ChatTestRuntime("apple", name: "Apple Intelligence", state: off)])) { ChatPane() }
        try await render("page-none", CGSize(width: 900, height: 600), chatApp(InMemoryStore(), [])) { ChatPage() }
    }

    @Test func connections() async throws {
        let model = try sample()
        #expect(await eventually { model.pendingApprovals.count == 1 })
        try await render("connections", CGSize(width: 800, height: 640), model) { ConnectionsPage() }
        try await render("connect-token", CGSize(width: 460, height: 320), model) { ConnectSheet(connectorID: "crm") }
        try await render("connect-oauth", CGSize(width: 460, height: 460), model) { ConnectSheet(connectorID: "ads") }
        try await render("reconnect-gone", CGSize(width: 460, height: 200), model) { ReconnectSheet(connectionID: "none") }
        try await render("approvals", CGSize(width: 520, height: 420), model) { ApprovalsSheet() }
    }

    @Test func setupAndAISettings() async throws {
        let clients = [FakeMCPClient(id: "claude-desktop", name: "Claude Desktop", connected: true), FakeMCPClient(id: "codex", name: "Codex")]
        let model = testApp(configuration: ShellConfiguration(pages: [], welcome: "Keep projects, notes and data in one place.")) {
            $0.runtimes = [ChatTestRuntime(), ChatTestRuntime("apple", name: "Apple Intelligence",
                                                                      state: .unavailable(reason: "macOS is still getting the model ready. Try again later."))]
            $0.mcpClients = clients; $0.textAssistant = FakeAssistant()
        }
        try await render("first-run", CGSize(width: 560, height: 440), model) { FirstRunView() }
        try await render("settings-ai", CGSize(width: 860, height: 700), model, WindowModel(route: Route("settings", item: "ai"))) { SettingsPage() }
        try await render("summary", CGSize(width: 440, height: 380), model) { SummarySheet(assistant: FakeAssistant(), text: "Text") { _ in } }
        try await render("summary-failed", CGSize(width: 440, height: 380), model, dark: true) {
            SummarySheet(assistant: FakeAssistant(summary: .failure(ShellError(.invalid, "This text is too long to summarize.", recovery: "Split it into shorter notes."))), text: "Text") { _ in }
        }
        try await render("feedback", CGSize(width: 480, height: 420), model) { FeedbackSheet() }
    }
}
