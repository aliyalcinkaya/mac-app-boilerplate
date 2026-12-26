import Foundation
import GRDB
import ShellCore
import ShellIntegrations
import ShellStore
import ShellTesting
import Testing
@testable import StarterCore

/// Every test gets its own data folder with the real store and data file.
final class StarterCoreTests: Sendable {
    let app: AppCore
    let person = ToolCaller(name: "Chat")

    init() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        app = try AppCore(environment: ["SHELL_DATA_DIR": folder.path])
    }
    deinit { try? FileManager.default.removeItem(at: app.paths.root) }

    private func call(_ name: String, _ arguments: JSONValue = [:]) async throws -> JSONValue {
        try await #require(app.tools.first { $0.name == name }).run(arguments, person)
    }

    // MARK: Records

    @Test func recordsAreSavedChangedAndRemoved() throws {
        var project = Project(title: "Website", notes: "Pages", status: .waiting, due: "2026-12-31", createdAt: Date(timeIntervalSince1970: 1000))
        try app.records.save(project)
        #expect(try app.records.find(project.id) == project)
        project.title = "New website"
        let note = Note(text: "Hello", createdAt: Date(timeIntervalSince1970: 2000))
        try app.records.save(project); try app.records.save(note)
        #expect(try app.records.all(Project.self) == [project])
        try app.records.replace([note], with: [])
        #expect(try app.records.all(Note.self).isEmpty)
        try app.records.replace([], with: [note])
        #expect(try app.records.all(Note.self) == [note])
    }

    @Test func aSecondProcessOpensTheSameRecords() async throws {
        try app.records.save(Note(text: "From the app"))
        let helper = try AppCore(environment: ["SHELL_DATA_DIR": app.paths.root.path])
        #expect(try helper.records.all(Note.self).map(\.name) == ["From the app"])
        var changes = app.store.changes([.records]).makeAsyncIterator()
        _ = await changes.next()
        try helper.records.save(Note(text: "From the helper"))
        #expect(await changes.next() == .records)
        #expect(try await app.records.everything().notes.count == 2)
    }

    @Test func anAppWithFewerPagesHasOnlyTheirTools() throws {
        let app = try AppCore(pages: ["notes", "chat"], environment: ["SHELL_DATA_DIR": self.app.paths.root.path])
        #expect(app.tools.map(\.name) == ["list_notes", "get_note", "save_note", "delete_note"])
        #expect(app.instructions.contains("keeps notes on this Mac") && !app.instructions.contains("query_data"))
        #expect(self.app.instructions.contains("projects, notes, and data tables"))
        // The tables come from Integrations, so an app with that page can read them.
        let synced = try AppCore(pages: ["chat", "integrations"], environment: ["SHELL_DATA_DIR": self.app.paths.root.path])
        #expect(Set(synced.tools.map(\.name)).isSuperset(of: ["list_tables", "query_data"]))
        #expect(synced.instructions.contains("keeps data tables on this Mac") && synced.instructions.contains("query_data"))
        // Every tool belongs to a page that there is.
        let pages = Set(self.app.tools.map { StarterTools.page(of: $0.name) })
        #expect(pages == ["projects", "notes", "integrations"])
    }

    @Test func aSummaryGoesBelowTheName() {
        #expect(Note.inserting("Short.", into: "# Trip\n\nWe walked.") == "# Trip\n\nShort.\n\nWe walked.")
        #expect(Note.inserting("Short.", into: "\nTrip\nWe walked.\n") == "\nTrip\n\nShort.\n\nWe walked.\n")
        #expect(Note.inserting("Short.", into: "One line") == "One line\n\nShort.")
    }

    @Test func markdownRoundTrips() {
        let project = Project(title: "Website", notes: "First line\n\nSecond", status: .waiting, due: "2026-12-31")
        let copy = Project(markdown: project.markdown)
        #expect(copy.id != project.id && copy.title == project.title && copy.notes == project.notes && copy.status == .waiting && copy.due == project.due)
        #expect(Project(markdown: "Just a title").status == .active)
        #expect(Project(markdown: "").name == "Untitled project")
        #expect(Project(markdown: "# A\n\nStatus: unclear").notes == "Status: unclear")
        #expect(Project(markdown: "# A\n\nDue: 2026-02-31").due == nil)
        let notes = Project(markdown: Project(title: "#1 priority", notes: "Status: done\nmore").markdown)
        #expect(notes.title == "#1 priority" && notes.status == .active && notes.notes == "Status: done\nmore")
        #expect(Project(markdown: "#1 priority").title == "#1 priority")
    }

    @Test func onlyRealDaysAreDays() {
        #expect(["2026-02-31", "2026-04-31", "2025-02-29", "2026-13-01", "2026-2-3", "2026-12-31T10:00", "tomorrow", ""].allSatisfy { Date(day: $0) == nil })
        #expect(Date(day: "2028-02-29")?.day == "2028-02-29")
    }

    /// A due date was a moment, which is another day in another time zone.
    @Test func anOldDueDateKeepsTheDayPeopleSaw() throws {
        let old = try DatabaseQueue(path: app.paths.root.appending(path: "old-days.sqlite").path)
        var migrator = DatabaseMigrator()
        Records.migrations(&migrator)
        try migrator.migrate(old, upTo: "2-documents")
        try old.write { db in
            for (id, due) in ["p": Date(day: "2026-12-31"), "none": nil] {
                try db.execute(sql: "INSERT INTO project (id, title, notes, status, due, createdAt, updatedAt) VALUES (?, 'Site', '', 'active', ?, ?, ?)", arguments: [id, due, Date.now, Date.now])
            }
        }
        try migrator.migrate(old)
        let (project, none, stored) = try old.read { db in
            (try Project.fetchOne(db, key: "p"), try Project.fetchOne(db, key: "none"), try String.fetchOne(db, sql: "SELECT due FROM project WHERE id = 'p'"))
        }
        #expect(project?.due == "2026-12-31" && stored == "2026-12-31", "the export writes what is stored")
        #expect(none != nil && none?.due == nil)
    }

    @Test func noteNamesLeaveOutTheMarks() {
        #expect(Note(text: "\n# Plans for **May**\nMore").name == "Plans for May")
        #expect(Note(text: "- First").name == "First")
        #expect(Note(text: "3.5 percent").name == "3.5 percent")
        #expect(Note(text: "  \n").name == "New note")
        #expect(Note(text: "- [x] <u>Call</u> the `office`").name == "Call the office")
        #expect(Note(text: "<details>\n<summary>Ideas</summary>").name == "Ideas")
        #expect(Note(text: "![](files/a.png)\n\nBelow the photo").name == "Below the photo")
        #expect(Note(text: "> [!NOTE]\n> Paper is late").name == "Paper is late")
        #expect(Note(text: "<!-- chart: bar -->\n| Month | Shop |\n| --- | --- |\n| May | 3 |").name.contains("chart") == false)
    }

    @Test func searchNeedsEveryWordAndPutsTitlesFirst() {
        let projects = [Project(title: "Catalog", notes: "for the spring"), Project(title: "Spring catálog"), Project(title: "Spring")]
        #expect(projects.matching("catalog spring").map(\.title) == ["Spring catálog", "Catalog"])
        #expect(projects.matching("summer").isEmpty && projects.matching(" ") == projects)
    }

    @Test func notesFromTheFirstVersionStayAsTheyAre() throws {
        let file = app.paths.root.appending(path: "old.sqlite"), text = "# Übung\r\n\n* one\n\t<b>kept</b>  \n"
        let old = try DatabaseQueue(path: file.path)
        var migrator = DatabaseMigrator()
        Records.migrations(&migrator)
        try migrator.migrate(old, upTo: "1-projects-and-notes")
        try old.write { db in
            try db.execute(sql: "INSERT INTO note (id, text, createdAt, updatedAt) VALUES ('n', ?, '2026-01-01 00:00:00.000', '2026-01-02 00:00:00.000')", arguments: [text])
            try db.execute(sql: "INSERT INTO project (id, title, notes, status, createdAt, updatedAt) VALUES ('p', 'Site', ?, 'active', '2026-01-01 00:00:00.000', '2026-01-01 00:00:00.000')", arguments: [text])
        }
        try migrator.migrate(old)
        let (note, project) = try old.read { (try Note.fetchOne($0, key: "n"), try Project.fetchOne($0, key: "p")) }
        #expect(note?.written == EditorText(text) && note?.replaced == nil && note?.updatedAt.timeIntervalSince(note?.createdAt ?? .now) == 86_400)
        #expect(project?.written == EditorText(text) && project?.title == "Site")
    }

    @Test func typingNeverReplacesANewerText() throws {
        let note = Note(text: "One")
        try app.records.save(note)
        let typed = EditorText("One two", document: "{}")
        #expect(try app.records.write(typed, over: note.written, in: note.id, Note.self)?.written == typed)
        let same = try app.records.write(typed, over: typed, in: note.id, Note.self)
        #expect(try app.records.find(note.id) == same, "nothing new, nothing saved")
        var other = try #require(try app.records.find(note.id, Note.self))
        other.replaceText(byTool: "From a tool")
        try app.records.save(other)
        #expect(try app.records.write(EditorText("One two three"), over: typed, in: note.id, Note.self)?.text == "From a tool")
        #expect(try app.records.find(note.id, Note.self)?.text == "From a tool")
        #expect(try app.records.write(typed, over: typed, in: "gone", Note.self) == nil)
    }

    @Test func aChangeIsSavedWholeOrNotAtAll() throws {
        let note = Note(text: "One")
        try app.records.save(note)
        #expect(throws: ShellError.self) { try app.records.change(note.id, Note.self) { $0.text = "Two"; throw ShellError(.invalid, "No") } }
        #expect(try app.records.find(note.id, Note.self)?.text == "One")
        #expect(try app.records.change(note.id, Note.self) { $0.text = "Two" }?.text == "Two")
        #expect(try app.records.find(note.id, Note.self)?.text == "Two")
        #expect(try app.records.change("gone", Note.self) { $0.text = "Two" } == nil)
    }

    // MARK: Tools

    @Test func toolsThatChangeDataNeedApproval() {
        #expect(app.tools.filter(\.changesData).map(\.name) == ["save_project", "save_note", "delete_note", "sync_connection"])
        #expect(app.tools.count == 11)
    }

    @Test func aProjectChangesOnlyAfterApproval() async throws {
        let runner = ToolRunner(tools: app.tools, store: app.store)
        /// Asks, decides, and asks again the way an AI tool does.
        func ask(_ arguments: [String: JSONValue], approve: Bool) async throws -> Approval {
            guard case .needsApproval(let approval) = try await runner.call("save_project", arguments: .object(arguments), caller: person) else { throw ShellError(.failed, "It ran without approval") }
            #expect(try app.records.all(Project.self).allSatisfy { $0.title != arguments["title"]?.stringValue })
            try app.store.decide(approvalID: approval.id, approve: approve)
            _ = try await runner.call("save_project", arguments: .object(arguments.merging([ToolRunner.decisionKey: .string(approval.id)]) { $1 }), caller: person)
            return approval
        }
        let approval = try await ask(["title": "Website", "status": "waiting", "due": "2026-12-31"], approve: true)
        #expect(approval.summary == "Add a project: title “Website”, status “Waiting on you”, due 2026-12-31")
        let project = try #require(try app.records.all(Project.self).first)
        #expect(project.title == "Website" && project.status == .waiting && project.due == "2026-12-31")
        await #expect { _ = try await ask(["id": .string(project.id), "title": "No"], approve: false) } throws: { ($0 as? ShellError)?.kind == .notAllowed }
        #expect(try app.records.find(project.id) == project)
    }

    @Test func savingAProjectKeepsWhatIsLeftOut() async throws {
        let project = Project(title: "Website", notes: "Pages", due: "2026-12-31")
        try app.records.save(project)
        _ = try await call("save_project", ["id": .string(project.id), "status": "done"])
        let read = try await call("get_project", ["id": .string(project.id)])
        #expect(read["notes"] == "Pages")
        await #expect(throws: ShellError.self) { try await self.call("save_project", ["id": .string(project.id), "notes": "Fewer pages"]) }
        _ = try await call("save_project", ["id": .string(project.id), "notes": "Pages and more", "notes_version": try #require(read["notes_version"])])
        #expect(try app.records.find(project.id, Project.self)?.replaced?.text.markdown == "Pages")
        _ = try await call("save_project", ["id": .string(project.id), "due": ""])
        let saved = try #require(try app.records.find(project.id, Project.self))
        #expect(saved.title == "Website" && saved.status == .done && saved.due == nil)
        #expect(try await call("list_projects", ["status": "active"])["total"] == 0)
        #expect(try await call("list_projects", ["search": "web"])["total"] == 1)
        for wrong: JSONValue in [["title": " "], ["title": "A", "due": "tomorrow"], ["title": "A", "due": "2026-02-31"], ["title": "A", "status": "late"], ["id": "missing", "title": "A"]] {
            await #expect(throws: ShellError.self) { try await self.call("save_project", wrong) }
        }
    }

    @Test func changesAtTheSameTimeAreAllKept() async throws {
        let id = try #require(try await call("save_project", ["title": "Website"])["id"])
        for i in 0..<20 {
            async let title = call("save_project", ["id": id, "title": .string("Website \(i)")])
            async let status = call("save_project", ["id": id, "status": i % 2 == 0 ? "done" : "active"])
            _ = try await (title, status)
            let saved = try #require(try app.records.find(id.stringValue ?? "", Project.self))
            #expect(saved.title == "Website \(i)" && saved.status == (i % 2 == 0 ? .done : .active))
        }
    }

    @Test func notesAreSavedReadAndDeleted() async throws {
        let id = try #require(try await call("save_note", ["text": "# Paper\nMatte"])["id"])
        #expect(try await call("get_note", ["id": id])["text"] == "# Paper\nMatte")
        // A tool that has not read the text, or not this one, cannot replace it.
        for version: JSONValue? in [nil, "", "000000000000"] {
            let arguments: [String: JSONValue] = ["id": id, "text": "New", "version": version ?? .null]
            await #expect { _ = try await self.call("save_note", .object(arguments.filter { $0.value != .null })) } throws: { ($0 as? ShellError)?.recovery?.contains("get_note") == true }
        }
        var written = try #require(try app.records.find(id.stringValue ?? "", Note.self))
        written.document = "{}"
        try app.records.save(written)
        for text in ["# Paper\nGloss", "# Paper\nSilk"] {
            _ = try await call("save_note", ["id": id, "text": .string(text), "version": try #require(try await call("get_note", ["id": id])["version"])])
        }
        let saved = try #require(try app.records.find(written.id, Note.self))
        #expect(saved.text == "# Paper\nSilk" && saved.document == nil)
        #expect(saved.replaced == ReplacedText(text: written.written, tool: "# Paper\nSilk"), "the person's text, not the tool's first try")
        #expect(try app.records.texts().contains("# Paper\nMatte"))
        let tool = try #require(app.tools.first { $0.name == "delete_note" })
        #expect(tool.summary(["id": id]) == "Delete the note “Paper”")
        _ = try await call("delete_note", ["id": id])
        #expect(try await call("list_notes")["total"] == 0)
        await #expect(throws: ShellError.self) { try await self.call("get_note", ["id": id]) }
    }

    @Test func agentAccessOffHidesTheTablesOfAConnection() async throws {
        let connections = ConnectionManager(identity: app.identity, store: app.store, secrets: InMemorySecrets(), warehouse: app.warehouse,
                                            connectors: [FakeConnector(output: SyncOutput(tables: ["bank_rows": [["a": 1], ["a": 2]]]))]) { _, _, _, work in
            _ = try? await work { _, _ in }
        }
        var connection = try await connections.connect(connectorID: connections.connectors[0].id, token: "any")
        #expect(try await call("list_connections").arrayValue?.first?["tables"] == [], "no sync has made its tables yet")
        try await connections.sync(connection, jobID: nil)
        _ = try await app.warehouse.importRows([["a": 1], ["a": 2]], table: "open_rows")
        let table = try #require(try ConnectionManager.tables(of: connection.id, in: app.store).first)
        #expect(try await call("query_data", ["sql": .string("SELECT * FROM \(table)"), "limit": 1])["truncated"] == true)
        #expect(try await call("list_connections").arrayValue?.first?["tables"] == [.string(table)])

        connection = try #require(try app.store.connections().first)
        connection.agentAccess = .off
        try app.store.save(connection)
        #expect(try await call("list_tables").arrayValue?.map { $0["name"] } == ["open_rows"])
        #expect(try await call("query_data", ["sql": "SELECT sum(a) AS s FROM open_rows"])["rows"] == [[3]])
        for sql in ["SELECT * FROM \(table.uppercased())", "WITH x AS (SELECT * FROM \(table)) SELECT * FROM x", "SELECT * FROM open_rows WHERE a IN (SELECT a FROM main.\"\(table)\")"] {
            await #expect { try await self.call("query_data", ["sql": .string(sql)]) } throws: { ($0 as? ShellError)?.kind == .notAllowed }
        }
        for sql in ["DROP TABLE open_rows", "SELECT * FROM read_duckdb('\(app.paths.warehouse.path)', table_name='\(table)')", "SHOW \(table)", "DESCRIBE \(table)",
                    "SELECT * FROM duckdb_columns()", "SELECT * FROM pragma_storage_info('\(table)')", "SELECT * FROM information_schema.tables"] {
            await #expect(throws: ShellError.self, "\(sql)") { try await self.call("query_data", ["sql": .string(sql)]) }
        }
        await #expect { try await self.call("query_data", ["sql": "PIVOT open_rows ON a USING count(*)"]) } throws: {
            let recovery = ($0 as? ShellError)?.recovery ?? ""
            return recovery.contains("PIVOT needs a fixed list of values") && recovery.contains("agent access is off")
        }
        #expect(try await call("query_data", ["sql": "PIVOT open_rows ON a IN (1, 2) USING count(*)"])["rows"] == [[1, 1]])
        #expect(try await call("list_connections") == [])
        await #expect { try await self.call("sync_connection", ["id": .string(connection.id)]) } throws: { ($0 as? ShellError)?.kind == .notAllowed }

        // Removing the connection must not show more than before.
        try await connections.disconnect(connection)
        #expect(try await call("list_tables").arrayValue?.map { $0["name"] } == ["open_rows"])
        await #expect { try await self.call("query_data", ["sql": .string("SELECT * FROM \(table)")]) } throws: { ($0 as? ShellError)?.kind == .notAllowed }
        #expect(try await app.warehouse.query("SELECT count(*) FROM \(table)", limit: 1).rows == [[2]], "the person still can")
    }

    /// A small model asked for the projects as a table, five times.
    @Test func aQueryForTheAppsOwnRecordsPointsBackToTheirTools() async throws {
        #expect(try await call("list_tables") == [])
        for (table, message) in [(nil, "There are no data tables that you can read, so no query can work."), ("sales", "This query can’t read from “projects” here.")] {
            if let table { _ = try await app.warehouse.importRows([["a": 1]], table: table) }
            await #expect { try await self.call("query_data", ["sql": "SELECT title FROM projects ORDER BY due"]) } throws: {
                let error = $0 as? ShellError
                return error?.message == message && error?.recovery?.contains("Answer from their results.") == true
            }
        }
    }

    @Test func aQueryThatTakesTooLongIsStopped() async throws {
        _ = try await app.warehouse.importRows([["a": 1]], table: "sales")
        let query = try #require(StarterTools.all(records: app.records, store: app.store, warehouse: app.warehouse, queryTime: .milliseconds(200)).first { $0.name == "query_data" })
        await #expect { try await query.run(["sql": "SELECT count(*) FROM range(1000000000000) a, range(1000000) b WHERE a.range + b.range = 7"], self.person) } throws: {
            ($0 as? ShellError)?.message == "The query took too long, so it was stopped."
        }
        #expect(try await call("query_data", ["sql": "SELECT a FROM sales"])["rows"] == [[1]], "the data is free again")
    }

    /// The backup from before an upgrade has no tables in it, so those that are there stay.
    @Test func aRestoreShowsNoHiddenTables() async throws {
        let vault = FileVault(store: app.store, paths: app.paths, identity: app.identity, carryOver: AppCore.keepTablesHidden)
        try await vault.backUp(reason: "Before the connection")
        let backup = try #require(try vault.backups().first)
        let connections = ConnectionManager(identity: app.identity, store: app.store, secrets: InMemorySecrets(), warehouse: app.warehouse,
                                            connectors: [FakeConnector(output: SyncOutput(tables: ["Bank_rows": [["a": 1]]]))]) { _, _, _, work in
            _ = try? await work { _, _ in }
        }
        let connection = try await connections.connect(connectorID: connections.connectors[0].id, token: "any")
        try await connections.sync(connection, jobID: nil)
        let table = try #require(try ConnectionManager.tables(of: connection.id, in: app.store).first)
        try connections.setAgentAccess(.off, for: connection.id)
        _ = try await app.warehouse.importRows([["a": 1]], table: "open_rows")
        try await vault.backUp(reason: "With the connection")
        let later = try #require(try vault.backups().first)

        for _ in 0..<2 {
            try await vault.restore(backup)
            #expect(try app.store.connections().isEmpty)
            #expect(try await call("list_tables").arrayValue?.map { $0["name"] } == ["open_rows"])
            await #expect { try await self.call("query_data", ["sql": .string("SELECT * FROM \(table)")]) } throws: { ($0 as? ShellError)?.kind == .notAllowed }
        }
        // With the connection back, its own setting counts again.
        try await vault.restore(later)
        #expect(try await call("list_tables").arrayValue?.count == 1)
        try connections.setAgentAccess(.read, for: connection.id)
        #expect(try await call("list_tables").arrayValue?.count == 2)
    }

    @Test func aSyncIsQueuedOnceForTheApp() async throws {
        let connection = Connection(connectorID: "github", label: "Work")
        try app.store.save(connection)
        let first = try await call("sync_connection", ["id": .string(connection.id)])
        #expect(first["state"] == "queued")
        #expect(try await call("sync_connection", ["id": .string(connection.id)])["job"] == first["job"])
        let jobs = try app.store.jobs(limit: 10)
        #expect(jobs.count == 1 && SyncRequest(jobs[0].request)?.connectionID == connection.id)
        #expect(SyncRequest("other:1") == nil)
        await #expect(throws: ShellError.self) { try await self.call("sync_connection", ["id": "missing"]) }
    }

    // MARK: Figures and samples

    @Test func reportsCountPerStep() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt; calendar.firstWeekday = 2
        let now = try Date("2026-12-23T10:00:00Z", strategy: .iso8601) // A Wednesday
        let dates = try ["2026-12-23T01:00:00Z", "2026-12-21T00:00:00Z", "2026-12-20T23:59:00Z", "2020-01-01T00:00:00Z"].map { try Date($0, strategy: .iso8601) }
        #expect(ReportPeriod.week.counts(dates, now: now, calendar: calendar).map(\.count) == [0, 0, 0, 1, 1, 0, 1])
        #expect(ReportPeriod.sixWeeks.counts(dates, now: now, calendar: calendar).map(\.count) == [0, 0, 0, 0, 1, 2])
        #expect(ReportPeriod.year.counts(dates, now: now, calendar: calendar).map(\.count) == Array(repeating: 0, count: 11) + [3])
    }

    @Test func sampleDataFillsAnEmptyAppOnce() async throws {
        try await SampleData.fill(app.records, app.warehouse)
        let projects = try app.records.all(Project.self)
        #expect(Set(projects.map(\.status)) == Set(Project.Status.allCases))
        #expect(try await app.warehouse.tables().map(\.name) == ["orders"])
        try app.records.replace(projects, with: [])
        try await SampleData.fill(app.records, app.warehouse)
        #expect(try app.records.all(Project.self).isEmpty)
    }

    @Test func releaseNotesStartAtTheFirstVersion() {
        #expect(ReleaseNotes.text("# Changes\n\nIntro\n\n## Unreleased\n\n- Soon\n\n## 0.2.0\n\n- New\n\n## 0.1.0\n\n- First\n") == "## 0.2.0\n\n- New\n\n## 0.1.0\n\n- First")
        #expect(ReleaseNotes.text("") == "")
    }

    @Test func theIdentityWorksWithoutABundle() {
        #expect(app.identity.name == "Starter" && app.identity.urlScheme == "starter" && app.identity.feedbackURL == nil)
        #expect(!Bundle.main.isPreview)
    }
}
