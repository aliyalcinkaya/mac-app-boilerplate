import Foundation
import ShellCore
import ShellData
import ShellIntegrations

/// What AI tools can do with the app. The chat, the MCP helper and outside AI tools all get this one list.
enum StarterTools {
    static func all(records: Records, store: any RecordStore, warehouse: DuckDBWarehouse, queryTime: Duration = .seconds(60)) -> [AgentTool] {
        recordTools(records) + dataTools(store, warehouse, queryTime) + connectionTools(store, warehouse)
    }

    /// The page a tool belongs to. An app without that page does not have the tool either.
    static func page(of tool: String) -> String {
        switch tool.split(separator: "_").last {
        case "project", "projects": "projects"
        case "note", "notes": "notes"
        case "tables", "data", "connection", "connections": "integrations"
        default: preconditionFailure("Say which page \(tool) belongs to")
        }
    }

    // MARK: Projects and notes

    private static func recordTools(_ records: Records) -> [AgentTool] {
        let search: JSONValue = ["type": "string", "description": "Only those that contain these words"]
        let id: JSONValue = ["type": "string", "description": "The id from the list"]
        return [
            AgentTool(name: "list_projects", description: "Lists projects with their id, title, status and due date, newest first. At most 100.",
                      inputSchema: schema(["search": search, "status": ["type": "string", "enum": statuses]]), changesData: false) { arguments, _ in
                let status = try status(arguments)
                let found = try records.all(Project.self).matching(arguments["search"]?.stringValue ?? "").filter { status == nil || $0.status == status }
                return page(found) { summary($0) }
            },
            AgentTool(name: "get_project", description: "Reads one project with its notes, which are Markdown.", inputSchema: schema(["id": id], required: ["id"]), changesData: false) { arguments, _ in
                let project: Project = try find(arguments, in: records)
                return .object(summary(project).merging(["notes": .string(project.notes), "notes_version": .string(project.version)]) { $1 })
            },
            AgentTool(name: "save_project", description: "Adds a project, or changes one when id is given. Fields you leave out stay as they are. To change notes that are there, first read them with get_project, then send all of them, with your change, and their notes_version.",
                      inputSchema: schema([
                          "id": id, "title": ["type": "string"], "notes": ["type": "string", "description": .string(writing)], "status": ["type": "string", "enum": statuses],
                          "notes_version": ["type": "string", "description": "From get_project. Needed to replace notes."],
                          "due": ["type": "string", "description": "A day such as 2026-12-31. Empty removes it."],
                      ]), changesData: true, summary: { arguments in
                          let changes = [
                              arguments["title"]?.stringValue.map { String(localized: "title “\($0)”") },
                              arguments["status"]?.stringValue.map { Project.Status(rawValue: $0)?.title ?? $0 }.map { String(localized: "status “\($0)”") },
                              arguments["due"]?.stringValue.map { $0.isEmpty ? String(localized: "no due date") : String(localized: "due \($0)") },
                              arguments["notes"]?.stringValue.map { String(localized: "notes “\(short($0))”") },
                          ].compactMap(\.self).joined(separator: ", ")
                          guard let id = arguments["id"]?.stringValue else { return String(localized: "Add a project: \(changes)") }
                          return String(localized: "Change the project “\(name(id, Project.self, records))”: \(changes)")
                      }) { arguments, _ in
                let saved = try save(arguments, in: records) { (project: inout Project) in
                    if let title = arguments["title"]?.stringValue { project.title = title.trimmingCharacters(in: .whitespacesAndNewlines) }
                    guard !project.title.isEmpty else { throw ShellError(.invalid, "A project needs a title.") }
                    if let notes = arguments["notes"]?.stringValue { try replaceText(of: &project, with: notes, version: arguments["notes_version"], reader: "get_project") }
                    if let status = try status(arguments) { project.status = status }
                    if let due = arguments["due"]?.stringValue {
                        guard due.isEmpty || Date(day: due) != nil else { throw ShellError(.invalid, "“\(due)” is not a day such as 2026-12-31.") }
                        project.due = due.isEmpty ? nil : due
                    }
                }
                return .object(summary(saved))
            },
            AgentTool(name: "list_notes", description: "Lists notes with their id and name, newest first. At most 100.",
                      inputSchema: schema(["search": search]), changesData: false) { arguments, _ in
                page(try records.all(Note.self).matching(arguments["search"]?.stringValue ?? "")) { summary($0) }
            },
            AgentTool(name: "get_note", description: "Reads one note. The text is Markdown. Keep lines you do not know as they are, and names such as files/….png or files/….mp4: those are photos, films and sounds.", inputSchema: schema(["id": id], required: ["id"]), changesData: false) { arguments, _ in
                let note: Note = try find(arguments, in: records)
                return .object(summary(note).merging(["text": .string(note.text), "version": .string(note.version)]) { $1 })
            },
            AgentTool(name: "save_note", description: "Adds a note, or replaces the whole text of one when id is given. The first line is its name. To change a note, first read it with get_note, then send all of its text, with your change, and its version.",
                      inputSchema: schema(["id": id, "text": ["type": "string", "description": .string(writing)],
                                           "version": ["type": "string", "description": "From get_note. Needed to replace a text."]], required: ["text"]), changesData: true, summary: { arguments in
                          let text = short(arguments["text"]?.stringValue ?? "")
                          guard let id = arguments["id"]?.stringValue else { return String(localized: "Add a note: “\(text)”") }
                          return String(localized: "Replace the note “\(name(id, Note.self, records))” with “\(text)”")
                      }) { arguments, _ in
                guard let text = arguments["text"]?.stringValue, !text.allSatisfy(\.isWhitespace) else { throw ShellError(.invalid, "A note needs text.") }
                let saved = try save(arguments, in: records) { (note: inout Note) in
                    try replaceText(of: &note, with: text, version: arguments["version"], reader: "get_note")
                }
                return .object(summary(saved))
            },
            AgentTool(name: "delete_note", description: "Deletes one note.", inputSchema: schema(["id": id], required: ["id"]), changesData: true,
                      summary: { String(localized: "Delete the note “\(name($0["id"]?.stringValue ?? "", Note.self, records))”") }) { arguments, _ in
                let note: Note = try find(arguments, in: records)
                try records.replace([note], with: [])
                return .object(["deleted": .string(note.name)])
            },
        ]
    }

    /// What the editor shows beyond plain Markdown.
    private static let writing = """
        Markdown. <mark>words</mark> are highlighted. A quote whose first line is [!NOTE], [!TIP] or [!WARNING] is a colored box. \
        A line <!-- chart: bar --> right above a table draws the table; line, area and pie work too, with names in the first column and numbers in the others. \
        ![title](address) on a line of its own shows a YouTube, Vimeo or Loom video.
        """
    private static let statuses = JSONValue.array(Project.Status.allCases.map { .string($0.rawValue) })

    private static func status(_ arguments: JSONValue) throws -> Project.Status? {
        guard let text = arguments["status"]?.stringValue else { return nil }
        guard let status = Project.Status(rawValue: text) else { throw ShellError(.invalid, "“\(text)” is not a status. Use active, waiting or done.") }
        return status
    }

    private static func find<T: AppRecord>(_ arguments: JSONValue, in records: Records) throws -> T {
        guard let record = try records.find(arguments["id"]?.stringValue ?? "", T.self) else { throw missing(T.self) }
        return record
    }

    private static func missing<T: AppRecord>(_ type: T.Type) -> ShellError { ShellError(.notFound, "There is no \(T.databaseTableName) with this id.") }

    /// Adds a record, or changes the one with the id. The checks in `change` see the record as it is when it is saved.
    private static func save<T: AppRecord>(_ arguments: JSONValue, in records: Records, _ change: (inout T) throws -> Void) throws -> T {
        if let id = arguments["id"] {
            guard let record = try records.change(id.stringValue ?? "", T.self, change) else { throw missing(T.self) }
            return record
        }
        var record = T(markdown: "")
        try change(&record)
        try records.save(record)
        return record
    }

    /// Only a tool that has read the text as it is now may replace it.
    private static func replaceText<T: WrittenRecord>(of record: inout T, with markdown: String, version: JSONValue?, reader: String) throws {
        guard record.written.markdown.allSatisfy(\.isWhitespace) || version?.stringValue == record.version else {
            throw ShellError(.invalid, "The text was not replaced, because this is not the version that is there now.",
                             recovery: "Read it with \(reader), put your change into that text, and send all of it with the version you got.")
        }
        record.replaceText(byTool: markdown)
    }

    private static func name<T: AppRecord>(_ id: String, _ type: T.Type, _ records: Records) -> String { (try? records.find(id, type))?.name ?? id }

    private static func summary(_ project: Project) -> [String: JSONValue] {
        ["id": .string(project.id), "title": .string(project.title), "status": .string(project.status.rawValue),
         "due": project.due.map(JSONValue.string) ?? .null, "updated": .string(project.updatedAt.day)]
    }
    private static func summary(_ note: Note) -> [String: JSONValue] {
        ["id": .string(note.id), "name": .string(note.name), "updated": .string(note.updatedAt.day)]
    }

    private static func page<T>(_ found: [T], _ row: (T) -> [String: JSONValue]) -> JSONValue {
        ["total": .number(Double(found.count)), "items": .array(found.prefix(100).map { .object(row($0)) })]
    }

    /// Enough of a long text for an approval card.
    private static func short(_ text: String) -> String { text.count > 200 ? text.prefix(200) + "…" : text }

    // MARK: Data

    private static func dataTools(_ store: any RecordStore, _ warehouse: DuckDBWarehouse, _ queryTime: Duration) -> [AgentTool] {
        [
            AgentTool(name: "list_tables", description: "Lists the data tables with their columns and row counts.", inputSchema: schema([:]), changesData: false) { _, _ in
                .array(try await visibleTables(store, warehouse).map { table in
                    ["name": .string(table.name), "rows": .number(Double(table.rows)),
                     "columns": .array(table.columns.map { ["name": .string($0.name), "type": .string($0.type)] })]
                })
            },
            AgentTool(name: "query_data", description: "Runs one read-only SELECT over the tables from list_tables, in DuckDB's SQL. PIVOT needs a fixed list of values, as in IN ('a', 'b'). Gives at most 1000 rows; add up in SQL instead of reading every row.",
                      inputSchema: schema(["sql": ["type": "string"], "limit": ["type": "integer", "description": "Most rows to return, 200 when left out"]], required: ["sql"]),
                      changesData: false) { arguments, _ in
                guard let sql = arguments["sql"]?.stringValue else { throw ShellError(.invalid, "Give the query in sql.") }
                let limit = Int(min(max(arguments["limit"]?.numberValue ?? 200, 1), 1000)), visible = Set(try await visibleTables(store, warehouse).map(\.name))
                // A small model otherwise asks for the app's own records again and again, each time with another query.
                let others = "What the other tools list is not in a table. Answer from their results."
                guard !visible.isEmpty else { throw ShellError(.notFound, "There are no data tables that you can read, so no query can work.", recovery: others) }
                let result: QueryResult
                do { result = try await stopping(after: queryTime) { try await warehouse.query(sql, limit: limit, onlyTables: visible) } } catch let error as ShellError where error.kind == .notAllowed {
                    let help = "Only the tables from list_tables can be read. \(others) Those of a connection whose agent access is off are left out, and only the person can change that, under Integrations."
                    throw ShellError(.notAllowed, error.message, recovery: [error.recovery, help].compactMap(\.self).joined(separator: " "))
                }
                return ["columns": .array(result.columns.map { .string($0.name) }), "rows": .array(result.rows.map(JSONValue.array)), "truncated": .bool(result.truncated)]
            },
        ]
    }

    /// A sync cannot write while a query runs.
    private static func stopping(after time: Duration, _ query: @escaping @Sendable () async throws -> QueryResult) async throws -> QueryResult {
        try await withThrowingTaskGroup(of: QueryResult.self) { group in
            defer { group.cancelAll() }
            group.addTask(operation: query)
            group.addTask {
                try await Task.sleep(for: time)
                throw ShellError(.failed, "The query took too long, so it was stopped.", recovery: "Read fewer rows or add a filter.")
            }
            return try await group.next()!
        }
    }

    /// Without those of connections whose agent access is off. The list of tables comes first, so a table that a sync adds meanwhile is not in it.
    private static func visibleTables(_ store: any RecordStore, _ warehouse: DuckDBWarehouse) async throws -> [TableInfo] {
        let tables = try await warehouse.tables(), hidden = try hiddenTables(in: store)
        return tables.filter { !hidden.contains($0.name.lowercased()) }
    }

    static let hiddenKey = "tables.hidden"

    /// In lowercase. Those that were hidden before a restore stay hidden, except for the tables of a connection that is there now.
    static func hiddenTables(in store: any RecordStore) throws -> Set<String> {
        let before = try store.value(Set<String>.self, forKey: hiddenKey) ?? []
        let connected = try store.connections().flatMap { try ConnectionManager.tables(of: $0.id, in: store) }.map { $0.lowercased() }
        return try ConnectionManager.hiddenTables(in: store).union(before.subtracting(connected))
    }

    // MARK: Connections

    private static func connectionTools(_ store: any RecordStore, _ warehouse: DuckDBWarehouse) -> [AgentTool] {
        [
            AgentTool(name: "list_connections", description: "Lists the connected services, when each last synced and the tables it fills.", inputSchema: schema([:]), changesData: false) { _, _ in
                // A connection keeps the names of its tables from the start, also of those that no sync has made yet.
                let made = (try? await warehouse.tables()).map { Set($0.map { $0.name.lowercased() }) }
                return .array(try store.connections().filter { $0.agentAccess != .off }.map { connection in
                    ["id": .string(connection.id), "service": .string(connection.connectorID), "account": .string(connection.label),
                     "status": .string(connection.status.rawValue), "last_synced": connection.lastSyncedAt.map { .string($0.formatted(.iso8601)) } ?? .null,
                     "problem": connection.lastError.map(JSONValue.string) ?? .null,
                     "tables": .array(try ConnectionManager.tables(of: connection.id, in: store).filter { made?.contains($0.lowercased()) ?? true }.map(JSONValue.string))]
                })
            },
            AgentTool(name: "sync_connection", description: "Fetches a connected service's newest data. The app does it, so it runs once the app is open.",
                      inputSchema: schema(["id": ["type": "string", "description": "The id from list_connections"]], required: ["id"]), changesData: true,
                      summary: { arguments in
                          let connection = try? store.connections().first { $0.id == arguments["id"]?.stringValue }
                          return String(localized: "Sync “\(connection?.label ?? arguments["id"]?.stringValue ?? "")” now")
                      }) { arguments, _ in
                // A sync only reads from the service, so "Read" is enough.
                let connection = try ConnectionManager.connectionForAgent(arguments["id"]?.stringValue, toWrite: false, in: store)
                // Only the app reads secrets, so it does the work; two requests at once are one sync.
                let request = SyncRequest(connectionID: connection.id).text
                let job = try store.jobs(limit: 50).first { $0.request == request && [.queued, .running].contains($0.state) }
                    ?? Job(title: String(localized: "Sync \(connection.label)"), state: .queued, request: request, trigger: .agent)
                if job.state == .queued { try store.save(job) }
                return ["job": .string(job.id), "state": .string(job.state.rawValue)]
            },
        ]
    }

    // MARK: Schemas

    private static func schema(_ properties: [String: JSONValue], required: [String] = []) -> JSONValue {
        ["type": "object", "properties": .object(properties), "required": .array(required.map(JSONValue.string)), "additionalProperties": false]
    }
}

/// The request text of a queued sync, `sync:<connection id>`. The helper writes it and the app reads it.
public struct SyncRequest: Sendable, Hashable {
    private static let prefix = "sync:"
    public var connectionID: String
    public init(connectionID: String) { self.connectionID = connectionID }
    public init?(_ text: String?) {
        guard let text, text.hasPrefix(Self.prefix) else { return nil }
        connectionID = String(text.dropFirst(Self.prefix.count))
    }
    public var text: String { Self.prefix + connectionID }
}
