import Foundation
import ShellCore

/// Something besides the record store that takes part in backup, export and delete: the warehouse file, the secret store.
/// Leave out what does not apply; secrets have only `erase`.
public struct VaultPart: Sendable {
    /// Its file name inside a backup, such as "warehouse.duckdb".
    public var name: String
    /// Writes a complete copy to this URL, or nothing when there is nothing to keep.
    public var backUp: (@Sendable (URL) async throws -> Void)?
    /// Puts back a copy `backUp` wrote. The file at the URL is the part's to move. When it throws, the data is as it was.
    /// When `backUp` wrote nothing, a restore calls `erase` instead, so a part with `restore` needs `erase` too.
    public var restore: (@Sendable (URL) async throws -> Void)?
    /// Adds files in open formats to this folder. Never write a secret.
    public var export: (@Sendable (URL) async throws -> Void)?
    public var erase: (@Sendable () async throws -> Void)?

    public init(_ name: String, backUp: (@Sendable (URL) async throws -> Void)? = nil,
                restore: (@Sendable (URL) async throws -> Void)? = nil, export: (@Sendable (URL) async throws -> Void)? = nil,
                erase: (@Sendable () async throws -> Void)? = nil) {
        self.name = name; self.backUp = backUp; self.restore = restore; self.export = export; self.erase = erase
    }

    /// A plain file that nothing holds open, such as a preferences file. An open database needs its own closures.
    public static func file(_ url: URL) -> VaultPart {
        VaultPart(url.lastPathComponent,
                  backUp: { if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.copyItem(at: url, to: $0) } },
                  restore: { copy in
                      if FileManager.default.fileExists(atPath: url.path) { _ = try FileManager.default.replaceItemAt(url, withItemAt: copy) }
                      else { try FileManager.default.moveItem(at: copy, to: url) }
                  },
                  erase: { if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) } })
    }
}

public extension VaultPart {
    /// A folder of files that are written once and never changed, such as photos. An export has it under the same name.
    static func folder(_ url: URL) -> VaultPart {
        var part = file(url)
        part.export = { [backUp = part.backUp] in try await backUp?($0.appending(path: url.lastPathComponent)) }
        return part
    }
}

/// Backups, export and delete for the record store and every registered part. One operation runs at a time.
public actor FileVault: DataVault {
    public static let backupsKept = 20
    private let store: SQLiteStore
    private let paths: AppPaths
    private let appName: String
    private let parts: [VaultPart]
    private let carryOver: @Sendable (_ now: SQLiteStore, _ restored: SQLiteStore) throws -> Void
    private var last: Task<Void, Never>?

    /// A restore calls `carryOver` just before it swaps the records. What has to outlast the restore goes into `restored`.
    public init(store: SQLiteStore, paths: AppPaths, identity: AppIdentity, parts: [VaultPart] = [],
                carryOver: @escaping @Sendable (_ now: SQLiteStore, _ restored: SQLiteStore) throws -> Void = { _, _ in }) {
        self.store = store; self.paths = paths; appName = identity.name; self.parts = parts; self.carryOver = carryOver
    }

    // MARK: DataVault

    @discardableResult public func backUp(reason: String) async throws -> URL {
        try await inTurn {
            let url = try await self.makeBackup(reason: reason)
            try self.removeOldBackups()
            return url
        }
    }

    /// Newest first.
    public nonisolated func backups() throws -> [BackupInfo] { try Self.backups(in: paths) }

    /// Checks the backup, backs up what is there now, then puts the chosen backup in place while the app keeps running. If any part
    /// fails, the ones before it are put back. Call `ShellSettings.reload()` after it.
    public func restore(_ backup: BackupInfo) async throws {
        try await inTurn {
            guard let info = BackupFolder.info(backup.url),
                  FileManager.default.fileExists(atPath: backup.url.appending(path: BackupFolder.recordsFile).path) else {
                throw ShellError(.notFound, String(localized: "This backup is no longer there."), recovery: String(localized: "Choose another backup."))
            }
            // Work on a copy: records are upgraded to today's tables first, and the backup itself stays as it was.
            let work = try self.copyForRestoring(backup.url)
            defer { try? FileManager.default.removeItem(at: work) }
            let records: SQLiteStore
            do { records = try self.store.prepareRecords(from: work.appending(path: BackupFolder.recordsFile)) }
            catch let error as ShellError where error == SQLiteStore.damaged {
                throw ShellError(.invalid, String(localized: "This backup is damaged. Nothing was changed."), recovery: String(localized: "Choose another backup."))
            }
            let before = try await self.makeBackup(reason: String(localized: "Before restoring a backup"))
            var replaced: [VaultPart] = []
            do {
                // The records go last, in one quick transaction. A part can wait long for another process, and a crash in that time
                // must not leave new records beside old tables.
                for part in self.parts where info.covers(part.name) {
                    try await self.putBack(part, from: work)
                    replaced.append(part)
                }
                try self.carryOver(self.store, records)
                try self.store.replaceRecords(with: records)
            } catch {
                do {
                    let work = try self.copyForRestoring(before)
                    defer { try? FileManager.default.removeItem(at: work) }
                    for part in replaced { try await self.putBack(part, from: work) }
                } catch let second {
                    throw ShellError(.failed, String(localized: "The backup could not be restored, and some data may be missing: \(second.localizedDescription)"),
                                     recovery: String(localized: "Restore the newest backup in the list."))
                }
                throw error
            }
            try self.removeOldBackups()
        }
    }

    public func exportAll(to folder: URL) async throws -> URL {
        try await inTurn {
            let result = folder.appending(path: "\(self.appName.replacing("/", with: "-")) Export \(BackupFolder.stamp())", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: result, withIntermediateDirectories: true)
            do {
                try RecordExport.write(self.store.pool, to: result)
                for part in self.parts { try await part.export?(result) }
            } catch {
                try? FileManager.default.removeItem(at: result)
                throw error
            }
            return result
        }
    }

    /// Records, every part, backups, crash reports and waiting statistics. Carries on past a failure so as little as possible stays, then
    /// throws the first one.
    public func deleteEverything() async throws {
        try await inTurn {
            var failure: (any Error)?
            for part in self.parts {
                do { try await part.erase?() } catch { failure = failure ?? error }
            }
            do {
                let empty = try BackupFolder.work(in: self.paths.backups)
                defer { try? FileManager.default.removeItem(at: empty) }
                try self.store.replaceRecords(with: self.store.prepareRecords(from: empty.appending(path: BackupFolder.recordsFile)), mustClearLog: true)
            } catch { failure = failure ?? error }
            for folder in [self.paths.backups, self.paths.crashReports, self.paths.telemetry] {
                do {
                    for item in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
                        try FileManager.default.removeItem(at: item)
                    }
                } catch { failure = failure ?? error }
            }
            if let failure { throw failure }
        }
    }

    // MARK: Steps

    /// An actor lets calls interleave at every `await`; a restore in the middle of a backup would mix two states.
    private func inTurn<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let previous = last
        let task = Task { await previous?.value; return try await work() }
        last = Task { _ = try? await task.value }
        return try await task.value
    }

    private nonisolated func makeBackup(reason: String) async throws -> URL {
        let work = try BackupFolder.work(in: paths.backups)
        defer { try? FileManager.default.removeItem(at: work) }
        try store.copy(to: work.appending(path: BackupFolder.recordsFile))
        let kept = parts.filter { $0.backUp != nil }
        for part in kept { try await part.backUp?(work.appending(path: part.name)) }
        return try BackupFolder.finish(work, in: paths.backups, .init(createdAt: .now, reason: reason, parts: kept.map(\.name)))
    }

    private nonisolated func copyForRestoring(_ backup: URL) throws -> URL {
        let work = try BackupFolder.work(in: paths.backups)
        do {
            for name in [BackupFolder.recordsFile] + parts.map(\.name) {
                let file = backup.appending(path: name)
                if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.copyItem(at: file, to: work.appending(path: name)) }
            }
        } catch {
            try? FileManager.default.removeItem(at: work)
            throw error
        }
        return work
    }

    /// Without a file the part was empty at the time of the backup, so it becomes empty again.
    private nonisolated func putBack(_ part: VaultPart, from folder: URL) async throws {
        guard let restore = part.restore else { return }
        let file = folder.appending(path: part.name)
        if FileManager.default.fileExists(atPath: file.path) { try await restore(file) } else { try await part.erase?() }
    }

    private nonisolated func removeOldBackups() throws {
        for old in try backups().dropFirst(Self.backupsKept) { try FileManager.default.removeItem(at: old.url) }
        // Left by a crash; nothing else is running, because operations take turns.
        for item in try FileManager.default.contentsOfDirectory(at: paths.backups, includingPropertiesForKeys: nil)
        where item.lastPathComponent.hasPrefix(BackupFolder.partial) { try FileManager.default.removeItem(at: item) }
    }
}
