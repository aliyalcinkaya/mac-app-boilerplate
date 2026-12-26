import CryptoKit
import Foundation
import ShellCore

/// Where one connection's syncs left off, and the rows read so far. Without it a sync reads everything again.
struct SyncState: Codable, Sendable {
    struct Table: Codable, Sendable { var cursor: String?; var file: String, bytes: UInt64, rows: Int }
    /// Changes when the setup form's answers do, except which tables to read.
    var settings = ""
    /// Tells a new key from the one before without keeping either, and whose account it was. A key of another account starts again.
    var salt = UUID().uuidString, key = "", account: String?, isNewSignIn: Bool?
    var tables: [String: Table] = [:]

    static func read(_ folder: URL) -> SyncState? {
        (try? Data(contentsOf: folder.appending(path: "state.json"))).flatMap { try? JSONDecoder().decode(SyncState.self, from: $0) }
    }

    /// Forgets what was read, but not the rows of the tables in `kept`.
    mutating func startAgain(except kept: Set<String> = []) {
        tables = tables.filter { kept.contains($0.key) }.mapValues { Table(cursor: nil, file: $0.file, bytes: $0.bytes, rows: $0.rows) }
    }

    func save(_ folder: URL) throws { try JSONEncoder().encode(self).write(to: folder.appending(path: "state.json"), options: .atomic) }
}

/// One table's rows as lines of JSON, with a fingerprint of each row's key beside them. New rows go at the end;
/// `finish` keeps the last row of each key. The saved state says how much of the file counts, so a sync that breaks off leaves nothing half done.
final class TableLog {
    private struct Key: Hashable { let a: UInt64, b: UInt64 }
    private static let keySize = 16

    let table: String
    private let folder: URL, keys: [String]?
    private(set) var file: String, bytes: UInt64, rows: Int
    private var lines: FileHandle, marks: FileHandle
    private var waitingLines: [UInt8] = [], waitingMarks = Data()

    /// Goes on from `saved`, or starts empty.
    init(_ table: String, keys: [String]?, folder: URL, saved: SyncState.Table?) throws {
        self.table = table; self.keys = keys; self.folder = folder
        let known = saved.flatMap { Self.isIntact($0, folder) ? $0 : nil }
        file = known?.file ?? "\(table)-\(UUID().uuidString.prefix(8)).ndjson"; bytes = known?.bytes ?? 0; rows = known?.rows ?? 0
        (lines, marks) = try (Self.open(folder.appending(path: file)), Self.open(folder.appending(path: file + ".keys")))
        try lines.truncate(atOffset: bytes); try marks.truncate(atOffset: UInt64(rows * Self.keySize))
    }

    /// Whether the rows `saved` speaks of are still there, and their keys with them. Without both, the place a sync stopped at is no use.
    static func isIntact(_ saved: SyncState.Table, _ folder: URL) -> Bool {
        size(folder.appending(path: saved.file)).map { $0 >= saved.bytes } == true
            && size(folder.appending(path: saved.file + ".keys")).map { $0 >= UInt64(saved.rows * keySize) } == true
    }

    private static func size(_ url: URL) -> UInt64? { (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(UInt64.init) }
    private static func open(_ url: URL) throws -> FileHandle {
        if !FileManager.default.fileExists(atPath: url.path) { try Data().write(to: url) }
        return try FileHandle(forUpdating: url)
    }

    func add(_ row: [String: Value]) throws {
        Value.object(row).write(to: &waitingLines)
        waitingLines.append(10)
        // A row without a key counts as one of its own.
        let values = keys?.map { row[$0] ?? .null } ?? []
        let mark = values.contains { !$0.isMissing } ? Data(SHA256.hash(data: Data(Value.array(values).json.utf8)).prefix(Self.keySize))
            : withUnsafeBytes(of: UUID().uuid) { Data($0) }
        waitingMarks.append(mark)
        rows += 1
        if waitingLines.count > 1 << 20 { try flush() }
    }

    func flush() throws {
        try lines.write(contentsOf: Data(waitingLines)); try marks.write(contentsOf: waitingMarks)
        bytes += UInt64(waitingLines.count)
        waitingLines.removeAll(keepingCapacity: true); waitingMarks.removeAll(keepingCapacity: true)
    }

    /// Drops the rows whose day is one of `days`, before the new ones for those days come in.
    func remove(days: ClosedRange<String>, column: String) throws {
        try rewrite { _, line in
            guard let row = Value(json: line), let day = RowMaker.day(row[column]) else { return true }
            return !days.contains(day)
        }
    }

    /// Keeps the last row of each key.
    func finish() throws {
        try flush()
        var last: [Key: Int] = [:]
        last.reserveCapacity(rows)
        try eachMark { last[$1] = $0 }
        guard last.count < rows else { return }
        let marks = try Data(contentsOf: folder.appending(path: file + ".keys"), options: .mappedIfSafe)
        try rewrite { index, _ in last[Self.key(marks, index)] == index }
    }

    var state: SyncState.Table { SyncState.Table(cursor: nil, file: file, bytes: bytes, rows: rows) }

    /// The different texts in a column.
    func values(of column: String) throws -> [Value] {
        try flush()
        var seen = Set<Value>(), found: [Value] = []
        try Self.eachLine(folder.appending(path: file), upTo: bytes) { _, line in
            guard let value = Value(json: line)?[column], !value.isMissing, seen.insert(value).inserted else { return }
            found.append(value)
        }
        return found
    }

    func close() { try? lines.close(); try? marks.close() }

    /// The old file stays until the state that names the new one is saved.
    private func rewrite(_ keep: (Int, Data) throws -> Bool) throws {
        try flush()
        let old = file, name = "\(table)-\(UUID().uuidString.prefix(8)).ndjson"
        let oldMarks = try Data(contentsOf: folder.appending(path: old + ".keys"), options: .mappedIfSafe)
        let (newLines, newMarks) = try (Self.open(folder.appending(path: name)), Self.open(folder.appending(path: name + ".keys")))
        var out = Data(), outMarks = Data(), written: UInt64 = 0, kept = 0
        try Self.eachLine(folder.appending(path: old), upTo: bytes) { index, line in
            guard try keep(index, line) else { return }
            out.append(line); out.append(10); kept += 1
            outMarks.append(oldMarks.subdata(in: index * Self.keySize..<(index + 1) * Self.keySize))
            if out.count > 1 << 20 { try newLines.write(contentsOf: out); try newMarks.write(contentsOf: outMarks); written += UInt64(out.count); out.removeAll(keepingCapacity: true); outMarks.removeAll(keepingCapacity: true) }
        }
        try newLines.write(contentsOf: out); try newMarks.write(contentsOf: outMarks)
        close()
        (lines, marks, file, bytes, rows) = (newLines, newMarks, name, written + UInt64(out.count), kept)
    }

    private static func key(_ marks: Data, _ index: Int) -> Key {
        marks.withUnsafeBytes { Key(a: $0.loadUnaligned(fromByteOffset: index * keySize, as: UInt64.self), b: $0.loadUnaligned(fromByteOffset: index * keySize + 8, as: UInt64.self)) }
    }

    private func eachMark(_ body: (Int, Key) -> Void) throws {
        let marks = try Data(contentsOf: folder.appending(path: file + ".keys"), options: .mappedIfSafe)
        for index in 0..<rows { body(index, Self.key(marks, index)) }
    }

    private static func eachLine(_ url: URL, upTo end: UInt64, _ body: (Int, Data) throws -> Void) throws {
        let handle = try FileHandle(forReadingFrom: url); defer { try? handle.close() }
        var rest = Data(), read: UInt64 = 0, index = 0
        while read < end, let part = try handle.read(upToCount: Int(min(1 << 20, end - read))), !part.isEmpty {
            read += UInt64(part.count)
            rest.append(part)
            var start = rest.startIndex
            while let stop = rest[start...].firstIndex(of: 10) {
                try autoreleasepool { try body(index, Data(rest[start..<stop])) }
                index += 1; start = rest.index(after: stop)
            }
            rest = Data(rest[start...])
        }
    }
}
