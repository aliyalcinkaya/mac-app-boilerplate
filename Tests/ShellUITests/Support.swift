import Foundation
import ShellCore
import ShellTesting
import SwiftUI
import Synchronization
@testable import ShellUI

/// An app in memory. `edit` swaps in the services a test cares about.
@MainActor func testApp(_ store: InMemoryStore = InMemoryStore(), identity: AppIdentity = Sample.identity,
                        configuration: ShellConfiguration = ShellConfiguration(pages: []), edit: (inout ShellServices) -> Void = { _ in }) -> AppModel {
    var services = ShellServices(store: store, vault: InMemoryVault(store: store), secrets: InMemorySecrets(), tools: ToolRunner(tools: [], store: store),
                                 permissions: FakePermissions(), loginItem: FakeLoginItem(), hotkeys: FakeHotkeys(), notifications: FakeNotifications(),
                                 diagnostics: FakeDiagnostics(), feedback: FakeFeedback(), network: FakeNetwork())
    edit(&services)
    return AppModel(identity: identity, paths: AppPaths(root: FileManager.default.temporaryDirectory.appending(path: "ui-tests-\(UUID().uuidString)"), isIsolated: true),
                    services: services, configuration: configuration)
}

@MainActor func chatApp(_ store: InMemoryStore, _ runtimes: [any AgentRuntime], connections: (any ConnectionManaging)? = nil) -> AppModel {
    testApp(store, configuration: ShellConfiguration(pages: [], agentPrompt: "Be brief.", chatSuggestions: ["What needs my attention?"])) {
        $0.runtimes = runtimes; $0.connections = connections; $0.dictation = FakeDictation()
    }
}

/// Three pages, past first run.
@MainActor func frameApp(store: InMemoryStore = InMemoryStore(), commands: [ShellCommand] = [], firstRunDone: Bool = true, capture: Bool = true,
                         whatsNew: String = "", steps: [FirstStep] = [], edit: (inout ShellServices) -> Void = { _ in }) -> AppModel {
    func page(_ id: String, _ title: LocalizedStringResource, _ symbol: String, count: Int? = nil) -> ShellPage {
        ShellPage(id, title: title, symbol: symbol, count: { _ in count }) { route in
            Text(verbatim: route.item ?? route.page).font(.title).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
    var configuration = ShellConfiguration(
        pages: [page("home", "Home", "house"), page("projects", "Projects", "folder", count: 3), page("notes", "Notes", "note.text")],
        commands: commands, firstSteps: steps, search: { query in
            [SearchResult(id: "p2", title: "Spring \(query)", subtitle: "Project", symbol: "folder", route: Route("projects", item: "2"))]
        }, whatsNew: whatsNew)
    if capture { configuration.capture = { _, _ in true } }
    let app = testApp(store, identity: AppIdentity(name: "Example", bundleID: "test.frame", urlScheme: "example", version: "1.2.0", build: "7"),
                      configuration: configuration, edit: edit)
    app.settings.firstRunDone = firstRunDone
    app.settings.lastSeenVersion = "1.2.0"
    return app
}

/// An agent the test speaks for: each turn stays open until the test ends it.
final class ChatTestRuntime: AgentRuntime {
    struct Turn: Sendable { var request: AgentRequest; var out: AsyncThrowingStream<AgentEvent, any Error>.Continuation }
    let id: String
    let name: String
    let state: RuntimeStatus
    let offers: [AgentModel]
    let takesImages: Bool
    private let log = Mutex<(turns: [Turn], cancelled: Int)>(([], 0))
    var turns: [Turn] { log.withLock { $0.turns } }
    var cancelled: Int { log.withLock { $0.cancelled } }
    init(_ id: String = "claude", name: String = "Claude Code", state: RuntimeStatus = .ready(detail: ""), offers: [AgentModel] = [], seesPictures: Bool = false) {
        self.id = id; self.name = name; self.state = state; self.offers = offers; takesImages = seesPictures
    }

    func status() async -> RuntimeStatus { state }
    func models() async -> [AgentModel] { offers }
    func send(_ request: AgentRequest) -> AsyncThrowingStream<AgentEvent, any Error> {
        let (stream, out) = AsyncThrowingStream.makeStream(of: AgentEvent.self)
        out.onTermination = { [self] in if case .cancelled = $0 { log.withLock { $0.cancelled += 1 } } }
        log.withLock { $0.turns.append(Turn(request: request, out: out)) }
        return stream
    }
}

/// Waits for work on other tasks; false when it takes more than five seconds.
@MainActor func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<500 { if condition() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
    return condition()
}
