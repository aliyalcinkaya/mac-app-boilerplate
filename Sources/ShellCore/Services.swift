import Foundation

// MARK: - Storage (ShellStore implements all of these on one SQLite file)

/// Small settings, readable by the app and by its MCP helper. Values are JSON.
public protocol KeyValueStore: Sendable {
    func data(forKey key: String) throws -> Data?
    func set(_ data: Data?, forKey key: String) throws
}

public extension KeyValueStore {
    func value<T: Decodable>(_ type: T.Type = T.self, forKey key: String) throws -> T? {
        try data(forKey: key).map { try JSONDecoder().decode(T.self, from: $0) }
    }
    func setValue<T: Encodable>(_ value: T?, forKey key: String) throws {
        try set(value.map { try JSONEncoder().encode($0) }, forKey: key)
    }
}

/// Which part of the store changed.
public enum StoreArea: String, Sendable, CaseIterable { case settings, connections, chats, approvals, jobs, records }

/// Everything the shell keeps about itself. The app's own records live in the same file, under their own types.
public protocol RecordStore: KeyValueStore {
    /// Yields after a write to any of `areas`, also when another process (the MCP helper) wrote.
    /// Yields each of `areas` once at the start.
    func changes(_ areas: Set<StoreArea>) -> AsyncStream<StoreArea>

    func connections() throws -> [Connection]
    func save(_ connection: Connection) throws
    func deleteConnection(id: String) throws

    func threads() throws -> [ChatThread]
    func messages(threadID: String) throws -> [ChatMessage]
    func save(_ thread: ChatThread) throws
    func save(_ message: ChatMessage) throws
    /// Saves a message together with the contents of its attachments.
    func save(_ message: ChatMessage, files: [ChatFile]) throws
    /// An attachment's contents. They go when their message is deleted.
    func attachment(id: String) throws -> Data?
    func deleteThread(id: String) throws
    func deleteMessage(id: String) throws

    func approvals(state: Approval.State?) throws -> [Approval]
    func approval(id: String) throws -> Approval?
    /// Adds a request. Throws when the id exists, so a used approval can never come back.
    func save(_ approval: Approval) throws
    /// Moves a pending approval to approved or rejected. Throws when it is no longer pending or has expired.
    @discardableResult func decide(approvalID: String, approve: Bool) throws -> Approval
    /// Closes a pending request nobody waits for any more; it becomes expired, not rejected.
    func withdraw(approvalID: String) throws
    /// Atomically turns an approved request into a used one. True only once, only for the same tool and arguments, only in time.
    func consume(approvalID: String, tool: String, arguments: JSONValue) throws -> Bool

    func jobs(limit: Int) throws -> [Job]
    func save(_ job: Job) throws
}

/// Backup, export and delete. Registered parts (records, files, secrets) all take part.
public protocol DataVault: Sendable {
    func backUp(reason: String) async throws -> URL
    func backups() throws -> [BackupInfo]
    func restore(_ backup: BackupInfo) async throws
    /// One folder with every record in open formats (JSON, CSV). Never includes secrets.
    func exportAll(to folder: URL) async throws -> URL
    func deleteEverything() async throws
}

/// One backup on disk.
public struct BackupInfo: Sendable, Identifiable, Hashable {
    public var id: String { url.lastPathComponent }
    public var url: URL
    public var createdAt: Date
    public var reason: String
    public var bytes: Int64
    public init(url: URL, createdAt: Date, reason: String, bytes: Int64) {
        self.url = url; self.createdAt = createdAt; self.reason = reason; self.bytes = bytes
    }
}

// MARK: - Secrets

/// Passwords, tokens and keys. ShellSecrets keeps them in the Keychain.
public protocol SecretStore: Sendable {
    func set(_ secret: String, for key: String) throws
    func secret(for key: String) throws -> String?
    func delete(_ key: String) throws
    func deleteAll() throws
    /// Asks for Touch ID (or the Mac's password) first. Throws `.notAllowed` when refused.
    func reveal(_ key: String, reason: String) async throws -> String?
    /// One sentence on where secrets are kept, for Settings and diagnostics.
    var storageNote: String? { get }
}

public extension SecretStore { var storageNote: String? { nil } }

/// Every key the shell itself uses, so nothing collides.
public enum SecretKey {
    public static func connection(_ id: String) -> String { "connection.\(id)" }
    public static func oauthClient(_ connectorID: String) -> String { "oauth-client.\(connectorID)" }
    public static let agentAPIKey = "agent.api-key"
    public static let licence = "licence.key"
    public static let licenceTrial = "licence.trial"
}

// MARK: - Large data

/// A table in the data file.
public struct TableInfo: Sendable, Identifiable, Hashable {
    public struct Column: Sendable, Hashable { public var name: String; public var type: String
        public init(name: String, type: String) { self.name = name; self.type = type } }
    public var id: String { name }
    public var name: String
    public var rows: Int64
    public var columns: [Column]
    public init(name: String, rows: Int64, columns: [Column]) { self.name = name; self.rows = rows; self.columns = columns }
}

/// What a query gave back.
public struct QueryResult: Sendable, Hashable {
    public var columns: [TableInfo.Column]
    /// Display-ready JSON scalars, row by row.
    public var rows: [[JSONValue]]
    /// True when more rows exist than were returned.
    public var truncated: Bool
    public var seconds: Double
    public init(columns: [TableInfo.Column], rows: [[JSONValue]], truncated: Bool, seconds: Double) {
        self.columns = columns; self.rows = rows; self.truncated = truncated; self.seconds = seconds
    }
}

/// Tables of any size, for reports and queries. ShellData keeps them in one DuckDB file.
public protocol Warehouse: Sendable {
    func tables() async throws -> [TableInfo]
    /// One read-only statement. Anything that writes, attaches or reads files is refused.
    func query(_ sql: String, limit: Int) async throws -> QueryResult
    /// Names of the tables a statement reads, for display. This is no guard for what AI tools may see, because it misses some ways to read,
    /// such as SHOW and DuckDB's own table functions. `DuckDBWarehouse.query(_:limit:onlyTables:)` in ShellData is that guard.
    func tablesRead(by sql: String) async throws -> Set<String>
    /// Creates or replaces a table from a CSV, JSON or Parquet file.
    func importFile(_ url: URL, table: String) async throws -> TableInfo
    /// Creates or replaces a table from rows of JSON objects.
    func importRows(_ rows: [[String: JSONValue]], table: String) async throws -> TableInfo
    func export(_ sql: String, to url: URL, format: ExportFormat) async throws
    func dropTable(_ name: String) async throws
}
/// File types a query can be saved as.
public enum ExportFormat: String, Sendable, CaseIterable { case csv, json, parquet }

// MARK: - Tools (one list, used by chat, the MCP server and Shortcuts)

/// Who runs a tool, for the approval card. The name is what the caller says it is.
public struct ToolCaller: Sendable, Hashable {
    public var name: String
    /// The app's own chat that asked, when one did.
    public var threadID: String?
    public init(name: String, threadID: String? = nil) { self.name = name; self.threadID = threadID }
}

/// One thing an AI tool can do with the app.
public struct AgentTool: Sendable, Identifiable {
    public var id: String { name }
    /// verb_object: `list_projects`, `sync_connection`.
    public var name: String
    public var description: String
    /// JSON Schema of the arguments, an object.
    public var inputSchema: JSONValue
    /// A tool that changes something always waits for approval.
    public var changesData: Bool
    /// Writes to a connected service, not only to the app's own data. Such a tool always waits for approval, and it has to refuse a
    /// connection whose `agentAccess` is not `.readWrite`. People can choose that only when a registered tool sets this.
    public var writesToService: Bool
    /// The approval card's sentence for these arguments.
    public var summary: @Sendable (JSONValue) -> String
    public var run: @Sendable (JSONValue, ToolCaller) async throws -> JSONValue
    public init(name: String, description: String, inputSchema: JSONValue, changesData: Bool, writesToService: Bool = false,
                summary: @escaping @Sendable (JSONValue) -> String = { _ in "" },
                run: @escaping @Sendable (JSONValue, ToolCaller) async throws -> JSONValue) {
        self.name = name; self.description = description; self.inputSchema = inputSchema
        self.changesData = changesData || writesToService; self.writesToService = writesToService; self.summary = summary; self.run = run
    }
}

/// What came of a tool call.
public enum ToolOutcome: Sendable, Hashable {
    case result(JSONValue)
    /// Tell the caller to wait, then call again with `decision_id` set to this id and the same arguments.
    case needsApproval(Approval)
}

/// The only way a tool runs. Holds the approval rule so no caller can go around it.
public struct ToolRunner: Sendable {
    public static let decisionKey = "decision_id"
    public let tools: [AgentTool]
    private let store: any RecordStore
    public init(tools: [AgentTool], store: any RecordStore) { self.tools = tools; self.store = store }

    public func call(_ name: String, arguments: JSONValue, caller: ToolCaller) async throws -> ToolOutcome {
        guard let tool = tools.first(where: { $0.name == name }) else {
            throw ShellError(.notFound, "There is no tool called \(name).")
        }
        var fields = arguments.objectValue ?? [:]
        let decision = fields.removeValue(forKey: Self.decisionKey)?.stringValue
        let clean = JSONValue.object(fields)
        guard tool.changesData else { return .result(try await tool.run(clean, caller)) }
        if let decision {
            guard try store.consume(approvalID: decision, tool: name, arguments: clean) else {
                switch try store.approval(id: decision)?.state {
                case .pending: throw ShellError(.notAllowed, "This change is still waiting for approval in the app.")
                case .rejected: throw ShellError(.notAllowed, "The person rejected this change. Do not ask again unless they say so.")
                default: throw ShellError(.notAllowed, "This approval does not cover this exact request, or it was already used.")
                }
            }
            return .result(try await tool.run(clean, caller))
        }
        let summary = tool.summary(clean)
        // The description is the same for every call. With the arguments below it, a notification does not offer Approve.
        let approval = Approval(tool: name, summary: summary.isEmpty ? "\(tool.description)\n\(clean.canonicalText)" : summary, arguments: clean,
                                requestedBy: caller.name, threadID: caller.threadID)
        try store.save(approval)
        return .needsApproval(approval)
    }

    /// Like `call`, but when the tool needs approval it waits up to `limit` for the person's decision and then runs exactly
    /// what they approved. Returns `.needsApproval` when they have not decided by then.
    public func callAndWait(_ name: String, arguments: JSONValue, caller: ToolCaller, limit: Duration) async throws -> ToolOutcome {
        var fields = arguments.objectValue ?? [:]
        var id = fields[Self.decisionKey]?.stringValue
        if id == nil {
            fields[Self.decisionKey] = nil
            let outcome = try await call(name, arguments: .object(fields), caller: caller)
            guard case .needsApproval(let approval) = outcome else { return outcome }
            id = approval.id
            fields[Self.decisionKey] = .string(approval.id)
        }
        let end = ContinuousClock.now + limit
        while let approval = try store.approval(id: id ?? ""), approval.state == .pending {
            guard approval.createdAt.timeIntervalSinceNow > -Approval.lifetime else {
                throw ShellError(.notAllowed, "This request is too old to approve. Ask again without \(Self.decisionKey).")
            }
            guard ContinuousClock.now < end else { return .needsApproval(approval) }
            do { try await Task.sleep(for: .milliseconds(300)) } catch {
                // Whoever asked is gone, so approving it later would do nothing.
                try? store.withdraw(approvalID: approval.id)
                throw error
            }
        }
        return try await call(name, arguments: .object(fields), caller: caller)
    }
}

/// When outside AI tools may use the app: also while it is closed, only while it is open, or never.
public enum MCPAccess: String, Codable, Sendable, CaseIterable { case always, whileOpen, never }

// MARK: - Agents

/// What an agent reports while it answers.
public enum AgentEvent: Sendable, Hashable {
    case session(String)
    /// Text to add to the reply being written.
    case text(String)
    case toolStarted(name: String)
    case toolFinished(name: String, failed: Bool)
    case finished
}

/// One turn of a chat, for an `AgentRuntime`.
public struct AgentRequest: Sendable {
    public var prompt: String
    /// Earlier turns, for runtimes that keep no session of their own.
    public var history: [ChatMessage]
    public var session: String?
    public var systemPrompt: String
    /// The chat this turn belongs to; approvals carry it back.
    public var threadID: String?
    /// False for a request that is answered from its own text alone. The runtime then offers no tools at all.
    public var usesTools: Bool
    /// One of the runtime's own `models`. Nil lets it choose.
    public var model: String?
    /// Pictures added to the prompt. Text files are already part of `prompt` and of the messages in `history`.
    public var images: [ChatFile] = []
    /// The pictures of messages in `history` that have any, by message id.
    public var earlierImages: [String: [ChatFile]] = [:]
    public init(prompt: String, history: [ChatMessage] = [], session: String? = nil, systemPrompt: String = "", threadID: String? = nil, usesTools: Bool = true) {
        self.prompt = prompt; self.history = history; self.session = session; self.systemPrompt = systemPrompt; self.threadID = threadID; self.usesTools = usesTools
    }
}

/// A model an agent can answer with. `id` is what the agent itself calls it.
public struct AgentModel: Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public init(id: String, name: String) { self.id = id; self.name = name }
}

/// Whether an agent can be used, and what to do when it cannot.
public enum RuntimeStatus: Sendable, Hashable {
    case ready(detail: String), notInstalled, needsSetup(String)
    /// Cannot work on this Mac now, whatever the person does in the app. `settings` opens the place in System Settings that helps, if any.
    case unavailable(reason: String, settings: URL? = nil)
}

/// Something that answers in the chat: Claude Code, Codex or a model through an API key.
public protocol AgentRuntime: Sendable {
    /// "claude", "codex" or "api-key".
    var id: String { get }
    var name: String { get }
    func status() async -> RuntimeStatus
    /// What a person can choose from. Empty when there is no choice, or when it is not known now.
    func models() async -> [AgentModel]
    /// Whether it can look at pictures. Every runtime takes text files, because they become part of the message.
    var takesImages: Bool { get }
    /// Cancelling the task that reads the stream stops the agent.
    func send(_ request: AgentRequest) -> AsyncThrowingStream<AgentEvent, any Error>
}

public extension AgentRuntime {
    func models() async -> [AgentModel] { [] }
    var takesImages: Bool { false }
}

/// An outside AI tool the app can add itself to.
public protocol MCPClientSetup: Sendable {
    var id: String { get }
    var name: String { get }
    func isInstalled() async -> Bool
    func isConnected() async -> Bool
    func connect() async throws
    func disconnect() async throws
}

// MARK: - Integrations

/// How a person connects a service.
public enum ConnectorAuth: Sendable, Hashable {
    /// Bring your own client: the person or app maker supplies the client id (and secret when the provider needs one).
    case oauth(OAuthProvider)
    case token(label: String, help: String, helpURL: URL?)
}

/// How the browser hands the sign-in back.
public enum OAuthRedirect: Sendable, Hashable {
    /// `<url scheme>://oauth`
    case appScheme
    /// `http://127.0.0.1:<port>/`, for providers that refuse app schemes.
    case loopback
}

/// A service's browser sign-in: its addresses, scopes and rules.
public struct OAuthProvider: Sendable, Hashable {
    public var authorizeURL: URL
    public var tokenURL: URL
    public var scopes: [String]
    public var needsClientSecret: Bool
    /// Where a person registers their client.
    public var registerURL: URL?
    public var redirect: OAuthRedirect
    /// Sends the client ID and secret in the Authorization header, for providers that take them no other way.
    public var usesBasicClient: Bool
    public init(authorizeURL: URL, tokenURL: URL, scopes: [String], needsClientSecret: Bool, registerURL: URL? = nil,
                redirect: OAuthRedirect = .appScheme, usesBasicClient: Bool = false) {
        self.authorizeURL = authorizeURL; self.tokenURL = tokenURL; self.scopes = scopes
        self.needsClientSecret = needsClientSecret; self.registerURL = registerURL; self.redirect = redirect
        self.usesBasicClient = usesBasicClient
    }
}

/// What a sync brings in.
public struct SyncOutput: Sendable {
    /// Table name to rows. Each table replaces the one before it.
    public var tables: [String: [[String: JSONValue]]]
    /// Table name to a CSV, JSON or Parquet file. The caller deletes the files.
    public var files: [String: URL]
    public init(tables: [String: [[String: JSONValue]]] = [:], files: [String: URL] = [:]) { self.tables = tables; self.files = files }
}

/// One service the app can read from. It only talks to the service; storing the result is not its job.
public protocol Connector: Sendable {
    var id: String { get }
    var name: String { get }
    var summary: String { get }
    var symbol: String { get }
    var category: ConnectorCategory { get }
    /// Nil when there is nothing to say about how far it was tested.
    var status: ConnectorStatus? { get }
    var auth: ConnectorAuth { get }
    /// Checks the credential and returns the account's label.
    func verify(token: String) async throws -> String
    func sync(token: String, progress: @escaping @Sendable (Double?, String) -> Void) async throws -> SyncOutput
}

/// Signs in, stores the secret, syncs into the warehouse.
public protocol ConnectionManaging: Sendable {
    var connectors: [any Connector] { get }
    func connect(connectorID: String, token: String) async throws -> Connection
    /// For a `FormConnector` without a browser sign-in.
    func connect(connectorID: String, answers: [String: String]) async throws -> Connection
    /// Opens the system sign-in sheet. `answers` are those of a `FormConnector`.
    @MainActor func signIn(connectorID: String, answers: [String: String]?) async throws -> Connection
    /// A fresh sign-in for an expired connection; keeps its id and settings. Without `answers` it keeps those too.
    @MainActor func reconnect(_ connection: Connection, token: String?, answers: [String: String]?) async throws -> Connection
    /// The answers a connection was made with, without the secret ones.
    func answers(of connection: Connection) throws -> [String: String]
    /// Other answers for the same sign-in, checked with the service before they are saved. A secret that is left out stays as it was.
    func change(_ connection: Connection, answers: [String: String]) async throws -> Connection
    /// The warehouse tables it fills.
    func tables(of connection: Connection) throws -> [String]
    func disconnect(_ connection: Connection) async throws
    /// Changes only this setting, also while a sync saves the connection.
    func setAgentAccess(_ access: AgentAccess, for connectionID: String) throws
    /// Runs as a job with `request` `sync:<connection id>`. Pass the id of a queued job to finish that one.
    func sync(_ connection: Connection, jobID: String?) async throws
    func setOAuthClient(id: String, secret: String?, connectorID: String) throws
    func hasOAuthClient(connectorID: String) -> Bool
    /// The callback address a person registers with the provider. Nil for a token connector.
    func redirectAddress(connectorID: String) -> String?
}

public extension ConnectionManaging {
    @MainActor func signIn(connectorID: String) async throws -> Connection { try await signIn(connectorID: connectorID, answers: nil) }
    @MainActor func reconnect(_ connection: Connection, token: String?) async throws -> Connection { try await reconnect(connection, token: token, answers: nil) }
    func sync(_ connection: Connection) async throws { try await sync(connection, jobID: nil) }
}

// MARK: - Updates, licence, telemetry

/// A newer version and what changed in it.
public struct UpdateInfo: Sendable, Hashable {
    public var version: String
    public var notes: String
    public init(version: String, notes: String) { self.version = version; self.notes = notes }
}

/// Where the updater is now.
public enum UpdateState: Sendable, Hashable {
    case off(reason: String), idle(lastChecked: Date?), checking, available(UpdateInfo)
    case downloading(Double?), waitingForJobs(Int), installing, failed(String)
}

/// Finds, downloads and installs updates. ShellUpdates does it with Sparkle.
@MainActor public protocol UpdateControlling: AnyObject {
    var state: UpdateState { get }
    var checksAutomatically: Bool { get set }
    func check()
    /// Waits for running jobs, backs up, installs, relaunches.
    func install()
    func dismiss()
    /// Awaited before the app quits, so a waiting update never installs without its backup.
    func cancelBeforeQuitting() async
}

/// What the person's licence allows now.
public enum LicenceState: Sendable, Hashable {
    /// The app ships without the licence module.
    case notNeeded
    case trial(daysLeft: Int), trialEnded, licensed(name: String, updatesUntil: Date?), invalid(String)
    public var allowsUse: Bool { switch self { case .trialEnded, .invalid: false; default: true } }
}

/// A trial and signed licence keys, checked on this Mac.
public protocol LicenceManaging: Sendable {
    func state() -> LicenceState
    func startTrial() throws
    func activate(_ key: String) throws -> LicenceState
    func deactivate() throws
}

/// Usage statistics. Off without a server address, and off when the person says so.
public protocol TelemetrySending: Sendable {
    /// Names and counts only; never record contents. Dropped when usage statistics are off.
    func track(_ event: String, _ properties: [String: JSONValue])
    func flush() async
}

public extension TelemetrySending { func track(_ event: String) { track(event, [:]) } }
