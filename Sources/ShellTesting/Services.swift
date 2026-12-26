import Foundation
import ShellCore
import Synchronization

/// Replies with the events you give it, one at a time.
public struct FakeRuntime: AgentRuntime {
    public let id: String
    public let name: String
    private let reply: @Sendable (AgentRequest) -> [AgentEvent]
    private let current: RuntimeStatus
    private let pause: Duration
    public init(id: String = "claude", name: String = "Claude Code", status: RuntimeStatus = .ready(detail: "Signed in"), pause: Duration = .zero,
                reply: @escaping @Sendable (AgentRequest) -> [AgentEvent] = { [.text("You said: \($0.prompt)"), .finished] }) {
        self.id = id; self.name = name; current = status; self.pause = pause; self.reply = reply
    }
    public func status() async -> RuntimeStatus { current }
    public func send(_ request: AgentRequest) -> AsyncThrowingStream<AgentEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for event in reply(request) { try await Task.sleep(for: pause); continuation.yield(event) }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Answers at once, with the words you give it.
public struct FakeAssistant: TextAssistant {
    public let name = "Sample assistant"
    private let title: String?
    private let result: Result<NoteSummary, ShellError>
    private let isReady: Bool
    public init(title: String? = "A short title", summary: Result<NoteSummary, ShellError> = .success(NoteSummary(gist: "One sentence.", points: ["First point", "Second point"])),
                isReady: Bool = true) { self.title = title; result = summary; self.isReady = isReady }
    public func isAvailable() async -> Bool { isReady }
    public func title(for text: String) async -> String? { title }
    public func summary(of text: String) async throws -> NoteSummary { try result.get() }
}

/// Hears the words you give it, one after another, and goes on until it is stopped.
public final class FakeDictation: Dictation {
    private let words: [String]
    private let pause: Duration
    private let problem: ShellError?
    private let out = Mutex<AsyncThrowingStream<DictationEvent, any Error>.Continuation?>(nil)
    public init(words: [String] = ["What", "changed", "this", "week?"], pause: Duration = .zero, problem: ShellError? = nil) {
        self.words = words; self.pause = pause; self.problem = problem
    }
    public var isOn: Bool { out.withLock { $0 != nil } }
    public func start() -> AsyncThrowingStream<DictationEvent, any Error> {
        AsyncThrowingStream { out in
            if let problem { out.finish(throwing: problem); return }
            self.out.withLock { $0 = out }
            out.onTermination = { [weak self] _ in self?.out.withLock { $0 = nil } }
            Task { [words, pause] in
                out.yield(.listening)
                for count in words.indices { try? await Task.sleep(for: pause); out.yield(.text(words[...count].joined(separator: " "))) }
            }
        }
    }
    public func stop() {
        // Not inside the lock: finishing calls `onTermination`.
        let out = out.withLock { $0 }
        out?.finish()
    }
}

public final class FakeMCPClient: MCPClientSetup {
    public let id: String
    public let name: String
    private let installed: Bool
    private let connected: Mutex<Bool>
    public init(id: String, name: String, installed: Bool = true, connected: Bool = false) {
        self.id = id; self.name = name; self.installed = installed; self.connected = Mutex(connected)
    }
    public func isInstalled() async -> Bool { installed }
    public func isConnected() async -> Bool { connected.withLock { $0 } }
    public func connect() async throws {
        guard installed else { throw ShellError(.notFound, "\(name) is not on this Mac.") }
        connected.withLock { $0 = true }
    }
    public func disconnect() async throws { connected.withLock { $0 = false } }
}

/// Accepts any token except `badToken`, and syncs the rows and files you give it.
public struct FakeConnector: Connector {
    public static let badToken = "bad"
    public var id: String, name: String, summary: String, symbol: String
    public var auth: ConnectorAuth
    public var output: SyncOutput
    public init(id: String = "example", name: String = "Example CRM", summary: String = "Contacts and deals", symbol: String = "person.2",
                auth: ConnectorAuth = .token(label: "API key", help: "Any text works here.", helpURL: nil), output: SyncOutput = SyncOutput(tables: Sample.tables)) {
        self.id = id; self.name = name; self.summary = summary; self.symbol = symbol; self.auth = auth; self.output = output
    }
    public func verify(token: String) async throws -> String {
        guard token != Self.badToken, !token.isEmpty else { throw ShellError(.signInExpired, "\(name) did not accept this key.") }
        return "\(name) test account"
    }
    public func sync(token: String, progress: @escaping @Sendable (Double?, String) -> Void) async throws -> SyncOutput {
        _ = try await verify(token: token)
        progress(1, "Done")
        return output
    }
}

/// Asks one question of each kind.
public struct FakeFormConnector: FormConnector {
    public var id: String, name: String, summary = "Orders, customers and stock", symbol = "shippingbox"
    public var category = ConnectorCategory.platforms, status: ConnectorStatus? = .untested, auth: ConnectorAuth
    public let helpURL = URL(string: "https://example.com/help")
    public init(id: String = "warehouse", name: String = "Example Warehouse", auth: ConnectorAuth = .token(label: "API key", help: "", helpURL: nil)) {
        self.id = id; self.name = name; self.auth = auth
    }
    public var fields: [ConnectorField] {
        [ConnectorField(key: "shop", label: "Shop address", help: "The part before .example.com.", placeholder: "my-shop"),
         ConnectorField(key: "key", label: "API key", help: "In your account, under Settings, API. The word “bad” shows a refusal.", kind: .secret),
         ConnectorField(key: "region", label: "Region", kind: .choice, defaultValue: "eu", options: [.init(value: "eu", label: "Europe"), .init(value: "us", label: "United States")], allowsOther: true),
         ConnectorField(key: "since", label: "Start date", help: "Older rows are left out.", kind: .date, isRequired: false),
         ConnectorField(key: "zone", label: "Time zone", kind: .timeZone, isRequired: false, defaultValue: "Europe/London"),
         ConnectorField(key: "archived", label: "Include archived orders", kind: .toggle, isRequired: false),
         ConnectorField(key: "tables", label: "Tables", help: "Fewer tables make a faster sync.", kind: .list, isRequired: false, defaultValue: "orders,customers",
                        options: [.init(value: "orders", label: "Orders"), .init(value: "customers", label: "Customers"), .init(value: "stock", label: "Stock")])]
    }
    public func check(_ answers: [String: String]) throws {
        for field in fields where field.isRequired && field.defaultValue == nil && answers[field.key, default: ""].isEmpty { throw ShellError(.invalid, "Fill in “\(field.label)”.") }
    }
    public func verify(token: String) async throws -> String {
        let answers = try JSONValue(parsing: token)
        guard answers["key"]?.stringValue != FakeConnector.badToken else { throw ShellError(.notAllowed, "\(name) did not accept this key.") }
        return answers["shop"]?.stringValue ?? name
    }
    public func sync(token: String, progress: @escaping @Sendable (Double?, String) -> Void) async throws -> SyncOutput { SyncOutput(tables: Sample.tables) }
}

/// Connects without leaving the Mac. Signing in always works.
public final class FakeConnections: ConnectionManaging {
    public let connectors: [any Connector]
    private let store: any RecordStore
    private let secrets: any SecretStore
    private let warehouse: (any Warehouse)?
    public init(connectors: [any Connector] = [FakeConnector()], store: any RecordStore, secrets: any SecretStore = InMemorySecrets(), warehouse: (any Warehouse)? = nil) {
        self.connectors = connectors; self.store = store; self.secrets = secrets; self.warehouse = warehouse
    }
    private func connector(_ id: String) throws -> any Connector {
        guard let found = connectors.first(where: { $0.id == id }) else { throw ShellError(.notFound, "There is no such app.") }
        return found
    }
    public func connect(connectorID: String, token: String) async throws -> Connection {
        let label = try await connector(connectorID).verify(token: token)
        let connection = Connection(connectorID: connectorID, label: label)
        try secrets.set(token, for: SecretKey.connection(connection.id)); try store.save(connection)
        return connection
    }
    public func signIn(connectorID: String, answers: [String: String]?) async throws -> Connection {
        if let answers { try await connect(connectorID: connectorID, answers: answers) } else { try await connect(connectorID: connectorID, token: "signed-in") }
    }
    public func connect(connectorID: String, answers: [String: String]) async throws -> Connection {
        try (connector(connectorID) as? any FormConnector)?.check(answers)
        return try await connect(connectorID: connectorID, token: JSONValue.object(answers.mapValues(JSONValue.string)).canonicalText)
    }
    public func answers(of connection: Connection) throws -> [String: String] {
        let secret = (try connector(connection.connectorID) as? any FormConnector)?.fields.filter { $0.kind == .secret }.map(\.key) ?? []
        return try saved(connection).filter { !secret.contains($0.key) }
    }
    private func saved(_ connection: Connection) throws -> [String: String] {
        try secrets.secret(for: SecretKey.connection(connection.id)).flatMap { try? JSONValue(parsing: $0).objectValue }?.compactMapValues(\.stringValue) ?? [:]
    }
    public func change(_ connection: Connection, answers: [String: String]) async throws -> Connection {
        let all = try saved(connection).merging(answers) { $1.isEmpty ? $0 : $1 }
        return try await reconnect(connection, token: JSONValue.object(all.mapValues(JSONValue.string)).canonicalText)
    }
    public func tables(of connection: Connection) throws -> [String] {
        connection.lastSyncedAt == nil ? [] : (try connector(connection.connectorID) as? FakeConnector)?.output.tables.keys.sorted() ?? Sample.tables.keys.sorted()
    }
    public func reconnect(_ connection: Connection, token: String?, answers: [String: String]? = nil) async throws -> Connection {
        var connection = connection
        connection.label = try await connector(connection.connectorID).verify(token: token ?? "signed-in")
        connection.status = .connected; connection.lastError = nil
        try secrets.set(token ?? "signed-in", for: SecretKey.connection(connection.id)); try store.save(connection)
        return connection
    }
    public func disconnect(_ connection: Connection) async throws {
        try secrets.delete(SecretKey.connection(connection.id)); try store.deleteConnection(id: connection.id)
    }
    public func setAgentAccess(_ access: AgentAccess, for connectionID: String) throws {
        guard var connection = try store.connections().first(where: { $0.id == connectionID }) else { throw ShellError(.notFound, "This connection was removed.") }
        connection.agentAccess = access; try store.save(connection)
    }
    /// The job's record is saved when it ends.
    public func sync(_ connection: Connection, jobID: String?) async throws {
        var connection = connection
        var job = Job(id: jobID ?? UUID().uuidString, title: "Sync \(connection.label)", request: "sync:\(connection.id)")
        defer { try? store.save(job) }
        do {
            let output = try await connector(connection.connectorID).sync(token: try secrets.secret(for: SecretKey.connection(connection.id)) ?? "") { _, _ in }
            defer { output.files.values.forEach { try? FileManager.default.removeItem(at: $0) } }
            for (name, rows) in output.tables { _ = try await warehouse?.importRows(rows, table: name) }
            for (name, file) in output.files { _ = try await warehouse?.importFile(file, table: name) }
            connection.status = .connected; connection.lastError = nil; connection.lastSyncedAt = .now
            try store.save(connection)
            job.state = .finished; job.progress = 1; job.endedAt = .now
        } catch {
            let problem = ShellError.wrap(error)
            connection.status = problem.kind == .signInExpired ? .expired : .error; connection.lastError = problem.message
            job.state = .failed; job.detail = problem.message; job.endedAt = .now
            try store.save(connection)
            throw problem
        }
    }
    public func redirectAddress(connectorID: String) -> String? {
        guard let connector = try? connector(connectorID), case .oauth(let provider) = connector.auth else { return nil }
        return switch provider.redirect { case .appScheme: "\(Sample.identity.urlScheme)://oauth"; case .loopback: "http://127.0.0.1/" }
    }
    public func setOAuthClient(id: String, secret: String?, connectorID: String) throws { try secrets.set(id, for: SecretKey.oauthClient(connectorID)) }
    public func hasOAuthClient(connectorID: String) -> Bool { ((try? secrets.secret(for: SecretKey.oauthClient(connectorID))) ?? nil) != nil }
}

/// Any key starting with "TEST" is valid.
public final class FakeLicence: LicenceManaging {
    private let current: Mutex<LicenceState>
    public init(_ state: LicenceState = .trial(daysLeft: 14)) { current = Mutex(state) }
    public func state() -> LicenceState { current.withLock { $0 } }
    public func startTrial() throws { current.withLock { $0 = .trial(daysLeft: 14) } }
    public func activate(_ key: String) throws -> LicenceState {
        guard key.hasPrefix("TEST") else { throw ShellError(.invalid, "This license key is not valid.") }
        current.withLock { $0 = .licensed(name: "Sam Taylor", updatesUntil: nil) }
        return state()
    }
    public func deactivate() throws { current.withLock { $0 = .trialEnded } }
}

/// Keeps what would have been sent.
public final class FakeTelemetry: TelemetrySending {
    private let sent = Mutex<[(name: String, properties: [String: JSONValue])]>([])
    public init() {}
    public var events: [(name: String, properties: [String: JSONValue])] { sent.withLock { $0 } }
    public func track(_ event: String, _ properties: [String: JSONValue]) { sent.withLock { $0.append((event, properties)) } }
    public func flush() async {}
}

public final class FakeSpotlight: SpotlightIndexing {
    private let items = Mutex<[String: SearchResult]>([:])
    public init() {}
    public var indexed: [SearchResult] { items.withLock { $0.values.sorted { $0.id < $1.id } } }
    public func index(_ new: [SearchResult]) async throws { items.withLock { all in new.forEach { all[$0.id] = $0 } } }
    public func remove(ids: [String]) async throws { items.withLock { all in ids.forEach { all[$0] = nil } } }
    public func removeAll() async throws { items.withLock { $0 = [:] } }
}

public struct FakeDiagnostics: DiagnosticsCollecting {
    public init() {}
    /// A real but empty file, not a zip.
    public func collect() async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "Sample Diagnostics \(UUID().uuidString).zip")
        try Data().write(to: url)
        return url
    }
}

/// Keeps feedback instead of sending it. Give it an error to see a failure.
public final class FakeFeedback: FeedbackSending {
    public struct Sent: Sendable, Hashable { public var message: String; public var email: String?; public var hasDiagnostics: Bool }
    private let list = Mutex<[Sent]>([])
    private let error: ShellError?
    public init(error: ShellError? = nil) { self.error = error }
    public var sent: [Sent] { list.withLock { $0 } }
    public func send(message: String, email: String?, diagnostics: URL?) async throws {
        if let error { throw error }
        list.withLock { $0.append(Sent(message: message, email: email, hasDiagnostics: diagnostics != nil)) }
    }
}
