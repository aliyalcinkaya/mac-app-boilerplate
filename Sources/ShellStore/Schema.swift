import Foundation
import GRDB
import ShellCore

/// The shell's own tables, all named `shell_…`. Every other table belongs to the app.
enum Schema {
    static let prefix = "shell_"

    /// Never edit a migration that has shipped; add the next one.
    static func register(in migrator: inout DatabaseMigrator) {
        migrator.registerMigration("shell-1") { db in
            try db.execute(sql: """
                CREATE TABLE shell_setting (key TEXT PRIMARY KEY NOT NULL, value BLOB NOT NULL) STRICT;
                CREATE TABLE shell_connection (
                    id TEXT PRIMARY KEY NOT NULL, connectorID TEXT NOT NULL, label TEXT NOT NULL, status TEXT NOT NULL,
                    agentAccess TEXT NOT NULL, lastSyncedAt TEXT, lastError TEXT, createdAt TEXT NOT NULL) STRICT;
                CREATE TABLE shell_thread (
                    id TEXT PRIMARY KEY NOT NULL, title TEXT NOT NULL, runtimeID TEXT NOT NULL, runtimeSession TEXT,
                    createdAt TEXT NOT NULL, updatedAt TEXT NOT NULL) STRICT;
                CREATE TABLE shell_message (
                    id TEXT PRIMARY KEY NOT NULL, threadID TEXT NOT NULL REFERENCES shell_thread(id) ON DELETE CASCADE,
                    role TEXT NOT NULL, text TEXT NOT NULL, failed INTEGER NOT NULL, errorKind TEXT, createdAt TEXT NOT NULL) STRICT;
                CREATE INDEX shell_message_thread ON shell_message(threadID, createdAt);
                CREATE TABLE shell_approval (
                    id TEXT PRIMARY KEY NOT NULL, tool TEXT NOT NULL, summary TEXT NOT NULL, arguments TEXT NOT NULL,
                    requestedBy TEXT NOT NULL, threadID TEXT, state TEXT NOT NULL, createdAt TEXT NOT NULL, decidedAt TEXT) STRICT;
                CREATE INDEX shell_approval_state ON shell_approval(state, createdAt);
                CREATE TABLE shell_job (
                    id TEXT PRIMARY KEY NOT NULL, title TEXT NOT NULL, state TEXT NOT NULL, request TEXT, progress REAL,
                    detail TEXT, startedAt TEXT NOT NULL, endedAt TEXT) STRICT;
                CREATE INDEX shell_job_started ON shell_job(startedAt);
                CREATE TABLE shell_notice (
                    id TEXT PRIMARY KEY NOT NULL, kind TEXT NOT NULL, title TEXT NOT NULL, body TEXT NOT NULL, route TEXT,
                    approvalID TEXT, createdAt TEXT NOT NULL, readAt TEXT) STRICT;
                CREATE INDEX shell_notice_created ON shell_notice(createdAt);
                """)
        }
        migrator.registerMigration("shell-2") { db in
            try db.execute(sql: """
                ALTER TABLE shell_job ADD COLUMN route TEXT;
                ALTER TABLE shell_notice ADD COLUMN approvesFromBanner INTEGER NOT NULL DEFAULT 0;
                """)
        }
        // The contents have a table of their own, so that reading a chat does not read every picture in it.
        migrator.registerMigration("shell-attachments") { db in
            try db.execute(sql: """
                ALTER TABLE shell_message ADD COLUMN attachments TEXT NOT NULL DEFAULT '[]';
                CREATE TABLE shell_attachment (
                    id TEXT PRIMARY KEY NOT NULL, messageID TEXT NOT NULL REFERENCES shell_message(id) ON DELETE CASCADE, data BLOB NOT NULL) STRICT;
                CREATE INDEX shell_attachment_message ON shell_attachment(messageID);
                """)
        }
        migrator.registerMigration("shell-job-trigger") { try $0.execute(sql: "ALTER TABLE shell_job ADD COLUMN trigger TEXT NOT NULL DEFAULT 'person'") }
        migrator.registerMigration("shell-3") { db in
            try db.execute(sql: """
                CREATE TABLE shell_query (
                    id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, source TEXT NOT NULL, sql TEXT NOT NULL,
                    createdAt TEXT NOT NULL, updatedAt TEXT NOT NULL) STRICT;
                CREATE TABLE shell_query_run (
                    id TEXT PRIMARY KEY NOT NULL, source TEXT NOT NULL, sql TEXT NOT NULL, rows INTEGER, truncated INTEGER NOT NULL,
                    seconds REAL NOT NULL, error TEXT, startedAt TEXT NOT NULL) STRICT;
                CREATE INDEX shell_query_run_started ON shell_query_run(startedAt);
                """)
        }
        // macOS keeps notifications, so the shell no longer has a list of its own.
        migrator.registerMigration("shell-notices-removed") { try $0.execute(sql: "DROP TABLE IF EXISTS shell_notice") }
        // They belonged to a page for SQL that the shell no longer has.
        migrator.registerMigration("shell-queries-removed") { try $0.execute(sql: "DROP TABLE IF EXISTS shell_query; DROP TABLE IF EXISTS shell_query_run") }
    }

    static let historyKept = 500
    static let approvalsKept: TimeInterval = 30 * 86_400

    /// Forgets old history, so the file does not grow for ever. Work that has not ended stays.
    static func prune(_ db: Database) throws {
        try db.execute(sql: """
            DELETE FROM shell_job WHERE rowid IN (SELECT rowid FROM shell_job WHERE state NOT IN ('queued', 'running')
                ORDER BY startedAt DESC, rowid DESC LIMIT -1 OFFSET ?)
            """, arguments: [historyKept])
        // One nobody decided has no date of its own; it expired a lifetime after it was made.
        let oldest = Date.now - approvalsKept
        try db.execute(sql: "DELETE FROM shell_approval WHERE decidedAt < ? OR (decidedAt IS NULL AND createdAt < ?)",
                       arguments: [oldest, oldest - Approval.lifetime])
    }

    /// Which area a table belongs to. Nil for SQLite's and GRDB's own tables.
    static func area(ofTable name: String) -> StoreArea? {
        switch name {
        case "shell_setting": .settings
        case "shell_connection": .connections
        case "shell_thread", "shell_message", "shell_attachment": .chats
        case "shell_approval": .approvals
        case "shell_job": .jobs
        default: name.hasPrefix("sqlite_") || name.hasPrefix("grdb_") ? nil : .records
        }
    }

    /// Ordinary tables with data in them: no views, search indexes or bookkeeping.
    static func tables(_ db: Database) throws -> [String] {
        try String.fetchAll(db, sql: "SELECT name FROM pragma_table_list WHERE schema = 'main' AND type = 'table' ORDER BY name")
            .filter { area(ofTable: $0) != nil }
    }
}

extension Connection: FetchableRecord, PersistableRecord {
    public static var databaseTableName: String { "shell_connection" }
}
extension ChatThread: FetchableRecord, PersistableRecord {
    public static var databaseTableName: String { "shell_thread" }
}
extension ChatMessage: FetchableRecord, PersistableRecord {
    public static var databaseTableName: String { "shell_message" }
}
extension Job: FetchableRecord, PersistableRecord {
    public static var databaseTableName: String { "shell_job" }
}

/// Not a `PersistableRecord`, so nothing outside `SQLiteStore` can rewrite an approval through GRDB's helpers.
extension Approval: FetchableRecord {
    public init(row: Row) throws {
        self.init(id: row["id"], tool: row["tool"], summary: row["summary"], arguments: try JSONValue(parsing: row["arguments"]),
                  requestedBy: row["requestedBy"], threadID: row["threadID"], state: State(rawValue: row["state"]) ?? .expired,
                  createdAt: row["createdAt"], decidedAt: row["decidedAt"])
        // Too old to approve or use, whatever the row still says.
        if state == .pending || state == .approved, createdAt <= Date.now - Self.lifetime { state = .expired }
    }
}
