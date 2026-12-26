import Darwin
import Foundation
import ShellCore

/// The app's large data: one DuckDB file, shared with the MCP helper.
///
/// DuckDB locks the file for as long as it is open, so every call opens it, does its work and closes it again.
/// Calls on the same file run one after the other; cancelling one stops it, also while it waits.
public final class DuckDBWarehouse: Warehouse {
    private let file: URL
    private let limits: Limits
    private let queue: FileQueue

    struct Limits: Sendable {
        var memory: String
        var resultBytes = 64 << 20
        var lockWait: Duration
    }

    /// - Parameters:
    ///   - memoryLimit: The most memory one operation may use, in DuckDB's notation. Larger work spills to disk.
    ///   - lockWait: How long to keep trying while another process has the file open.
    public convenience init(file: URL, memoryLimit: String = "2GB", lockWait: Duration = .seconds(10)) {
        self.init(file: file, limits: Limits(memory: memoryLimit, lockWait: lockWait))
    }

    init(file: URL, limits: Limits) {
        // One real path per file, so two instances on the same file share a queue.
        self.file = file.deletingLastPathComponent().resolvingSymlinksInPath().appending(path: file.lastPathComponent)
        self.limits = limits
        queue = .shared(for: self.file.path)
    }

    // MARK: Reading

    public func tables() async throws -> [TableInfo] {
        try await use(.read) { session in
            try session.read("SELECT table_name FROM duckdb_tables() WHERE schema_name = 'main' AND NOT internal ORDER BY table_name")
                .compactMap(\.first?.stringValue).map(session.info)
        }
    }

    public func query(_ sql: String, limit: Int) async throws -> QueryResult {
        try await timed { try $0.run(sql, limit: max(0, limit), readOnly: true) }
    }

    /// For a caller that may see some tables only, such as an AI tool. Refuses, before it runs, any query that is not one SELECT over
    /// `tables`: other tables, views, files, the catalog, SHOW and DESCRIBE, and table functions that could reach any of these.
    public func query(_ sql: String, limit: Int, onlyTables tables: Set<String>) async throws -> QueryResult {
        try await timed { try $0.run(sql, limit: max(0, limit), onlyTables: tables) }
    }

    private func timed(_ work: @escaping @Sendable (Session) throws -> QueryResult) async throws -> QueryResult {
        try await use(.read) { session in
            let clock = ContinuousClock(), start = clock.now
            var result = try work(session)
            result.seconds = (clock.now - start) / .seconds(1)
            return result
        }
    }

    /// The tables a query names, also inside views, subqueries and `query('…')`, without running it. Not a guard: `read_duckdb`, SHOW
    /// and the catalog reach tables without naming them. To keep a caller to some tables, use `query(_:limit:onlyTables:)`.
    public func tablesRead(by sql: String) async throws -> Set<String> {
        try await use(.read) { try $0.tablesRead(by: sql) }
    }

    // MARK: Writing

    public func importFile(_ url: URL, table: String) async throws -> TableInfo {
        let target = try identifier(table)
        guard url.isFileURL, FileManager.default.isReadableFile(atPath: url.path) else {
            throw ShellError(.notFound, String(localized: "The file “\(url.lastPathComponent)” could not be read."))
        }
        let name = url.lastPathComponent.lowercased()
        let zipped = name.hasSuffix(".gz")
        let kind = (zipped ? String(name.dropLast(3)) : name).split(separator: ".").last.map(String.init) ?? ""
        // The whole file decides each column's type, so a late odd value can't fail the import.
        let reader = switch kind {
        case "csv", "tsv", "txt": ("read_csv", ", sample_size = -1")
        case "json", "jsonl", "ndjson": ("read_json", ", sample_size = -1, map_inference_threshold = -1")
        case "parquet" where !zipped: ("read_parquet", "")
        default: throw ShellError(.invalid, String(localized: "Choose a CSV, JSON or Parquet file."))
        }
        return try await withTemporaryFolder { folder in
            // DuckDB expands * ? [ ] in paths, so it gets a link with a plain name instead.
            let link = folder.appending(path: "import.\(kind)\(zipped ? ".gz" : "")")
            let original = url.resolvingSymlinksInPath()
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: original)
            return try await self.use(.write, files: [link, original]) { session in
                func source(_ texts: [String] = []) -> String {
                    let types = texts.map { "\(literal($0)): 'VARCHAR'" }.joined(separator: ", ")
                    return "\(reader.0)(\(literal(link.path))\(reader.1)\(texts.isEmpty ? "" : ", types = {\(types)}"))"
                }
                let dates = reader.0 == "read_csv" ? try session.dates(in: source()) : []
                let unclear = dates.isEmpty ? [] : try session.unclear(dates, in: source(dates))
                // One statement, so DuckDB keeps the old table when reading the file fails.
                try session.write("CREATE OR REPLACE TABLE \(target) AS SELECT * FROM \(source(unclear))")
                return try session.info(table)
            }
        }
    }

    /// With no rows there are no columns to create: an existing table is emptied, a missing one stays missing
    /// and comes back with no columns.
    public func importRows(_ rows: [[String: JSONValue]], table: String) async throws -> TableInfo {
        let target = try identifier(table)
        guard !rows.isEmpty else {
            return try await use(.write) { session in
                guard try session.exists(table) else { return TableInfo(name: table, rows: 0, columns: []) }
                try session.write("DELETE FROM \(target)")
                return try session.info(table)
            }
        }
        guard rows.contains(where: { !$0.isEmpty }) else { throw ShellError(.invalid, String(localized: "These rows have no fields.")) }
        return try await withTemporaryFolder { folder in
            let source = folder.appending(path: "rows.ndjson")
            try writeLines(rows, to: source)
            return try await self.use(.write, files: [source]) { session in
                try session.write("""
                    CREATE OR REPLACE TABLE \(target) AS SELECT * FROM read_json(\(literal(source.path)), \
                    format = 'newline_delimited', records = true, sample_size = -1, map_inference_threshold = -1)
                    """)
                return try session.info(table)
            }
        }
    }

    /// The finished file replaces `url` in one step; a failed export leaves what was there.
    public func export(_ sql: String, to url: URL, format: ExportFormat) async throws {
        let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.resolvingSymlinksInPath().appending(path: "export.\(format.rawValue)")
        let options = switch format {
        case .csv: "FORMAT csv, HEADER true"
        case .json: "FORMAT json, ARRAY true"
        case .parquet: "FORMAT parquet"
        }
        try await use(.read, files: [output]) { session in
            if try session.isPivotWithoutList(sql) {
                throw ShellError(.invalid, String(localized: "This PIVOT can’t be exported as it is. Add a fixed list of values, such as IN ('a', 'b')."))
            }
            // query() takes the person's SQL as text and accepts a single SELECT only, so it can't break out of the COPY.
            try session.write("COPY (SELECT * FROM query(\(literal(sql)))) TO \(literal(output.path)) (\(options), USE_TMP_FILE false)")
        }
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: output)
        } else {
            try FileManager.default.moveItem(at: output, to: url)
        }
    }

    public func dropTable(_ name: String) async throws {
        let target = try identifier(name)
        try await use(.write) { session in
            guard try session.exists(name) else { throw ShellError(.notFound, String(localized: "There is no table called “\(name)”.")) }
            try session.write("DROP TABLE \(target)")
        }
    }

    // MARK: The whole file, for backup, restore and delete

    /// Copies the data file. Returns false when there is no data yet, or none that can be read: a damaged file is kept as it is beside
    /// `destination`, with `.damaged` after its name, so it stops no backup and no restore.
    @discardableResult public func copyFile(to destination: URL) async throws -> Bool {
        try await queue.run { [self] cancellation in
            guard FileManager.default.fileExists(atPath: file.path) else { return false }
            let session: Session
            do {
                // After a crash some data is still in the write-ahead log; opening for writing merges it.
                if FileManager.default.fileExists(atPath: log.path) { _ = try open(.write, files: [], cancellation) }
                session = try open(.read, files: [], cancellation) // Holds off writers in other processes during the copy.
            } catch let error as ShellError where error.kind == .failed {
                let damaged = destination.path + ".damaged"
                try FileManager.default.copyItem(atPath: file.path, toPath: damaged)
                if FileManager.default.fileExists(atPath: log.path) { try FileManager.default.copyItem(atPath: log.path, toPath: damaged + ".wal") }
                return false
            }
            try withExtendedLifetime(session) { try FileManager.default.copyItem(at: file, to: destination) }
            return true
        }
    }

    /// Puts a copy made by `copyFile` in place of the current data.
    public func replaceFile(with copy: URL) async throws {
        try await queue.run { [self] cancellation in
            let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: file, create: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let incoming = folder.appending(path: file.lastPathComponent)
            try FileManager.default.copyItem(at: copy, to: incoming)
            _ = try Session(file: incoming, access: .read, files: [], limits: limits, cancellation: cancellation) // Refuses a file that is not a database.
            try waitUntilUnused(cancellation)
            try removeIfPresent(log)
            guard rename(incoming.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        }
    }

    /// Writes every table to a folder as one CSV file each. Of a damaged file it writes the copy that `copyFile` makes.
    public func exportTables(to folder: URL) async throws {
        let tables: [TableInfo]
        do { tables = try await self.tables() }
        catch let error as ShellError where error.kind == .failed { try await copyFile(to: folder.appending(path: file.lastPathComponent)); return }
        var used: Set<String> = []
        for table in tables {
            let safe = String(table.name.map { "/:\\\n".contains($0) ? "-" : $0 }.prefix(100)), base = safe.hasPrefix(".") ? "_" + safe : safe
            var name = base, number = 2
            while !used.insert(name.lowercased()).inserted { name = "\(base) \(number)"; number += 1 }
            try await export("SELECT * FROM \(identifier(table.name))", to: folder.appending(path: "\(name).csv"), format: .csv)
        }
    }

    /// Deletes the data file.
    public func deleteFile() async throws {
        try await queue.run { [self] cancellation in
            guard FileManager.default.fileExists(atPath: file.path) else { return }
            try waitUntilUnused(cancellation)
            try removeIfPresent(log)
            try removeIfPresent(file)
        }
    }

    // MARK: Helpers

    private var log: URL { URL(filePath: file.path + ".wal") }

    private func use<T: Sendable>(_ access: Session.Access, files: [URL] = [], _ work: @escaping @Sendable (Session) throws -> T) async throws -> T {
        try await queue.run { [self] in try work(try open(access, files: files, $0)) }
    }

    private func open(_ access: Session.Access, files: [URL], _ cancellation: Cancellation) throws -> Session {
        // Before the first import there is no file. Reading then sees an empty database, so "no such table" reads the same.
        let missing = access == .read && !FileManager.default.fileExists(atPath: file.path)
        return try Session(file: missing ? nil : file, access: access, files: files, limits: limits, cancellation: cancellation)
    }

    /// A damaged file can still be replaced or deleted; one that another process is using can't.
    private func waitUntilUnused(_ cancellation: Cancellation) throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do { _ = try open(.write, files: [], cancellation) }
        catch let error as ShellError where error.kind != .unavailable {}
    }

    private func withTemporaryFolder<T>(_ work: (URL) async throws -> T) async throws -> T {
        let folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "warehouse-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        return try await work(folder)
    }
}

private func removeIfPresent(_ url: URL) throws {
    do { try FileManager.default.removeItem(at: url) } catch CocoaError.fileNoSuchFile {}
}

private func writeLines(_ rows: [[String: JSONValue]], to url: URL) throws {
    guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
        throw CocoaError(.fileWriteUnknown)
    }
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes] // Sorted, so columns keep one order.
    var buffer = Data()
    for row in rows {
        do { buffer += try encoder.encode(row) }
        catch { throw ShellError(.invalid, String(localized: "A row holds a number that JSON can’t store.")) }
        buffer.append(0x0A)
        if buffer.count > 1 << 20 { try Task.checkCancellation(); try handle.write(contentsOf: buffer); buffer.removeAll(keepingCapacity: true) }
    }
    try handle.write(contentsOf: buffer)
}

/// A table name as SQL, whatever characters it holds.
func identifier(_ name: String) throws -> String {
    guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !name.contains("\0") else {
        throw ShellError(.invalid, String(localized: "Give the table a name."))
    }
    return "main.\"\(name.replacingOccurrences(of: "\"", with: "\"\""))\""
}

func literal(_ text: String) -> String { "'\(text.replacingOccurrences(of: "'", with: "''"))'" }
