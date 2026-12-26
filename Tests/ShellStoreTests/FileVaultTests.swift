import Foundation
import GRDB
import ShellCore
import Synchronization
import Testing
@testable import ShellStore

struct FileVaultTests {
    let identity = AppIdentity(name: "Test", bundleID: "test", urlScheme: "t", version: "1", build: "1")

    private func names(_ store: SQLiteStore) throws -> [String] {
        try store.pool.read { try Project.order(sql: "id").fetchAll($0).map(\.name) }
    }

    @Test func restoresWhileOpenElsewhere() async throws {
        let folder = try TestFolder(), store = try folder.store(), helper = try folder.store()
        let extra = folder.paths.root.appending(path: "extra.txt")
        let vault = FileVault(store: store, paths: folder.paths, identity: identity, parts: [.file(extra)])
        try Data("old".utf8).write(to: extra)
        try await store.pool.write { try Project(id: "1", name: "old").insert($0) }
        let approval = Approval(tool: "t", summary: "", arguments: [:], requestedBy: "Chat")
        try store.save(approval)
        try store.decide(approvalID: approval.id, approve: true)
        try store.save(Job(title: "queued", state: .queued, request: "sync:1"))
        try await vault.backUp(reason: "Before the update")
        let backup = try #require(try vault.backups().first)
        #expect(backup.reason == "Before the update" && backup.bytes > 0 && abs(backup.createdAt.timeIntervalSinceNow) < 60)

        #expect(try store.consume(approvalID: approval.id, tool: "t", arguments: [:]))
        try await store.pool.write { try Project(id: "1", name: "new").update($0) }
        try Data("new".utf8).write(to: extra)
        #expect(try names(helper) == ["new"])
        try await vault.restore(backup)

        #expect(try names(store) == ["old"])
        #expect(try names(helper) == ["old"], "an open connection elsewhere sees it too")
        #expect(try String(contentsOf: extra, encoding: .utf8) == "old")
        #expect(try !store.consume(approvalID: approval.id, tool: "t", arguments: [:]), "a used approval must not come back")
        #expect(try store.jobs(limit: 1).first?.state == .cancelled)
        // Both stores still write, and the state from before the restore can be had back.
        try helper.setValue(1, forKey: "k")
        #expect(try store.value(Int.self, forKey: "k") == 1)
        let before = try #require(try vault.backups().first)
        #expect(try vault.backups().count == 2)
        try await vault.restore(before)
        #expect(try names(store) == ["new"])
        #expect(try String(contentsOf: extra, encoding: .utf8) == "new")
    }

    @Test func anOlderBackupIsUpgraded() async throws {
        let folder = try TestFolder()
        do {
            let older = try SQLiteStore(url: folder.paths.database)
            try older.setValue("kept", forKey: "k")
            try await FileVault(store: older, paths: folder.paths, identity: identity).backUp(reason: "old version")
        }
        let store = try folder.store(), vault = FileVault(store: store, paths: folder.paths, identity: identity)
        // Opening it with the newer version made a copy as well.
        #expect(try vault.backups().map(\.reason) == ["Before the data was upgraded", "old version"])
        try await vault.restore(try #require(try vault.backups().last))
        #expect(try store.value(String.self, forKey: "k") == "kept")
        #expect(try names(store).isEmpty, "the app's table exists")
    }

    @Test func aFailedRestoreChangesNothing() async throws {
        let folder = try TestFolder(), store = try folder.store()
        let broken = Mutex(false)
        let part = VaultPart("part", backUp: { try Data("x".utf8).write(to: $0) },
                             restore: { _ in if broken.withLock({ let was = $0; $0 = false; return was }) { throw CocoaError(.fileWriteOutOfSpace) } })
        let vault = FileVault(store: store, paths: folder.paths, identity: identity, parts: [part])
        try await store.pool.write { try Project(id: "1", name: "old").insert($0) }
        try await vault.backUp(reason: "a")
        let backup = try #require(try vault.backups().first)
        try await store.pool.write { try Project(id: "1", name: "new").update($0) }

        broken.withLock { $0 = true }
        await #expect(throws: CocoaError.self) { try await vault.restore(backup) }
        #expect(try names(store) == ["new"], "records go back when a part fails")

        try Data("not a database, but long enough to look at".utf8).write(to: backup.url.appending(path: "app.sqlite"))
        let approval = Approval(tool: "t", summary: "", arguments: [:], requestedBy: "Codex")
        try store.save(approval)
        let count = try vault.backups().count
        let error = await #expect(throws: ShellError.self) { try await vault.restore(backup) }
        #expect(error?.kind == .invalid && error?.message.contains("Nothing was changed") == true)
        #expect(try names(store) == ["new"])
        #expect(try store.approval(id: approval.id)?.state == .pending, "a request that waits still waits")
        #expect(try vault.backups().count == count)
    }

    /// A part in one file, which can be told to fail.
    private func table(_ name: String, in folder: TestFolder, fails: @escaping @Sendable () -> Bool = { false }) -> (part: VaultPart, url: URL) {
        let url = folder.paths.root.appending(path: name), file = VaultPart.file(url)
        var part = file
        part.restore = { if fails() { throw CocoaError(.fileWriteOutOfSpace) }; try await file.restore?($0) }
        return (part, url)
    }

    @Test func aPartThatWasEmptyBecomesEmptyAgain() async throws {
        let folder = try TestFolder(), store = try folder.store(), fails = Mutex(false)
        let (tables, file) = table("tables", in: folder), (second, _) = table("second", in: folder) { fails.withLock { $0 } }
        let erased = Mutex(0), secrets = VaultPart("secrets", erase: { erased.withLock { $0 += 1 } })
        let vault = FileVault(store: store, paths: folder.paths, identity: identity, parts: [tables, second, secrets])
        try Data("s".utf8).write(to: folder.paths.root.appending(path: "second"))
        try await vault.backUp(reason: "empty")
        let empty = try #require(try vault.backups().first)
        try Data("later".utf8).write(to: file)
        try await vault.backUp(reason: "later")
        let later = try #require(try vault.backups().first)

        fails.withLock { $0 = true }
        await #expect(throws: CocoaError.self) { try await vault.restore(empty) }
        #expect(try String(contentsOf: file, encoding: .utf8) == "later", "a failed restore brings it back")
        fails.withLock { $0 = false }
        try await vault.restore(empty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        fails.withLock { $0 = true }
        await #expect(throws: CocoaError.self) { try await vault.restore(later) }
        #expect(!FileManager.default.fileExists(atPath: file.path), "and takes it away again")
        #expect(erased.withLock { $0 } == 0, "secrets stay")
    }

    @Test func aFolderOfFilesTakesPart() async throws {
        let folder = try TestFolder(), store = try folder.store(), files = folder.paths.files, manager = FileManager.default
        let vault = FileVault(store: store, paths: folder.paths, identity: identity, parts: [.folder(files)])
        func names() throws -> [String] { try manager.contentsOfDirectory(atPath: files.path).sorted() }
        try await vault.backUp(reason: "none yet")
        let empty = try #require(try vault.backups().first)
        try manager.createDirectory(at: files, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 5000).write(to: files.appending(path: "a.png"))
        try await vault.backUp(reason: "one")
        let one = try #require(try vault.backups().first)
        #expect(one.bytes > empty.bytes + 4000, "its size counts what is in the folder")
        try manager.removeItem(at: files.appending(path: "a.png"))
        try Data("b".utf8).write(to: files.appending(path: "b.png"))
        let export = try await vault.exportAll(to: folder.paths.root)
        #expect(manager.fileExists(atPath: export.appending(path: "files/b.png").path))
        try await vault.restore(one)
        #expect(try names() == ["a.png"])
        try await vault.restore(empty)
        #expect(!manager.fileExists(atPath: files.path))
        try await vault.restore(one)
        try await vault.deleteEverything()
        #expect(!manager.fileExists(atPath: files.path))
    }

    @Test func aRestoreCanCarrySomethingOver() async throws {
        let folder = try TestFolder(), store = try folder.store()
        let vault = FileVault(store: store, paths: folder.paths, identity: identity) { now, restored in
            try restored.setValue(now.value(String.self, forKey: "a"), forKey: "kept")
        }
        for (key, value) in [("a", "old"), ("b", "old")] { try store.setValue(value, forKey: key) }
        try await vault.backUp(reason: "a")
        for (key, value) in [("a", "new"), ("b", "new")] { try store.setValue(value, forKey: key) }
        try await vault.restore(try #require(try vault.backups().first))
        #expect(try ["a", "b", "kept"].map { try store.value(String.self, forKey: $0) } == ["old", "old", "new"])
    }

    @Test func recordsAreReplacedLast() async throws {
        let folder = try TestFolder(), store = try folder.store(), seen = Mutex<[String]>([])
        let part = VaultPart("part", backUp: { try Data().write(to: $0) },
                             restore: { _ in let now = try await store.pool.read { try Project.fetchAll($0).map(\.name) }; seen.withLock { $0 = now } })
        let vault = FileVault(store: store, paths: folder.paths, identity: identity, parts: [part])
        try await store.pool.write { try Project(id: "1", name: "old").insert($0) }
        try await vault.backUp(reason: "a")
        try await store.pool.write { try Project(id: "1", name: "new").update($0) }
        try await vault.restore(try #require(try vault.backups().first))
        #expect(try seen.withLock { $0 } == ["new"] && names(store) == ["old"])
    }

    // MARK: Before an upgrade, and without a store

    private func newer(_ folder: TestFolder, _ change: @escaping @Sendable (Database) throws -> Void) throws -> SQLiteStore {
        try SQLiteStore(url: folder.paths.database) { migrator in
            TestFolder.appMigrations(&migrator)
            migrator.registerMigration("2-change") { try change($0) }
        }
    }

    @Test func anUpgradeKeepsACopyThatLeavesTheTablesAlone() async throws {
        let folder = try TestFolder()
        do { let store = try folder.store(); try await store.pool.write { try Project(id: "1", name: "old").insert($0) } }
        #expect(try FileVault.backups(in: folder.paths).isEmpty, "a new file needs no copy")
        _ = try folder.store()
        #expect(try FileVault.backups(in: folder.paths).isEmpty, "nor does one that is up to date")

        let store = try newer(folder) { try $0.execute(sql: "UPDATE project SET name = 'spoiled'") }
        let (tables, file) = table("tables", in: folder)
        try Data("today".utf8).write(to: file)
        let vault = FileVault(store: store, paths: folder.paths, identity: identity, parts: [tables])
        let copy = try #require(try vault.backups().first)
        #expect(try vault.backups().count == 1 && names(store) == ["spoiled"])
        let kept = try DatabaseQueue(path: copy.url.appending(path: "app.sqlite").path)
        #expect(try await kept.read { try Project.fetchAll($0) } == [Project(id: "1", name: "old")])
        try kept.close()
        try await vault.restore(copy)
        #expect(try String(contentsOf: file, encoding: .utf8) == "today", "the copy says nothing about the tables")
    }

    @Test func aFailedUpgradeLeavesNoPileOfCopies() throws {
        let folder = try TestFolder()
        _ = try folder.store()
        for _ in 0..<3 {
            let error = #expect(throws: ShellError.self) { try newer(folder) { try $0.execute(sql: "nonsense") } }
            #expect(error == SQLiteStore.damaged)
        }
        #expect(try FileVault.backups(in: folder.paths).isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.paths.backups.path).isEmpty)
        _ = try folder.store() // the data itself is fine
    }

    @Test func theNewestGoodBackupReplacesADamagedDatabase() async throws {
        let folder = try TestFolder(), paths = folder.paths
        do {
            let store = try folder.store()
            let vault = FileVault(store: store, paths: paths, identity: identity, parts: [.file(paths.warehouse), .folder(paths.files)])
            try FileManager.default.createDirectory(at: paths.files, withIntermediateDirectories: true)
            for name in ["gone.png", "there.png"] { try Data("old".utf8).write(to: paths.files.appending(path: name)) }
            try await store.pool.write { try Project(id: "1", name: "good").insert($0) }
            try store.save(Approval(id: "a", tool: "t", summary: "", arguments: [:], requestedBy: "Chat", state: .approved))
            try Data("tables".utf8).write(to: paths.warehouse)
            try await vault.backUp(reason: "good")
            try await vault.backUp(reason: "damaged itself")
            try Data("not a database either, but quite long".utf8).write(to: try #require(try vault.backups().first).url.appending(path: "app.sqlite"))
            try store.pool.close()
        }
        let broken = Data("this is not a database, but long enough to look at".utf8)
        for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: paths.database.path + suffix) }
        try broken.write(to: paths.database)
        try FileManager.default.removeItem(at: paths.files.appending(path: "gone.png"))
        try Data("now".utf8).write(to: paths.files.appending(path: "there.png")); try Data("new".utf8).write(to: paths.files.appending(path: "new.png"))
        try Data("later".utf8).write(to: paths.warehouse); try Data("log".utf8).write(to: URL(filePath: paths.warehouse.path + ".wal"))
        #expect(#expect(throws: ShellError.self) { try folder.store() } == SQLiteStore.damaged)

        #expect(try FileVault.restoreNewestBackup(in: paths).reason == "good")
        let store = try folder.store()
        #expect(try names(store) == ["good"] && store.approval(id: "a")?.state == .expired)
        #expect(try String(contentsOf: paths.warehouse, encoding: .utf8) == "tables")
        #expect(try ["gone.png", "there.png", "new.png"].map { try String(contentsOf: paths.files.appending(path: $0), encoding: .utf8) } == ["old", "now", "new"])
        #expect(!FileManager.default.fileExists(atPath: paths.warehouse.path + ".wal"), "the old log does not belong to it")
        let kept = try #require(try FileManager.default.contentsOfDirectory(at: paths.backups, includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasPrefix("Set aside") })
        #expect(try Data(contentsOf: kept.appending(path: "app.sqlite")) == broken)
        #expect(try String(contentsOf: kept.appending(path: "warehouse.duckdb"), encoding: .utf8) == "later")
        #expect(FileManager.default.fileExists(atPath: kept.appending(path: "warehouse.duckdb.wal").path))
        #expect(try FileVault.backups(in: paths).count == 2, "what was set aside is not a backup")
    }

    @Test func withoutABackupNothingMoves() throws {
        let folder = try TestFolder(), broken = Data("this is not a database, but long enough to look at".utf8)
        try broken.write(to: folder.paths.database)
        let error = #expect(throws: ShellError.self) { try FileVault.restoreNewestBackup(in: folder.paths) }
        #expect(try error?.kind == .notFound && Data(contentsOf: folder.paths.database) == broken)
    }

    @Test func keepsTheLastTwenty() async throws {
        let folder = try TestFolder(), store = try folder.store()
        let vault = FileVault(store: store, paths: folder.paths, identity: identity)
        for i in 1...22 { try await vault.backUp(reason: "\(i)") }
        #expect(try vault.backups().map(\.reason) == (3...22).reversed().map(String.init))
        // Restoring the oldest one works, though its own safety backup pushes it off the list.
        try await vault.restore(try #require(try vault.backups().last))
        #expect(try vault.backups().count == 20)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.paths.backups.path).count == 20, "no leftovers")
    }

    @Test func exportsOpenFormats() async throws {
        let folder = try TestFolder(), store = try folder.store()
        let vault = FileVault(store: store, paths: folder.paths, identity: identity,
                              parts: [VaultPart("w", export: { try Data("a".utf8).write(to: $0.appending(path: "warehouse.csv")) })])
        try await store.pool.write { try Project(id: "1", name: "Say \"hi\",\nthere").insert($0) }
        try store.save(Approval(tool: "t", summary: "", arguments: ["n": [1, 2]], requestedBy: "Chat"))
        try store.setValue(["x": 1], forKey: "k")
        let result = try await vault.exportAll(to: folder.paths.root)
        #expect(try String(contentsOf: result.appending(path: "Records/project.csv"), encoding: .utf8) == "id,name\r\n1,\"Say \"\"hi\"\",\nthere\"\r\n")
        let projects = try JSONDecoder().decode([Project].self, from: Data(contentsOf: result.appending(path: "Records/project.json")))
        #expect(projects == [Project(id: "1", name: "Say \"hi\",\nthere")])
        let approvals = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: result.appending(path: "App/approval.json")))
        #expect(approvals.arrayValue?.first?["arguments"]?["n"] == [1, 2])
        let settings = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: result.appending(path: "App/setting.json")))
        #expect(settings.arrayValue?.first?["value"]?["x"] == 1)
        #expect(FileManager.default.fileExists(atPath: result.appending(path: "warehouse.csv").path))
        #expect(!FileManager.default.fileExists(atPath: result.appending(path: "Records/grdb_migrations.json").path))
    }

    @Test func textThatLooksLikeJSONStaysText() async throws {
        let folder = try TestFolder(), store = try folder.store(), names = ["[1]", #"{"b": 1, "a": 2}"#]
        try await store.pool.write { db in for name in names { try Project(id: name, name: name).insert(db) } }
        let result = try await FileVault(store: store, paths: folder.paths, identity: identity).exportAll(to: folder.paths.root)
        let projects = try JSONDecoder().decode([Project].self, from: Data(contentsOf: result.appending(path: "Records/project.json")))
        #expect(projects.map(\.name) == names)
    }

    @Test func deleteEverythingLeavesNothingBehind() async throws {
        let folder = try TestFolder(), store = try folder.store()
        let erased = Mutex(false)
        let vault = FileVault(store: store, paths: folder.paths, identity: identity, parts: [
            VaultPart("broken", erase: { throw ShellError(.failed, "stuck") }),
            VaultPart("secrets", erase: { erased.withLock { $0 = true } }),
        ])
        let marker = "find-me-\(UUID().uuidString)"
        try await store.pool.write { try Project(id: "1", name: marker).insert($0) }
        try store.setValue(marker, forKey: "k")
        try FileManager.default.createDirectory(at: folder.paths.telemetry, withIntermediateDirectories: true)
        for place in [folder.paths.telemetry, folder.paths.crashReports] { try Data(marker.utf8).write(to: place.appending(path: "x.json")) }
        try await vault.backUp(reason: "a")
        await #expect(throws: ShellError(.failed, "stuck")) { try await vault.deleteEverything() }
        #expect(erased.withLock { $0 }, "a part that fails does not stop the rest")
        #expect(try names(store).isEmpty && store.data(forKey: "k") == nil && vault.backups().isEmpty)
        let files = FileManager.default.enumerator(at: folder.paths.root, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        #expect(!files.isEmpty)
        for file in files where !file.hasDirectoryPath {
            #expect(try Data(contentsOf: file).range(of: Data(marker.utf8)) == nil, "\(file.lastPathComponent)")
        }
        try store.setValue(1, forKey: "k") // and it still works
    }
}
