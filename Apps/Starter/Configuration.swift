import AppKit
import ShellCore
import ShellEditor
import ShellEngine
import ShellIntegrations
import ShellUI
import StarterCore
import SwiftUI

/// The app's pages, commands and first steps. This is the file to change first.
extension ShellConfiguration {
    static func app(_ library: Library, core: AppCore, connections: ConnectionManager, engine: EngineClient?, hasHelper: Bool) -> ShellConfiguration {
        var queued: Set<String> = []
        let store = core.store
        var settings: [SettingsSection] = []
        if let engine { settings.append(SettingsSection("engine", title: "Engine", symbol: "gearshape.2") { EngineSettings(engine: engine) }) }
        // macOS sets this for an app that runs in the App Sandbox.
        if ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil { settings.append(SettingsSection("sandbox", title: "App Sandbox", symbol: "shippingbox") { SandboxNote() }) }
        return ShellConfiguration(
            pages: [
                ShellPage("home", title: "Home", symbol: "house") { _ in HomePage().environment(library) },
                ShellPage("chat", title: "Chat", symbol: "sparkle") { _ in ChatPage() },
                ShellPage("projects", title: "Projects", symbol: Project.symbol, count: { _ in library.projects.count { $0.status == .waiting } }) { _ in
                    ProjectsPage(photos: library.photos).environment(library)
                },
                ShellPage("notes", title: "Notes", symbol: Note.symbol) { _ in NotesPage(photos: library.photos).environment(library) },
                ShellPage("integrations", title: "Integrations", symbol: "square.grid.2x2") { _ in ConnectionsPage() },
            ],
            commands: [
                ShellCommand("project.new", title: "New Project", symbol: "folder.badge.plus", menu: .file, shortcut: KeyShortcut("n")) { app, window in
                    library.create(Project(), "New Project", app, window)
                },
                ShellCommand("note.new", title: "New Note", symbol: "square.and.pencil", menu: .file, shortcut: KeyShortcut("n", shift: true)) { app, window in
                    library.create(Note(), "New Note", app, window)
                },
            ],
            settings: settings,
            firstSteps: [
                FirstStep("integration", title: "Connect a service", detail: "Brings its data to this Mac, where the chat can read it.", isDone: { !$0.connections.isEmpty }) { _, window in
                    window.go(Route("integrations"))
                },
                FirstStep(Library.aiStep, title: hasHelper ? "Connect an AI tool" : "Add an API key",
                          detail: hasHelper ? "Lets Claude Code or Codex work with your projects and notes." : "The chat in this copy works with your own Anthropic key.",
                          isDone: { _ in false }) { _, window in
                    window.go(Route("settings", item: "ai"))
                },
                FirstStep("project", title: "Create a project", detail: "Or choose File > New Project at any time.", isDone: { _ in !library.projects.isEmpty }) { app, window in
                    library.create(Project(), "New Project", app, window)
                },
            ],
            search: { await library.search($0) + integrations($0, connections.connectors, store) },
            capture: { _, text in library.change(saving: [Note(text: text)], "New Note", in: nil) },
            runQueued: { app, job in
                guard let request = SyncRequest(job.request), let connection = app.connections.first(where: { $0.id == request.connectionID }) else { return false }
                // The store reports a waiting job again until its sync has begun.
                if queued.insert(job.id).inserted { Task { try? await connections.sync(connection, jobID: job.id) } }
                return true
            },
            menuBarRows: { library.menuBarRows($0) },
            agentPrompt: core.instructions,
            chatSuggestions: ["What should I work on next?", "Summarize my notes", "What tables do I have, and what is in them?"],
            welcome: "Projects and notes in one place, on this Mac.",
            whatsNew: Bundle.main.url(forResource: "CHANGELOG", withExtension: "md").flatMap { try? String(contentsOf: $0, encoding: .utf8) }.map(ReleaseNotes.text) ?? "",
            beforeQuitting: {
                async let stopped: Void? = engine?.stop(within: .seconds(3))
                await NotesEditorModel.flushAll()
                await stopped
            }).only(core)
    }

    /// Leaves out everything about pages this app does not have. See docs/several-apps.md.
    private func only(_ core: AppCore) -> ShellConfiguration {
        guard core.pages != nil else { return self }
        let about = ["project.new": "projects", "note.new": "notes", "integration": "integrations", "project": "projects"]
        func fits(_ id: String) -> Bool { about[id].map(core.has) ?? true }
        var only = self
        only.pages = pages.filter { core.has($0.id) }
        only.commands = commands.filter { fits($0.id) }
        only.firstSteps = firstSteps.filter { fits($0.id) }
        only.search = { [search] in await search($0).filter { core.has($0.route.page) } }
        only.capture = core.has("notes") ? capture : nil
        only.menuBarRows = { [menuBarRows] in menuBarRows($0).filter { $0.route.map { core.has($0.page) } ?? true } }
        only.chatSuggestions = core.has("notes") ? ["Summarize my notes"] : []
        only.welcome = nil
        return only
    }
}

/// Connected accounts by their name or their service's, then services by name, for global search.
nonisolated func integrations(_ query: String, _ connectors: [any Connector], _ store: any RecordStore) -> [SearchResult] {
    func result(_ id: String, _ title: String, _ detail: String, _ connector: (any Connector)?) -> SearchResult? {
        guard [title, connector?.name ?? ""].contains(where: { $0.localizedStandardContains(query) }) else { return nil }
        return SearchResult(id: "integration-\(id)", title: title, subtitle: detail, symbol: connector?.symbol ?? "square.grid.2x2", route: Route("integrations", item: id))
    }
    let accounts = ((try? store.connections()) ?? []).compactMap { connection in
        let connector = connectors.first { $0.id == connection.connectorID }
        return result(connection.id, connection.label, connector?.name ?? connection.connectorID, connector)
    }
    return Array((accounts + connectors.compactMap { result($0.id, $0.name, String(localized: "Integration"), $0) }).prefix(20))
}

extension Library {
    static let aiStep = "ai"

    func menuBarRows(_ app: AppModel) -> [MenuBarRow] {
        let waiting = projects.count { $0.status == .waiting }
        let synced = app.connections.compactMap(\.lastSyncedAt).max()
        return [
            MenuBarRow("projects", title: String(localized: "Waiting projects"), detail: waiting.formatted(), symbol: Project.symbol, route: Route("projects")),
            MenuBarRow("sync", title: String(localized: "Last sync"), detail: synced?.formatted(.relative(presentation: .named)) ?? String(localized: "Not synced yet"),
                       symbol: "arrow.triangle.2.circlepath", route: Route("integrations")),
        ]
    }

    /// Adds a record and opens it.
    func create<T: AppRecord>(_ record: T, _ name: LocalizedStringResource, _ app: AppModel, _ window: WindowModel?) {
        if change(saving: [record], name, in: window) { app.openRoute?(record.route, false) }
    }

    /// Asks the AI tools themselves, because the person may have connected one outside the app.
    func checkAIStep(_ app: AppModel) async {
        guard !app.settings.finishedSteps.contains(Self.aiStep), !app.settings.dismissedTips.contains("first-steps") else { return }
        if app.services.mcpServer == nil, (try? app.services.secrets.secret(for: SecretKey.agentAPIKey)) ?? nil != nil { app.settings.finishedSteps.insert(Self.aiStep) }
        for client in app.services.mcpClients where await client.isConnected() { app.settings.finishedSteps.insert(Self.aiStep); return }
    }
}

/// Why a sandboxed copy does not offer what other copies do.
private struct SandboxNote: View {
    var body: some View {
        Section {
            Text("Claude Code and Codex are not available in this copy.")
            Text("It runs in the App Sandbox, which keeps it apart from the other apps on this Mac. It cannot start them, and other AI tools cannot connect to it. The chat works with your own Anthropic API key, which you add in Settings, under AI.")
                .foregroundStyle(.secondary)
        }
    }
}

private struct EngineSettings: View {
    let engine: EngineClient

    var body: some View {
        Section {
            LabeledContent("Background engine") {
                switch engine.state {
                case .stopped: Text("Stopped")
                case .starting: Text("Starting…")
                case .running(let version): Text("Running, version \(version)")
                case .restarting: Text("Restarting…")
                case .failed(let error): Text(verbatim: error.message)
                }
            }
            if case .failed = engine.state { Button("Try Again") { engine.start() } }
        }
    }
}
