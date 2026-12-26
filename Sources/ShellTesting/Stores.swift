import Foundation
import ShellCore
import Synchronization

/// Every record in memory, with the same approval rules as the real store.
public final class InMemoryStore: RecordStore {
    private struct Contents {
        var settings: [String: Data] = [:]
        var connections: [Connection] = [], threads: [ChatThread] = [], messages: [ChatMessage] = []
        var approvals: [Approval] = [], jobs: [Job] = []
        /// Contents of attachments, with the message each belongs to.
        var files: [String: (messageID: String, data: Data)] = [:]
        var watchers: [UUID: (areas: Set<StoreArea>, stream: AsyncStream<StoreArea>.Continuation)] = [:]

        mutating func removeMessages(_ isGone: (ChatMessage) -> Bool) {
            let gone = Set(messages.filter(isGone).map(\.id))
            messages.removeAll { gone.contains($0.id) }
            files = files.filter { !gone.contains($0.value.messageID) }
        }
    }
    private let contents = Mutex(Contents())

    public init(connections: [Connection] = [], threads: [ChatThread] = [], messages: [ChatMessage] = [], approvals: [Approval] = [],
                jobs: [Job] = []) {
        contents.withLock {
            $0.connections = connections; $0.threads = threads; $0.messages = messages
            $0.approvals = approvals; $0.jobs = jobs
        }
    }

    public func changes(_ areas: Set<StoreArea>) -> AsyncStream<StoreArea> {
        let (stream, continuation) = AsyncStream<StoreArea>.makeStream()
        let id = UUID()
        contents.withLock { $0.watchers[id] = (areas, continuation) }
        continuation.onTermination = { [weak self] _ in self?.contents.withLock { $0.watchers[id] = nil } }
        areas.forEach { continuation.yield($0) }
        return stream
    }

    private func write<T: Sendable>(_ area: StoreArea, _ change: (inout Contents) throws -> sending T) rethrows -> T {
        let (result, watchers) = try contents.withLock { contents in
            (try change(&contents), contents.watchers.values.filter { $0.areas.contains(area) }.map(\.stream))
        }
        watchers.forEach { $0.yield(area) }
        return result
    }

    private static func put<T: Identifiable>(_ item: T, in list: inout [T]) {
        if let i = list.firstIndex(where: { $0.id == item.id }) { list[i] = item } else { list.append(item) }
    }

    public func data(forKey key: String) throws -> Data? { contents.withLock { $0.settings[key] } }
    public func set(_ data: Data?, forKey key: String) throws { write(.settings) { $0.settings[key] = data } }

    public func connections() throws -> [Connection] { contents.withLock { $0.connections }.sorted { $0.createdAt < $1.createdAt } }
    public func save(_ connection: Connection) throws { write(.connections) { Self.put(connection, in: &$0.connections) } }
    public func deleteConnection(id: String) throws { write(.connections) { $0.connections.removeAll { $0.id == id } } }

    public func threads() throws -> [ChatThread] { contents.withLock { $0.threads }.sorted { $0.updatedAt > $1.updatedAt } }
    public func messages(threadID: String) throws -> [ChatMessage] {
        contents.withLock { $0.messages.filter { $0.threadID == threadID } }.sorted { $0.createdAt < $1.createdAt }
    }
    public func save(_ thread: ChatThread) throws { write(.chats) { Self.put(thread, in: &$0.threads) } }
    public func save(_ message: ChatMessage) throws { write(.chats) { Self.put(message, in: &$0.messages) } }
    public func save(_ message: ChatMessage, files: [ChatFile]) throws {
        write(.chats) { contents in
            Self.put(message, in: &contents.messages)
            for file in files { contents.files[file.id] = (message.id, file.data) }
        }
    }
    public func attachment(id: String) throws -> Data? { contents.withLock { $0.files[id]?.data } }
    public func deleteThread(id: String) throws {
        write(.chats) { contents in contents.threads.removeAll { $0.id == id }; contents.removeMessages { $0.threadID == id } }
    }
    public func deleteMessage(id: String) throws { write(.chats) { $0.removeMessages { $0.id == id } } }

    public func approvals(state: Approval.State?) throws -> [Approval] {
        contents.withLock { $0.approvals }.map(Self.aged).filter { state == nil || $0.state == state }.sorted { $0.createdAt > $1.createdAt }
    }
    public func approval(id: String) throws -> Approval? { contents.withLock { $0.approvals.first { $0.id == id } }.map(Self.aged) }
    public func save(_ approval: Approval) throws {
        try write(.approvals) {
            guard !$0.approvals.contains(where: { $0.id == approval.id }) else { throw ShellError(.invalid, "This request was already saved.") }
            $0.approvals.append(approval)
        }
    }

    @discardableResult public func decide(approvalID: String, approve: Bool) throws -> Approval {
        let decided: Approval? = write(.approvals) { contents in
            guard let i = contents.approvals.firstIndex(where: { $0.id == approvalID }), contents.approvals[i].state == .pending else { return nil }
            guard Self.isLive(contents.approvals[i]) else { contents.approvals[i].state = .expired; return nil }
            contents.approvals[i].state = approve ? .approved : .rejected; contents.approvals[i].decidedAt = .now
            return contents.approvals[i]
        }
        guard let decided else { throw ShellError(.notAllowed, "This request is no longer waiting for an answer.") }
        return decided
    }

    public func withdraw(approvalID: String) throws {
        write(.approvals) { contents in
            for i in contents.approvals.indices where contents.approvals[i].id == approvalID && contents.approvals[i].state == .pending {
                contents.approvals[i].state = .expired
            }
        }
    }

    public func consume(approvalID: String, tool: String, arguments: JSONValue) throws -> Bool {
        write(.approvals) { contents in
            guard let i = contents.approvals.firstIndex(where: { $0.id == approvalID }), contents.approvals[i].state == .approved,
                  contents.approvals[i].tool == tool, contents.approvals[i].arguments.canonicalText == arguments.canonicalText,
                  Self.isLive(contents.approvals[i]) else { return false }
            contents.approvals[i].state = .used
            return true
        }
    }
    private static func isLive(_ approval: Approval) -> Bool { approval.createdAt.timeIntervalSinceNow > -Approval.lifetime }
    /// Too old to approve or use reads as expired.
    private static func aged(_ approval: Approval) -> Approval {
        guard [.pending, .approved].contains(approval.state), !isLive(approval) else { return approval }
        var approval = approval
        approval.state = .expired
        return approval
    }

    public func jobs(limit: Int) throws -> [Job] { Array(contents.withLock { $0.jobs }.sorted { $0.startedAt > $1.startedAt }.prefix(limit)) }
    public func save(_ job: Job) throws { write(.jobs) { Self.put(job, in: &$0.jobs) } }

    fileprivate func erase() { for area in StoreArea.allCases { write(area) { $0 = Contents(watchers: $0.watchers) } } }

    fileprivate func everything() -> JSONValue {
        func json(_ value: some Encodable) -> JSONValue { (try? JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))) ?? .null }
        return contents.withLock { ["connections": json($0.connections), "threads": json($0.threads), "messages": json($0.messages)] }
    }
}

public final class InMemorySecrets: SecretStore {
    public let storageNote: String? = "Keys are kept in memory until the app closes."
    private let secrets: Mutex<[String: String]>
    /// False plays a person who refuses Touch ID.
    private let allowsReveal: Bool
    public init(_ secrets: [String: String] = [:], allowsReveal: Bool = true) { self.secrets = Mutex(secrets); self.allowsReveal = allowsReveal }
    public func set(_ secret: String, for key: String) throws { secrets.withLock { $0[key] = secret } }
    public func secret(for key: String) throws -> String? { secrets.withLock { $0[key] } }
    public func delete(_ key: String) throws { secrets.withLock { $0[key] = nil } }
    public func deleteAll() throws { secrets.withLock { $0 = [:] } }
    public func reveal(_ key: String, reason: String) async throws -> String? {
        guard allowsReveal else { throw ShellError(.notAllowed, "The key stays hidden.") }
        return try secret(for: key)
    }
}

/// Backups are copies in memory. Export writes a real folder.
public final class InMemoryVault: DataVault {
    private let store: InMemoryStore
    private let secrets: (any SecretStore)?
    private let saved = Mutex<[(info: BackupInfo, records: JSONValue)]>([])
    public init(store: InMemoryStore, secrets: (any SecretStore)? = nil) { self.store = store; self.secrets = secrets }

    public func backUp(reason: String) async throws -> URL {
        let url = URL(filePath: "/in-memory/\(UUID().uuidString)"), records = store.everything()
        let info = BackupInfo(url: url, createdAt: .now, reason: reason, bytes: Int64(records.canonicalText.utf8.count))
        saved.withLock { $0.insert((info, records), at: 0) }
        return url
    }
    public func backups() throws -> [BackupInfo] { saved.withLock { $0.map(\.info) } }
    public func restore(_ backup: BackupInfo) async throws {
        guard let records = saved.withLock({ $0.first { $0.info.id == backup.id }?.records }) else { throw ShellError(.notFound, "This backup is gone.") }
        func read<T: Decodable>(_ key: String, _ type: T.Type) throws -> [T] { try JSONDecoder().decode([T].self, from: JSONEncoder().encode(records[key] ?? [])) }
        let connections = try read("connections", Connection.self), threads = try read("threads", ChatThread.self)
        let messages = try read("messages", ChatMessage.self)
        store.erase()
        try connections.forEach(store.save); try threads.forEach(store.save); try messages.forEach(store.save)
    }
    public func exportAll(to folder: URL) async throws -> URL {
        let target = folder.appending(path: "Export", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try Data(store.everything().prettyText.utf8).write(to: target.appending(path: "records.json"))
        return target
    }
    public func deleteEverything() async throws { store.erase(); try secrets?.deleteAll() }
}

/// Keeps tables, but runs no SQL: a query gives the rows of the first table it names, or the answer you set for that exact text.
public final class InMemoryWarehouse: Warehouse {
    private struct Table { var info: TableInfo; var rows: [[JSONValue]] }
    private let tables_ = Mutex<[String: Table]>([:])
    private let answers: [String: QueryResult]
    public init(tables: [String: [[String: JSONValue]]] = [:], answers: [String: QueryResult] = [:]) {
        self.answers = answers
        tables_.withLock { all in for (name, rows) in tables { all[name] = Self.table(name, rows) } }
    }

    private static func table(_ name: String, _ rows: [[String: JSONValue]]) -> Table {
        let columns = Set(rows.flatMap(\.keys)).sorted().map { key in
            let sample = rows.lazy.compactMap { $0[key] }.first { $0 != .null }
            let type = switch sample { case .number: "DOUBLE"; case .bool: "BOOLEAN"; default: "VARCHAR" }
            return TableInfo.Column(name: key, type: type)
        }
        return Table(info: TableInfo(name: name, rows: Int64(rows.count), columns: columns), rows: rows.map { row in columns.map { row[$0.name] ?? .null } })
    }

    public func tables() async throws -> [TableInfo] { tables_.withLock { $0.values.map(\.info) }.sorted { $0.name < $1.name } }

    public func query(_ sql: String, limit: Int) async throws -> QueryResult {
        if let answer = answers[sql] { return answer }
        guard sql.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("select") else {
            throw ShellError(.notAllowed, "Only SELECT statements can run here.")
        }
        let named = named(in: sql)
        guard let table = tables_.withLock({ $0.first { named.contains($0.key) }?.value }) else { throw ShellError(.notFound, "There is no such table.") }
        return QueryResult(columns: table.info.columns, rows: Array(table.rows.prefix(limit)), truncated: table.rows.count > limit, seconds: 0.01)
    }

    public func tablesRead(by sql: String) async throws -> Set<String> { named(in: sql) }
    private func named(in sql: String) -> Set<String> {
        let words = Set(sql.components(separatedBy: CharacterSet.alphanumerics.union(["_"]).inverted))
        return tables_.withLock { words.intersection($0.keys) }
    }

    /// JSON only: an array of objects.
    public func importFile(_ url: URL, table: String) async throws -> TableInfo {
        guard let rows = try? JSONDecoder().decode([[String: JSONValue]].self, from: Data(contentsOf: url)) else {
            throw ShellError(.invalid, "This test warehouse reads JSON files only.")
        }
        return try await importRows(rows, table: table)
    }
    public func importRows(_ rows: [[String: JSONValue]], table: String) async throws -> TableInfo {
        let made = Self.table(table, rows)
        tables_.withLock { $0[table] = made }
        return made.info
    }
    public func export(_ sql: String, to url: URL, format: ExportFormat) async throws {
        guard format == .json else { throw ShellError(.unavailable, "This test warehouse writes JSON files only.") }
        let result = try await query(sql, limit: .max)
        let rows = result.rows.map { row in JSONValue.object(Dictionary(zip(result.columns.map(\.name), row), uniquingKeysWith: { $1 })) }
        try Data(JSONValue.array(rows).prettyText.utf8).write(to: url)
    }
    public func dropTable(_ name: String) async throws { tables_.withLock { $0[name] = nil } }
}
