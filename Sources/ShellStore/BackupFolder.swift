import Foundation
import GRDB
import ShellCore

/// What a backup looks like on disk: a folder with the records, one file per part, and `backup.json`. Needs no open store.
enum BackupFolder {
    static let recordsFile = "app.sqlite"
    static let partial = ".partial-"
    private static let infoFile = "backup.json"

    struct Info: Codable {
        var createdAt: Date
        var reason: String
        /// The parts that took part, also those that had nothing to keep. A restore leaves every other part as it is. Nil means all.
        var parts: [String]?

        func covers(_ part: String) -> Bool { parts?.contains(part) ?? true }
    }

    /// Nil for a folder that is not a finished backup.
    static func info(_ folder: URL) -> Info? {
        guard !folder.lastPathComponent.hasPrefix(partial) else { return nil }
        return (try? Data(contentsOf: folder.appending(path: infoFile))).flatMap { try? JSONDecoder().decode(Info.self, from: $0) }
    }

    /// Finished backups, newest first.
    static func list(_ backups: URL) throws -> [BackupInfo] {
        guard FileManager.default.fileExists(atPath: backups.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil).compactMap { folder in
            guard let info = info(folder) else { return nil }
            let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey])
            let bytes = try (files?.allObjects as? [URL] ?? []).reduce(Int64(0)) { try $0 + Int64($1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
            return BackupInfo(url: folder, createdAt: info.createdAt, reason: info.reason, bytes: bytes)
        }.sorted { $0.createdAt > $1.createdAt }
    }

    /// For work in progress; the caller removes it.
    static func work(in backups: URL) throws -> URL {
        try FileManager.default.createDirectory(at: backups, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return try make(partial + UUID().uuidString, in: backups)
    }

    static func make(_ name: String, in backups: URL) throws -> URL {
        let url = backups.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return url
    }

    /// Built under a hidden name and renamed when complete, so a crash never leaves half a backup in the list.
    static func finish(_ work: URL, in backups: URL, _ info: Info) throws -> URL {
        try JSONEncoder().encode(info).write(to: work.appending(path: infoFile))
        let final = backups.appending(path: newName(), directoryHint: .isDirectory)
        try FileManager.default.moveItem(at: work, to: final)
        return final
    }

    static func newName() -> String { "\(stamp()) \(UUID().uuidString.prefix(4))" }

    /// `2026-12-23 14.05.09`, sortable and safe in a file name.
    static func stamp() -> String {
        Date.now.formatted(Date.VerbatimFormatStyle(
            format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)",
            locale: Locale(identifier: "en_US_POSIX"), timeZone: .current, calendar: Calendar(identifier: .gregorian)))
    }
}

/// For a database that cannot be opened, so before there is a store or a vault. Hold the lock from `AppPresence.claim` meanwhile.
public extension FileVault {
    /// Finished backups, newest first.
    static func backups(in paths: AppPaths) throws -> [BackupInfo] { try BackupFolder.list(paths.backups) }

    /// Puts the newest undamaged backup in place of the records and the data file, and says which one it was. The files that were
    /// there move to a folder "Set aside …" beside the backups; nothing is deleted. Open the store again after it.
    static func restoreNewestBackup(in paths: AppPaths) throws -> BackupInfo {
        try SQLiteStore.locked(paths.database) {
            for backup in try backups(in: paths) {
                let work = try BackupFolder.work(in: paths.backups)
                defer { try? FileManager.default.removeItem(at: work) }
                let records = work.appending(path: BackupFolder.recordsFile)
                do {
                    try FileManager.default.copyItem(at: backup.url.appending(path: BackupFolder.recordsFile), to: records)
                    try SQLiteStore.settle(try DatabaseQueue(path: records.path))
                } catch {
                    ShellLog.logger("store").error("A backup was skipped: \(error.localizedDescription, privacy: .public)")
                    continue
                }
                var changes = [(paths.database, ["", "-wal", "-shm"])]
                let name = paths.warehouse.lastPathComponent, data = backup.url.appending(path: name)
                if BackupFolder.info(backup.url)?.covers(name) == true {
                    if FileManager.default.fileExists(atPath: data.path) { try FileManager.default.copyItem(at: data, to: work.appending(path: name)) }
                    changes.append((paths.warehouse, ["", ".wal"]))
                }
                try swap(changes, from: work, aside: try BackupFolder.make("Set aside \(BackupFolder.newName())", in: paths.backups))
                putBackFiles(from: backup.url, in: paths)
                return backup
            }
            throw ShellError(.notFound, String(localized: "There is no backup that can be restored."))
        }
    }

    /// Photos the records name again but that were deleted since. The files that are there never change, so they stay.
    private static func putBackFiles(from backup: URL, in paths: AppPaths) {
        let kept = backup.appending(path: paths.files.lastPathComponent, directoryHint: .isDirectory)
        for file in (try? FileManager.default.contentsOfDirectory(at: kept, includingPropertiesForKeys: nil)) ?? [] {
            let place = paths.files.appending(path: file.lastPathComponent)
            guard !FileManager.default.fileExists(atPath: place.path) else { continue }
            do {
                try FileManager.default.createDirectory(at: paths.files, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try FileManager.default.copyItem(at: file, to: place)
            } catch { ShellLog.logger("store").error("A file was not put back: \(error.localizedDescription, privacy: .public)") }
        }
    }

    /// Moves each file and the ones beside it away, then the new one in. Undoes every move when one fails.
    private static func swap(_ changes: [(file: URL, suffixes: [String])], from work: URL, aside: URL) throws {
        var moved: [(from: URL, to: URL)] = []
        func move(_ from: URL, _ to: URL) throws {
            guard FileManager.default.fileExists(atPath: from.path) else { return }
            try FileManager.default.moveItem(at: from, to: to)
            moved.append((from, to))
        }
        do {
            for (file, suffixes) in changes {
                for suffix in suffixes {
                    let old = URL(filePath: file.path + suffix)
                    try move(old, aside.appending(path: old.lastPathComponent))
                }
                try move(work.appending(path: file.lastPathComponent), file)
            }
        } catch {
            for (from, to) in moved.reversed() { try? FileManager.default.moveItem(at: to, to: from) }
            throw error
        }
    }
}
