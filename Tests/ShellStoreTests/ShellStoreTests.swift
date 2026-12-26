import Foundation
import GRDB
import ShellCore
import Testing
@testable import ShellStore

/// A folder of its own, removed at the end.
final class TestFolder: Sendable {
    let paths = AppPaths(root: FileManager.default.temporaryDirectory.appending(path: "shell-store-\(UUID().uuidString)", directoryHint: .isDirectory),
                         isIsolated: true)
    init() throws { try paths.createDirectories() }
    deinit { try? FileManager.default.removeItem(at: paths.root) }

    func store() throws -> SQLiteStore { try SQLiteStore(url: paths.database, migrations: Self.appMigrations) }

    static func appMigrations(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("1-projects") { db in
            try db.create(table: "project") { t in
                t.primaryKey("id", .text)
                t.column("name", .text).notNull()
            }
        }
    }

    /// Runs SQL in another process, as the MCP helper would.
    func outside(_ sql: String) throws {
        let tool = try Process.run(URL(filePath: "/usr/bin/sqlite3"), arguments: [paths.database.path, "PRAGMA busy_timeout=5000; " + sql])
        tool.waitUntilExit()
        try #require(tool.terminationStatus == 0)
    }
}

struct Project: Codable, FetchableRecord, PersistableRecord, Equatable { var id: String; var name: String }

/// The next areas a stream gives within `seconds`.
func collect(_ stream: AsyncStream<StoreArea>, seconds: Double) async -> [StoreArea] {
    let reader = Task { var found: [StoreArea] = []; for await area in stream { found.append(area) }; return found }
    try? await Task.sleep(for: .seconds(seconds))
    reader.cancel()
    return await reader.value
}

/// Whole milliseconds, which is what the file keeps.
let moment = Date(timeIntervalSince1970: 1_800_000_000.25)

struct RecordTests {
    @Test func recordsRoundTrip() throws {
        let folder = try TestFolder(), store = try folder.store()
        let connection = Connection(connectorID: "crm", label: "Søren", status: .expired, agentAccess: .readWrite,
                                    lastSyncedAt: moment, lastError: "late", createdAt: moment)
        let job = Job(title: "Import", state: .queued, request: "sync:1", progress: 0.5, route: Route("apps"), startedAt: moment)
        let approval = Approval(tool: "t", summary: "s", arguments: ["n": 1, "list": [true, nil, "é"]], requestedBy: "Chat", threadID: "t1", createdAt: .now)
        try store.save(connection); try store.save(job); try store.save(approval)
        #expect(try store.connections() == [connection])
        #expect(try store.jobs(limit: 5) == [job])
        #expect(try store.approval(id: approval.id)?.arguments == approval.arguments)
        #expect(try store.approval(id: approval.id)?.threadID == "t1")
        try store.setValue(["a": 1], forKey: "k")
        #expect(try store.value([String: Int].self, forKey: "k") == ["a": 1])
        try store.set(nil, forKey: "k")
        #expect(try store.data(forKey: "k") == nil)
        try store.deleteConnection(id: connection.id)
        #expect(try store.connections().isEmpty)
    }

    @Test func savingAThreadAgainKeepsItsMessages() throws {
        let folder = try TestFolder(), store = try folder.store()
        var thread = ChatThread(title: "One", runtimeID: "claude")
        try store.save(thread)
        for text in ["1", "2", "3"] { try store.save(ChatMessage(threadID: thread.id, role: .user, text: text, createdAt: moment)) }
        thread.title = "Two"
        try store.save(thread)
        #expect(try store.threads().map(\.title) == ["Two"])
        #expect(try store.messages(threadID: thread.id).map(\.text) == ["1", "2", "3"])
        let failed = ChatMessage(threadID: thread.id, role: .error, text: "4", failed: true, errorKind: .signInExpired, createdAt: moment)
        try store.save(failed)
        #expect(try store.messages(threadID: thread.id).last == failed)
        try store.deleteMessage(id: failed.id)
        #expect(try store.messages(threadID: thread.id).count == 3)
        try store.deleteThread(id: thread.id)
        #expect(try store.messages(threadID: thread.id).isEmpty)
        #expect(throws: (any Error).self) { try store.save(ChatMessage(threadID: thread.id, role: .assistant, text: "late")) }
    }

    @Test func filesArePrivate() throws {
        let folder = try TestFolder(), store = try folder.store()
        try store.setValue(1, forKey: "k")
        for suffix in ["", "-wal", "-shm"] {
            let mode = try FileManager.default.attributesOfItem(atPath: store.url.path + suffix)[.posixPermissions] as? Int
            #expect(mode == 0o600, "\(suffix)")
        }
    }

    @Test func openingAtOnceRunsEachMigrationOnce() async throws {
        let folder = try TestFolder()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<6 { group.addTask { try folder.store().setValue(i, forKey: "k\(i)") } }
            try await group.waitForAll()
        }
        let store = try folder.store()
        for i in 0..<6 { #expect(try store.value(Int.self, forKey: "k\(i)") == i) }
    }

    @Test func openingForgetsOldHistory() throws {
        let folder = try TestFolder(), day: TimeInterval = 86_400
        do {
            let store = try folder.store()
            try store.pool.write { db in
                for i in 0..<510 {
                    try Job(id: "\(i)", title: "", state: .finished, startedAt: moment + Double(i)).insert(db)
                }
                try Job(id: "waiting", title: "", state: .queued, startedAt: moment - 1).insert(db)
            }
            func add(_ id: String, _ state: Approval.State, days: Double, decided: Bool) throws {
                let date = Date.now - days * day
                try store.save(Approval(id: id, tool: "t", summary: "", arguments: [:], requestedBy: "Chat", state: state,
                                        createdAt: date - Approval.lifetime / 2, decidedAt: decided ? date : nil))
            }
            for (name, days) in [("old", 31.0), ("new", 29.0)] {
                for state in [Approval.State.used, .rejected] { try add("\(name) \(state)", state, days: days, decided: true) }
                try add("\(name) pending", .pending, days: days, decided: false)
            }
            try add("now", .pending, days: 0, decided: false)
        }
        let store = try folder.store()
        let jobs = try store.jobs(limit: 1000)
        #expect(jobs.count == 501 && jobs.first?.id == "509" && jobs[499].id == "10" && jobs.last?.id == "waiting")
        #expect(try Set(store.approvals(state: nil).map(\.id)) == ["new used", "new rejected", "new pending", "now"])
    }

    /// A file from before the shell gave up its own list of notifications and its page for SQL.
    @Test func anOlderFileLosesOnlyWhatIsGone() throws {
        let folder = try TestFolder()
        do {
            var old = DatabaseMigrator()
            Schema.register(in: &old)
            let queue = try DatabaseQueue(path: folder.paths.database.path)
            try old.migrate(queue, upTo: "shell-3")
            try queue.write { db in
                try db.execute(sql: "INSERT INTO shell_job (id, title, state, startedAt) VALUES ('j', 'Import', 'finished', '2026-01-01 00:00:00.000')")
                try db.execute(sql: "INSERT INTO shell_notice (id, kind, title, body, createdAt) VALUES ('n', 'success', 'Import', '', '2026-01-01')")
                try db.execute(sql: "INSERT INTO shell_query (id, name, source, sql, createdAt, updatedAt) VALUES ('q', 'All', 'data', 'SELECT 1', '2026-01-01', '2026-01-01')")
            }
        }
        let store = try folder.store()
        let jobs = try store.jobs(limit: 5)
        #expect(jobs.map(\.id) == ["j"] && jobs.first?.title == "Import" && jobs.first?.trigger == .person)
        #expect(try store.pool.read { db in try ["shell_notice", "shell_query", "shell_query_run"].allSatisfy { try !db.tableExists($0) } })
        try store.save(Job(title: "Next"))
        #expect(try store.jobs(limit: 5).count == 2)
    }

    @Test func dataFromANewerVersionIsRefused() throws {
        let folder = try TestFolder()
        _ = try folder.store()
        let error = #expect(throws: ShellError.self) { try SQLiteStore(url: folder.paths.database) }
        #expect(error?.kind == .unavailable)
    }
}

struct ApprovalTests {
    @Test func usedOnceForExactlyTheseArguments() throws {
        let folder = try TestFolder(), store = try folder.store()
        let approval = Approval(tool: "delete_project", summary: "Delete", arguments: ["id": "1", "n": 2], requestedBy: "Chat")
        try store.save(approval)
        func consume(_ tool: String = "delete_project", _ arguments: JSONValue = ["n": 2, "id": "1"]) throws -> Bool {
            try store.consume(approvalID: approval.id, tool: tool, arguments: arguments)
        }
        #expect(try !consume(), "not approved yet")
        try store.decide(approvalID: approval.id, approve: true)
        #expect(try !consume("other"))
        #expect(try !consume("delete_project", ["id": "2", "n": 2]))
        #expect(throws: ShellError.self) { try consume("delete_project", ["n": .number(.infinity)]) }
        #expect(try consume())
        #expect(try !consume())
        #expect(try store.approval(id: approval.id)?.state == .used)
        #expect(throws: ShellError.self) { try store.decide(approvalID: approval.id, approve: true) }
        #expect(throws: (any Error).self, "saving again must not revive it") { try store.save(approval) }
    }

    @Test func expires() throws {
        let folder = try TestFolder(), store = try folder.store()
        let old = Date.now - Approval.lifetime - 1
        let pending = Approval(tool: "t", summary: "", arguments: [:], requestedBy: "Chat", createdAt: old)
        let approved = Approval(tool: "t", summary: "", arguments: [:], requestedBy: "Chat", state: .approved, createdAt: old)
        let fresh = Approval(tool: "t", summary: "", arguments: [:], requestedBy: "Chat")
        for approval in [pending, approved, fresh] { try store.save(approval) }
        #expect(throws: ShellError.self) { try store.decide(approvalID: pending.id, approve: true) }
        #expect(try !store.consume(approvalID: approved.id, tool: "t", arguments: [:]))
        #expect(try store.approvals(state: .pending).map(\.id) == [fresh.id])
        #expect(try Set(store.approvals(state: .expired).map(\.id)) == [pending.id, approved.id])
        #expect(try store.approvals(state: nil).count == 3)
    }

    @Test func aWithdrawnRequestCannotBeApproved() throws {
        let folder = try TestFolder(), store = try folder.store()
        let waiting = Approval(tool: "t", summary: "", arguments: [:], requestedBy: "Chat"), approved = Approval(tool: "t", summary: "", arguments: [:], requestedBy: "Chat")
        for approval in [waiting, approved] { try store.save(approval) }
        try store.decide(approvalID: approved.id, approve: true)
        for id in [waiting.id, approved.id, "unknown"] { try store.withdraw(approvalID: id) }
        #expect(try store.approval(id: waiting.id)?.state == .expired)
        #expect(throws: ShellError.self) { try store.decide(approvalID: waiting.id, approve: true) }
        #expect(try store.approval(id: approved.id)?.state == .approved, "only a pending one")
    }

    /// Two stores on one file take the same locks as two processes.
    @Test func onlyOneOfManyWins() async throws {
        let folder = try TestFolder(), app = try folder.store(), helper = try folder.store()
        for _ in 0..<20 {
            let approval = Approval(tool: "t", summary: "", arguments: ["a": 1], requestedBy: "Chat")
            try app.save(approval)
            let decided = await wins(app, helper) { _ = try $0.decide(approvalID: approval.id, approve: true); return true }
            #expect(decided == 1)
            let used = await wins(app, helper) { try $0.consume(approvalID: approval.id, tool: "t", arguments: ["a": 1]) }
            #expect(used == 1)
        }
    }

    private func wins(_ a: SQLiteStore, _ b: SQLiteStore, _ work: @escaping @Sendable (SQLiteStore) throws -> Bool) async -> Int {
        await withTaskGroup(of: Bool.self) { group in
            for i in 0..<6 { group.addTask { (try? work(i.isMultiple(of: 2) ? a : b)) ?? false } }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
    }
}

@Suite(.serialized) struct ChangeTests {
    @Test func ownWritesGiveTheirArea() async throws {
        let folder = try TestFolder(), store = try folder.store()
        let stream = store.changes([.records, .jobs, .chats])
        let collected = Task { await collect(stream, seconds: 1) }
        try await Task.sleep(for: .seconds(0.4))
        for i in 0..<50 { try await store.pool.write { try Project(id: "\(i)", name: "x").insert($0) } }
        try store.setValue(1, forKey: "not asked for")
        try? await store.pool.write { db in
            try Job(title: "rolled back").insert(db)
            throw CancellationError()
        }
        let areas = await collected.value
        #expect(Set(areas.prefix(3)) == [.records, .jobs, .chats], "each once at the start")
        #expect(areas.dropFirst(3).allSatisfy { $0 == .records } && areas.count > 3)
    }

    @Test func writesByAnotherProcessArrive() async throws {
        let folder = try TestFolder(), store = try folder.store()
        let stream = store.changes([.records, .approvals])
        let collected = Task { await collect(stream, seconds: 3) }
        try await Task.sleep(for: .seconds(1))
        try folder.outside("INSERT INTO project VALUES ('p', 'from outside')")
        let areas = await collected.value
        #expect(areas.count == 4 && Set(areas.suffix(2)) == [.records, .approvals], "\(areas)")
        #expect(try await store.pool.read { try Project.fetchAll($0) } == [Project(id: "p", name: "from outside")])
    }

    @Test func aQuietStoreStaysQuiet() async throws {
        let folder = try TestFolder(), store = try folder.store()
        try store.setValue(1, forKey: "k")
        let areas = await collect(store.changes([.settings]), seconds: 1.5)
        #expect(areas == [.settings])
    }
}
