import Foundation
import ShellCore
import ShellTesting
import ShellUI

/// The gallery's app model. Every service is a fake from ShellTesting, so nothing here reaches the network, the Keychain or another app.
enum Demo {
    nonisolated static let store = InMemoryStore(connections: connections, threads: threads, messages: messages, approvals: [Sample.approval()],
                                     jobs: Sample.jobs)
    static let network = FakeNetwork()
    static let updates = DemoUpdates()
    static let licence = FakeLicence()
    private static let secrets = InMemorySecrets([SecretKey.connection("crm"): "sample-key-1234"])
    private static let warehouse = InMemoryWarehouse(tables: Sample.tables)

    static let app: AppModel = {
        let version = AppIdentity.versionInfo(), info = Bundle.main.infoDictionary ?? [:]
        let identity = AppIdentity(name: "Shell Gallery", bundleID: Bundle.main.bundleIdentifier ?? "dev.macappshell.gallery",
                                   urlScheme: info["ShellURLScheme"] as? String ?? "starter-gallery", version: version.version, build: version.build,
                                   feedbackURL: URL(string: "https://example.com/feedback"))
        let isolated = AppPaths(identity: identity)
        let paths = isolated.isIsolated ? isolated : AppPaths(root: .temporaryDirectory.appending(path: "Shell Gallery"), isIsolated: true)
        try? paths.createDirectories()

        let services = ShellServices(
            store: store, vault: InMemoryVault(store: store, secrets: secrets), secrets: secrets, warehouse: warehouse,
            connections: FakeConnections(connectors: connectors, store: store, secrets: secrets, warehouse: warehouse),
            tools: ToolRunner(tools: Sample.tools, store: store), runtimes: runtimes, textAssistant: FakeAssistant(), dictation: FakeDictation(pause: .milliseconds(300)),
            mcpClients: [FakeMCPClient(id: "claude", name: "Claude Code", connected: true), FakeMCPClient(id: "codex", name: "Codex"),
                         FakeMCPClient(id: "claude-desktop", name: "Claude Desktop", installed: false)],
            mcpServer: MCPServerInfo(name: "starter", command: "/Applications/Starter.app/Contents/MacOS/starter-mcp"),
            updates: updates, licence: licence, permissions: FakePermissions(needs: [
                PermissionNeed(.notifications, reason: "When a job finishes or needs approval."), PermissionNeed(.microphone, reason: "To dictate a note.")],
                statuses: [.microphone: .denied]),
            loginItem: FakeLoginItem(), hotkeys: FakeHotkeys(), notifications: FakeNotifications(), diagnostics: FakeDiagnostics(),
            feedback: FakeFeedback(), mover: DemoMover(), network: network)

        let model = AppModel(identity: identity, paths: paths, services: services, configuration: ShellConfiguration(
            pages: [ShellPage("home", title: "Overview", symbol: "square.grid.2x2") { _ in OverviewPage() }]
                + Topic.allCases.map { section in ShellPage(section.rawValue, title: section.title, symbol: section.symbol) { _ in GalleryPage(section: section) } }
                + [ShellPage("chat", title: "Chat page", symbol: "bubble.left.and.bubble.right") { _ in ChatPage() }],
            settings: [SettingsSection("gallery", title: "Your own", symbol: "slider.horizontal.3") { OwnSettings() }],
            firstSteps: [
                FirstStep("connect", title: "Connect a service", detail: "Ticks itself once something is connected.",
                          isDone: { !$0.connections.isEmpty }) { _, window in window.go(Route(Topic.connections.rawValue)) },
                FirstStep("ask", title: "Ask the agent something", detail: "Tick it yourself when you did.", isDone: { _ in false }) { app, _ in app.settings.chatVisible = true },
            ],
            search: { query in
                await MainActor.run {
                    Part.allCases.filter { String(localized: $0.title).localizedStandardContains(query) }.map {
                        SearchResult(id: $0.rawValue, title: String(localized: $0.title), subtitle: String(localized: $0.section.title), symbol: $0.section.symbol,
                                     route: Route($0.section.rawValue, item: $0.rawValue))
                    }
                }
            },
            capture: { _, text in delegate.frontWindow?.toast = Toast("Captured: \(text)"); return true },
            chatSuggestions: ["How was revenue last month?", "Rename the Website project"],
            welcome: "Every reusable part of the shell, with made-up data.",
            whatsNew: "## 0.1.0\n\n- Every part of the shell on one page each\n- Theme and accent switches on every page"))
        // Setup and the news are parts to open here, not something to pass on every launch.
        model.settings.firstRunDone = true; model.settings.lastSeenVersion = identity.version; model.settings.chatVisible = false
        return model
    }()

    // MARK: Made-up records, dated around now

    private nonisolated static func recent(_ date: Date) -> Date { date.addingTimeInterval(Date.now.timeIntervalSince(Sample.now)) }

    private nonisolated static let connections = Sample.connections.map { one in
        var one = one
        if one.id == "shop" { one.connectorID = "shop" }
        one.lastSyncedAt = one.lastSyncedAt.map(recent)
        return one
    }
    private nonisolated static let threads = Sample.threads.map { one in
        var one = one
        one.createdAt = recent(one.createdAt); one.updatedAt = recent(one.updatedAt)
        return one
    } + [ChatThread(id: "no-agent", title: "An agent that is not here", runtimeID: "codex", updatedAt: recent(Sample.ago(minutes: 3000))),
         ChatThread(id: "no-key", title: "An agent without a key", runtimeID: "api-key", updatedAt: recent(Sample.ago(minutes: 4500)))]
    private nonisolated static let messages = Sample.messages.map { one in
        var one = one
        one.createdAt = recent(one.createdAt)
        return one
    }
    private static let connectors: [any Connector] = [
        FakeConnector(auth: .token(label: "API key", help: "Any text works here. The word “bad” shows a refusal.", helpURL: nil)),
        FakeConnector(id: "shop", name: "Example Shop", summary: "Orders and products", symbol: "cart", auth: oauth(.appScheme, secret: true)),
        FakeConnector(id: "files", name: "Example Files", summary: "Sheets and folders", symbol: "folder", auth: oauth(.loopback, secret: false)),
        FakeFormConnector(),
    ]
    private static func oauth(_ redirect: OAuthRedirect, secret: Bool) -> ConnectorAuth {
        .oauth(OAuthProvider(authorizeURL: URL(string: "https://example.com/authorize")!, tokenURL: URL(string: "https://example.com/token")!,
                             scopes: ["read"], needsClientSecret: secret, redirect: redirect))
    }

    // MARK: The agent

    private static let runtimes: [any AgentRuntime] = [
        FakeRuntime(name: "Sample agent", status: .ready(detail: "Answers with made-up text"), pause: .milliseconds(45), reply: reply),
        FakeRuntime(id: "codex", name: "Agent that is not here", status: .notInstalled),
        FakeRuntime(id: "api-key", name: "Agent without a key", status: .needsSetup("Add an API key.")),
        FakeRuntime(id: "apple", name: "Agent that is turned off", status: .unavailable(reason: "This agent is turned off. Turn it on in System Settings.",
                                                                                         settings: URL(string: "x-apple.systempreferences:com.apple.Siri-Settings.extension"))),
    ]

    /// Asks for approval when the question holds the word "rename", so the whole round can be tried.
    private nonisolated static func reply(to request: AgentRequest) -> [AgentEvent] {
        func words(_ text: String) -> [AgentEvent] { text.split(separator: " ", omittingEmptySubsequences: false).map { .text($0 + " ") } + [.finished] }
        let arguments: JSONValue = ["id": "project-1", "title": "Website 2"]
        if request.prompt.contains("I approved this change") {
            let approved = (try? store.approvals(state: .approved))?.first { $0.tool == "rename_project" && $0.threadID == request.threadID }
            guard let approved, (try? store.consume(approvalID: approved.id, tool: approved.tool, arguments: arguments)) == true else { return words("That approval no longer counts. Ask me again.") }
            return [.toolStarted(name: approved.tool), .toolFinished(name: approved.tool, failed: false)] + words("Done. The approval is used up, so the next change needs a new one.")
        }
        if request.prompt.contains("I rejected this change") { return words("Understood. Nothing was changed.") }
        if request.prompt.localizedCaseInsensitiveContains("rename") {
            try? store.save(Approval(tool: "rename_project", summary: "Rename project Website to Website 2", arguments: arguments, requestedBy: "Chat", threadID: request.threadID))
            return words("I need your approval for that. Answer the card and I go on.")
        }
        return [.toolStarted(name: "query_data"), .toolFinished(name: "query_data", failed: false)]
            + words("Revenue was **$48,200**, up 6% on the month before.\n\n| Part | Amount |\n|---|---|\n| Shop | $31,900 |\n| Services | $16,300 |\n\nThis is made-up text. Ask me to *rename* a project to see an approval.")
    }
}

/// Plays a whole update and says at the end that it was a play.
@Observable final class DemoUpdates: UpdateControlling {
    static let info = UpdateInfo(version: "0.2.0", notes: "- Faster start\n- Smaller fixes")
    var state: UpdateState = .idle(lastChecked: nil) { didSet { if !isPlaying { play?.cancel() } } }
    var checksAutomatically = true
    @ObservationIgnored private var play: Task<Void, Never>?
    @ObservationIgnored private var isPlaying = false

    private func run(_ steps: [(UpdateState, Duration)]) {
        play?.cancel()
        play = Task {
            for (next, pause) in steps {
                isPlaying = true; state = next; isPlaying = false
                guard (try? await Task.sleep(for: pause)) != nil else { return }
            }
        }
    }
    func check() { run([(.checking, .seconds(1)), (.available(Self.info), .zero)]) }
    func install() {
        run((0...10).map { (.downloading(Double($0) / 10), .milliseconds(250)) } + [(.waitingForJobs(1), .seconds(2)), (.installing, .seconds(2)),
            (.failed("This was a rehearsal. The gallery installs nothing."), .zero)])
    }
    func dismiss() { state = .idle(lastChecked: .now) }
    func cancelBeforeQuitting() async { dismiss() }
}

private final class DemoMover: ApplicationMoving {
    let shouldOffer = true
    func move() throws { throw ShellError(.unavailable, "The gallery stays where it is.", recovery: "Choose Not Now to go on.") }
}
