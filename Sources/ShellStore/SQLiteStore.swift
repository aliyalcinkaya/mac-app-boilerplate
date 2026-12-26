import Foundation
import GRDB
import ShellCore

/// Every small record in one SQLite file, shared by the app and its MCP helper.
///
/// The app keeps its own records in the same file: register migrations, then read and write through `pool` with GRDB.
///
///     let store = try SQLiteStore(url: paths.database) { migrator in
///         migrator.registerMigration("1-projects") { db in try db.create(table: "project") { … } }
///     }
///
/// Give the app and the helper the same migrations. Table names starting with `shell_` are taken, and secrets never
/// belong here: they go in a `SecretStore`.
public final class SQLiteStore: RecordStore {
    /// The app's own reads and writes go through this. Writes to its tables show up in `changes([.records])`,
    /// except to `WITHOUT ROWID` tables, which SQLite does not report.
    public let pool: DatabasePool
    public let url: URL
    private let migrator: DatabaseMigrator
    private let hub = ChangeHub()
    private let observer: ChangeObserver
    private let watcher: OutsideWriteWatcher

    /// What opening throws when the file is damaged or could not be upgraded. `FileVault.restoreNewestBackup` may help then, and
    /// only then: not with a file that is locked, that may not be read, or that a newer version saved.
    public static var damaged: ShellError {
        ShellError(.invalid, String(localized: "The app’s data is damaged, or it could not be prepared for this version."),
                   recovery: String(localized: "Restore a backup."))
    }

    /// Before it upgrades an existing file, it saves a copy in the Backups folder beside it.
    public convenience init(url: URL, migrations: (inout DatabaseMigrator) -> Void = { _ in }) throws {
        var migrator = DatabaseMigrator()
        Schema.register(in: &migrator)
        migrations(&migrator)
        try self.init(url: url, migrator: migrator, backups: AppPaths(root: url.deletingLastPathComponent()).backups)
    }

    /// `backups` nil upgrades without a copy, for a file that is a copy itself.
    init(url: URL, migrator: DatabaseMigrator, backups: URL?) throws {
        self.url = url; self.migrator = migrator
        var configuration = Configuration()
        // The helper may be writing; wait for it instead of failing.
        configuration.busyMode = .timeout(5)
        pool = try Self.locked(url) {
            if !FileManager.default.fileExists(atPath: url.path) {
                // Private from the first byte. SQLite gives its -wal and -shm files the same mode.
                guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                    throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
                }
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            let pool: DatabasePool
            do {
                pool = try DatabasePool(path: url.path, configuration: configuration)
                guard try !pool.read(migrator.hasBeenSuperseded) else {
                    throw ShellError(.unavailable, String(localized: "This data was saved by a newer version of the app."),
                                     recovery: String(localized: "Install the latest version, then try again."))
                }
                try Self.upgrade(pool, migrator, backups)
            } catch let error as DatabaseError where Self.isAboutTheFile(error) { throw error }
            catch let error as DatabaseError {
                ShellLog.logger("store").error("The database did not open: \(error.localizedDescription, privacy: .public)")
                throw Self.damaged
            }
            // Housekeeping must not keep the app from opening.
            do { try pool.write(Schema.prune) } catch {
                ShellLog.logger("store").error("Old history was not removed: \(error.localizedDescription, privacy: .public)")
            }
            return pool
        }
        let observer = ChangeObserver(hub: hub)
        self.observer = observer
        pool.writeWithoutTransaction { $0.add(transactionObserver: observer) }
        watcher = try OutsideWriteWatcher(pool: pool, hub: hub)
    }

    /// Nothing is wrong with the data itself: the file is in use, or the disk is full or does not allow it.
    private static func isAboutTheFile(_ error: DatabaseError) -> Bool {
        [.SQLITE_BUSY, .SQLITE_LOCKED, .SQLITE_PERM, .SQLITE_AUTH, .SQLITE_READONLY, .SQLITE_CANTOPEN, .SQLITE_FULL, .SQLITE_IOERR,
         .SQLITE_NOMEM, .SQLITE_INTERRUPT].contains(error.resultCode)
    }

    /// The updater's own backup can be missing: the app may have crashed while the update waited, or was replaced by hand.
    private static func upgrade(_ pool: DatabasePool, _ migrator: DatabaseMigrator, _ backups: URL?) throws {
        let applied = try pool.read(migrator.appliedMigrations)
        guard let backups, !applied.isEmpty, applied.count < migrator.migrations.count else { return try migrator.migrate(pool) }
        let work = try BackupFolder.work(in: backups)
        defer { try? FileManager.default.removeItem(at: work) }
        let file = work.appending(path: BackupFolder.recordsFile)
        try copy(pool, to: file)
        let copy = try DatabaseQueue(path: file.path)
        try copy.inDatabase(checkForDamage)
        try copy.close()
        // Only the records, so restoring it leaves the tables alone.
        let backup = try BackupFolder.finish(work, in: backups, .init(createdAt: .now, reason: String(localized: "Before the data was upgraded"), parts: []))
        do { try migrator.migrate(pool) } catch {
            // Nothing changed, so the copy is of no use. One for each try would push the good backups off the list.
            if (try? pool.read(migrator.appliedMigrations)) == applied { try? FileManager.default.removeItem(at: backup) }
            throw error
        }
    }

    private static func checkForDamage(_ db: Database) throws {
        guard try String.fetchOne(db, sql: "PRAGMA quick_check(1)") == "ok" else { throw DatabaseError(resultCode: .SQLITE_CORRUPT) }
    }

    /// One process opens and upgrades the file at a time, so the app and the helper never run the same migration twice.
    static func locked<T>(_ url: URL, _ work: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let fd = open(url.path + "-lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) } // also releases the lock
        while flock(fd, LOCK_EX) != 0 {
            guard errno == EINTR else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        return try work()
    }

    // MARK: Changes

    /// Yields each of `areas` once at the start, then after writes. Writes close together arrive as one.
    /// SQLite cannot say what another process changed, so an outside write yields every area.
    public func changes(_ areas: Set<StoreArea>) -> AsyncStream<StoreArea> {
        watcher.start()
        return hub.stream(areas)
    }

    // MARK: Settings

    public func data(forKey key: String) throws -> Data? {
        try pool.read { try Data.fetchOne($0, sql: "SELECT value FROM shell_setting WHERE key = ?", arguments: [key]) }
    }

    public func set(_ data: Data?, forKey key: String) throws {
        try pool.write { db in
            if let data {
                try db.execute(sql: "INSERT INTO shell_setting VALUES (?, ?) ON CONFLICT DO UPDATE SET value = excluded.value",
                               arguments: [key, data])
            } else {
                try db.execute(sql: "DELETE FROM shell_setting WHERE key = ?", arguments: [key])
            }
        }
    }

    // MARK: Connections

    public func connections() throws -> [Connection] {
        try pool.read { try Connection.order(sql: "createdAt, rowid").fetchAll($0) }
    }
    public func save(_ connection: Connection) throws { try pool.write { try connection.save($0) } }
    public func deleteConnection(id: String) throws { _ = try pool.write { try Connection.deleteOne($0, key: id) } }

    // MARK: Chats

    /// Newest first.
    public func threads() throws -> [ChatThread] {
        try pool.read { try ChatThread.order(sql: "updatedAt DESC, rowid DESC").fetchAll($0) }
    }
    /// Oldest first.
    public func messages(threadID: String) throws -> [ChatMessage] {
        try pool.read { try ChatMessage.filter(sql: "threadID = ?", arguments: [threadID]).order(sql: "createdAt, rowid").fetchAll($0) }
    }
    public func save(_ thread: ChatThread) throws { try pool.write { try thread.save($0) } }
    /// Throws when the thread is gone, so a late reply never outlives a deleted chat.
    public func save(_ message: ChatMessage) throws { try pool.write { try message.save($0) } }
    public func save(_ message: ChatMessage, files: [ChatFile]) throws {
        try pool.write { db in
            try message.save(db)
            for file in files {
                try db.execute(sql: "INSERT INTO shell_attachment VALUES (?, ?, ?) ON CONFLICT DO UPDATE SET data = excluded.data",
                               arguments: [file.id, message.id, file.data])
            }
        }
    }
    public func attachment(id: String) throws -> Data? {
        try pool.read { try Data.fetchOne($0, sql: "SELECT data FROM shell_attachment WHERE id = ?", arguments: [id]) }
    }
    /// Deletes its messages too.
    public func deleteThread(id: String) throws { _ = try pool.write { try ChatThread.deleteOne($0, key: id) } }

    public func deleteMessage(id: String) throws { _ = try pool.write { try ChatMessage.deleteOne($0, key: id) } }

    // MARK: Approvals

    /// Newest first. Requests older than `Approval.lifetime` read as expired.
    public func approvals(state: Approval.State?) throws -> [Approval] {
        try pool.read { db in
            // An expired one may still be stored as pending or approved, so only the other states can be picked in SQL.
            let filter = state.map { $0 == .expired ? "state IN ('pending', 'approved', 'expired')" : "state = '\($0.rawValue)'" } ?? "1"
            let found = try Approval.fetchAll(db, sql: "SELECT * FROM shell_approval WHERE \(filter) ORDER BY createdAt DESC, rowid DESC")
            return state == nil ? found : found.filter { $0.state == state }
        }
    }

    public func approval(id: String) throws -> Approval? { try pool.read { try Self.approval(id, $0) } }

    private static func approval(_ id: String, _ db: Database) throws -> Approval? {
        try Approval.fetchOne(db, sql: "SELECT * FROM shell_approval WHERE id = ?", arguments: [id])
    }

    /// Adds a request. Throws when the id exists: only `decide`, `withdraw` and `consume` change one.
    public func save(_ approval: Approval) throws {
        let arguments = try Self.exactText(approval.arguments)
        try pool.write {
            try $0.execute(sql: """
                INSERT INTO shell_approval (id, tool, summary, arguments, requestedBy, threadID, state, createdAt, decidedAt)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [approval.id, approval.tool, approval.summary, arguments, approval.requestedBy,
                                 approval.threadID, approval.state.rawValue, approval.createdAt, approval.decidedAt])
        }
    }

    @discardableResult public func decide(approvalID: String, approve: Bool) throws -> Approval {
        // `write` takes SQLite's write lock before it reads, so two processes cannot both see it as pending.
        try pool.write { db in
            guard var approval = try Self.approval(approvalID, db) else {
                throw ShellError(.notFound, String(localized: "This request no longer exists."))
            }
            guard approval.state == .pending else {
                throw approval.state == .expired
                    ? ShellError(.notAllowed, String(localized: "This request has expired."), recovery: String(localized: "Ask for the change again."))
                    : ShellError(.notAllowed, String(localized: "This request was already decided."))
            }
            approval.state = approve ? .approved : .rejected
            approval.decidedAt = .now
            try db.execute(sql: "UPDATE shell_approval SET state = ?, decidedAt = ? WHERE id = ?",
                           arguments: [approval.state.rawValue, approval.decidedAt, approvalID])
            return approval
        }
    }

    public func withdraw(approvalID: String) throws {
        try pool.write { try $0.execute(sql: "UPDATE shell_approval SET state = 'expired' WHERE id = ? AND state = 'pending'", arguments: [approvalID]) }
    }

    public func consume(approvalID: String, tool: String, arguments: JSONValue) throws -> Bool {
        let arguments = try Self.exactText(arguments)
        return try pool.write { db in
            try db.execute(sql: """
                UPDATE shell_approval SET state = 'used'
                WHERE id = ? AND state = 'approved' AND tool = ? AND arguments = ? AND createdAt > ?
                """, arguments: [approvalID, tool, arguments, Date.now - Approval.lifetime])
            return db.changesCount == 1
        }
    }

    /// Sorted-key JSON. Refuses values JSON cannot hold, such as infinity: they would all look the same.
    private static func exactText(_ value: JSONValue) throws -> String {
        let text = value.canonicalText
        guard try JSONValue(parsing: text) == value else { throw ShellError(.invalid, String(localized: "These arguments are not valid JSON.")) }
        return text
    }

    // MARK: Jobs

    /// Newest first.
    public func jobs(limit: Int) throws -> [Job] {
        try pool.read { try Job.order(sql: "startedAt DESC, rowid DESC").limit(max(0, limit)).fetchAll($0) }
    }
    public func save(_ job: Job) throws { try pool.write { try job.save($0) } }

    // MARK: Whole-file work, for FileVault

    /// A consistent copy in one file, taken while the app and the helper keep working.
    func copy(to file: URL) throws { try Self.copy(pool, to: file) }

    private static func copy(_ pool: DatabasePool, to file: URL) throws {
        guard FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: file.path])
        }
        let copy = try DatabaseQueue(path: file.path)
        try pool.backup(to: copy)
        // The copy inherits WAL mode; without it the backup is one file with nothing beside it.
        try copy.writeWithoutTransaction { _ = try String.fetchOne($0, sql: "PRAGMA journal_mode = DELETE") }
        try copy.close()
    }

    /// Opens, upgrades and checks the records in `file`, or makes empty ones when there is no file. Changes nothing here yet. `file`
    /// is upgraded in place, so pass a copy. Throws `damaged` when it is no good.
    func prepareRecords(from file: URL) throws -> SQLiteStore {
        let source = try SQLiteStore(url: file, migrator: migrator, backups: nil)
        do { try Self.settle(source.pool) } catch let error as DatabaseError where !Self.isAboutTheFile(error) { throw Self.damaged }
        return source
    }

    /// Checks a copy of a backup, and closes what must not go on from there.
    static func settle(_ writer: some DatabaseWriter) throws {
        try writer.write { db in
            try checkForDamage(db)
            // An approval used since the backup must not work a second time, and old work must not start again.
            try db.execute(sql: "UPDATE shell_approval SET state = 'expired' WHERE state IN ('pending', 'approved')")
            try db.execute(sql: "UPDATE shell_job SET state = 'cancelled', endedAt = ? WHERE state IN ('queued', 'running')", arguments: [Date.now])
        }
    }

    /// Swaps in prepared records in one transaction. Open connections, in this process and the helper's, simply see the new ones.
    /// With `mustClearLog`, as when everything is deleted, old records that stay in the file are a failure.
    func replaceRecords(with source: SQLiteStore, mustClearLog: Bool = false) throws {
        try source.pool.backup(to: pool)
        // The records are swapped now. What follows is tidying, and a failure in it must not make the restore look undone.
        try? source.pool.close()
        // Old pages stay in the write-ahead log until a checkpoint clears it. A reader that is busy puts it off to the next one.
        do { _ = try pool.writeWithoutTransaction { try $0.checkpoint(.truncate) } } catch {
            ShellLog.logger("store").error("The log was not cleared after the records were replaced: \(error.localizedDescription, privacy: .public)")
            if mustClearLog { hub.send(Set(StoreArea.allCases)); throw error }
        }
        hub.send(Set(StoreArea.allCases))
    }
}
