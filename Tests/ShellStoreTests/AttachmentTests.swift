import Foundation
import GRDB
import ShellCore
import Testing
@testable import ShellStore

struct AttachmentTests {
    private let folder: TestFolder
    private let picture = ChatFile(ChatAttachment(id: "a1b2c3d4e5", name: "Plan/one.png", kind: .image, type: "image/png"), data: Data([1, 0, 2]))
    private let report = ChatFile(ChatAttachment(id: "f1", name: "Report.pdf", kind: .text, type: "text/plain"), data: Data("Sales rose.".utf8))

    init() throws { folder = try TestFolder() }

    private func filled() throws -> SQLiteStore {
        let store = try folder.store()
        try store.save(ChatThread(id: "t", title: "Plan", runtimeID: "claude"))
        try store.save(ChatMessage(id: "m", threadID: "t", role: .user, text: "Look", attachments: [picture.attachment, report.attachment], createdAt: moment), files: [picture, report])
        return store
    }

    @Test func contentsStayWithTheirMessage() throws {
        let store = try filled()
        #expect(try store.messages(threadID: "t").first?.attachments == [picture.attachment, report.attachment])
        #expect(try store.attachment(id: picture.id) == picture.data)
        // Saving the words again, as streaming does, keeps the files.
        var message = try #require(try store.messages(threadID: "t").first)
        message.text = "Look here"
        try store.save(message)
        #expect(try store.attachment(id: report.id) == report.data)
        try store.deleteThread(id: "t")
        #expect(try store.attachment(id: picture.id) == nil && store.attachment(id: report.id) == nil)
    }

    @Test func aMessageWithoutItsFilesIsNotSaved() throws {
        let store = try folder.store()
        // There is no such chat, so neither may stay.
        #expect(throws: (any Error).self) { try store.save(ChatMessage(threadID: "none", role: .user, text: "", attachments: [picture.attachment]), files: [picture]) }
        #expect(try store.attachment(id: picture.id) == nil)
    }

    @Test func chatsAndJobsFromBeforeStillOpen() throws {
        do {
            let pool = try DatabasePool(path: folder.paths.database.path)
            var migrator = DatabaseMigrator()
            Schema.register(in: &migrator)
            try migrator.migrate(pool, upTo: "shell-2")
            try pool.write { db in
                try db.execute(sql: """
                    INSERT INTO shell_thread (id, title, runtimeID, createdAt, updatedAt) VALUES ('t', 'Old', 'claude', '2026-01-01 00:00:00.000', '2026-01-01 00:00:00.000');
                    INSERT INTO shell_message (id, threadID, role, text, failed, createdAt) VALUES ('m', 't', 'user', 'Hello', 0, '2026-01-01 00:00:00.000');
                    INSERT INTO shell_job (id, title, state, startedAt) VALUES ('j', 'Sync', 'finished', '2026-01-01 00:00:00.000');
                    """)
            }
            try pool.close()
        }
        let store = try folder.store()
        #expect(try store.messages(threadID: "t").first?.attachments == [])
        #expect(try store.jobs(limit: 1).first?.trigger == .person)
    }

    @Test func anExportHasThemAsFiles() async throws {
        let store = try filled()
        let vault = FileVault(store: store, paths: folder.paths, identity: AppIdentity(name: "Test", bundleID: "test.files", urlScheme: "test", version: "1", build: "1"))
        let result = try await vault.exportAll(to: folder.paths.root).appending(path: "App")
        #expect(try Data(contentsOf: result.appending(path: "Attachments/a1b2c3d4 Plan-one.png")) == picture.data)
        #expect(try String(contentsOf: result.appending(path: "Attachments/f1 Report.pdf.txt"), encoding: .utf8) == "Sales rose.")
        #expect(!FileManager.default.fileExists(atPath: result.appending(path: "attachment.json").path))
    }

    /// The longest name that macOS allows, and the export adds an id and an ending to it.
    @Test func aLongNameDoesNotStopTheExport() async throws {
        let store = try filled(), name = String(repeating: "é", count: 125) + ".pdf"
        let long = ChatFile(ChatAttachment(id: "long", name: name, kind: .text, type: "text/plain"), data: Data("Sales rose.".utf8))
        try store.save(ChatMessage(threadID: "t", role: .user, text: "", attachments: [long.attachment]), files: [long])
        let vault = FileVault(store: store, paths: folder.paths, identity: AppIdentity(name: "Test", bundleID: "test.files", urlScheme: "test", version: "1", build: "1"))
        let result = try await vault.exportAll(to: folder.paths.root).appending(path: "App/Attachments")
        let files = try FileManager.default.contentsOfDirectory(atPath: result.path)
        #expect(files.count == 3 && files.contains { $0.hasPrefix("long é") && $0.hasSuffix("é.pdf.txt") })
    }

    @Test func aBackupBringsThemBack() async throws {
        let store = try filled()
        let vault = FileVault(store: store, paths: folder.paths, identity: AppIdentity(name: "Test", bundleID: "test.files", urlScheme: "test", version: "1", build: "1"))
        try await vault.backUp(reason: "Test")
        try store.deleteThread(id: "t")
        try await vault.restore(try #require(vault.backups().first))
        #expect(try store.attachment(id: picture.id) == picture.data)
    }
}
