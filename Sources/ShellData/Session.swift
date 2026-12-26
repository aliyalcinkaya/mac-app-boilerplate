import CDuckDB
import Foundation
import ShellCore

/// One open database, used on one thread and closed when it goes away.
final class Session {
    enum Access { case read, write }

    private var database: duckdb_database?
    private var connection: duckdb_connection?
    private let limits: DuckDBWarehouse.Limits
    private let cancellation: Cancellation

    /// `file` nil opens an empty database in memory. Apart from the database, only `files` can be read or written.
    init(file: URL?, access: Access, files: [URL], limits: DuckDBWarehouse.Limits, cancellation: Cancellation) throws {
        self.limits = limits
        self.cancellation = cancellation
        var config: duckdb_config?
        guard duckdb_create_config(&config) == DuckDBSuccess else { throw ShellError(.failed, String(localized: "The data file could not be opened.")) }
        defer { duckdb_destroy_config(&config) }
        var options = [
            "memory_limit": limits.memory, "max_temp_directory_size": "10GB",
            "autoinstall_known_extensions": "false", "autoload_known_extensions": "false",
            "allow_community_extensions": "false", "allow_persistent_secrets": "false",
        ]
        if access == .read, file != nil { options["access_mode"] = "READ_ONLY" }
        for (name, value) in options where duckdb_set_config(config, name, value) != DuckDBSuccess {
            throw ShellError(.failed, "DuckDB does not accept \(name) = \(value).")
        }

        let clock = ContinuousClock(), deadline = clock.now + limits.lockWait
        while true {
            try cancellation.check()
            var message: UnsafeMutablePointer<CChar>?
            if duckdb_open_ext(file?.path, &database, config, &message) == DuckDBSuccess { break }
            let text = message.map { String(cString: $0) } ?? ""
            duckdb_free(message)
            guard text.contains("Could not set lock") else {
                throw ShellError(.failed, String(localized: "The data file could not be opened."), recovery: text)
            }
            guard clock.now < deadline else {
                throw ShellError(.unavailable, String(localized: "The data is busy in another program."), recovery: String(localized: "Try again in a moment."))
            }
            usleep(50_000)
        }
        guard duckdb_connect(database, &connection) == DuckDBSuccess, let connection else {
            duckdb_close(&database)
            throw ShellError(.failed, String(localized: "The data file could not be opened."))
        }
        cancellation.watch(connection)
        do {
            // Then an error says of what kind it is.
            try write("SET errors_as_json = true")
            if !files.isEmpty { try write("SET allowed_paths = [\(files.map { literal($0.path) }.joined(separator: ", "))]") }
            try write("SET enable_external_access = false")
            try write("SET lock_configuration = true")
        } catch { close(); throw error }
    }

    deinit { close() }

    private func close() {
        cancellation.unwatch()
        duckdb_disconnect(&connection)
        duckdb_close(&database)
    }

    // MARK: Statements

    /// Runs one of the module's own statements that returns nothing of interest.
    func write(_ sql: String) throws { _ = try run(sql, limit: 1, readOnly: false) }
    func read(_ sql: String) throws -> [[JSONValue]] { try run(sql, limit: .max, readOnly: true).rows }

    func run(_ sql: String, limit: Int, readOnly: Bool) throws -> QueryResult {
        guard !sql.contains("\0") else { throw ShellError(.invalid, String(localized: "The query holds a character that is not allowed.")) }
        var extracted: duckdb_extracted_statements?
        let count = duckdb_extract_statements(connection, sql, &extracted)
        defer { duckdb_destroy_extracted(&extracted) }
        if count == 0, let error = duckdb_extract_statements_error(extracted) { throw failure(error) }
        guard count > 0 else { throw ShellError(.invalid, String(localized: "There is no query to run.")) }
        guard count == 1 else { throw ShellError(.notAllowed, String(localized: "Run one statement at a time.")) }

        var statement: duckdb_prepared_statement?
        defer { duckdb_destroy_prepare(&statement) }
        guard duckdb_prepare_extracted_statement(connection, extracted, 0, &statement) == DuckDBSuccess else {
            throw failure(duckdb_prepare_error(statement))
        }
        // The file is open read-only as well; this also refuses what would only change the session.
        // A PIVOT without a fixed list of values reports itself as MULTI.
        let readers = [DUCKDB_STATEMENT_TYPE_SELECT, DUCKDB_STATEMENT_TYPE_EXPLAIN, DUCKDB_STATEMENT_TYPE_MULTI]
        guard !readOnly || readers.contains(duckdb_prepared_statement_type(statement)) else {
            throw ShellError(.notAllowed, String(localized: "Only queries that read data can run here."))
        }

        var pending: duckdb_pending_result?
        defer { duckdb_destroy_pending(&pending) }
        // Streaming, so a query that would return far more than `limit` rows never holds them all.
        guard duckdb_pending_prepared_streaming(statement, &pending) == DuckDBSuccess else { throw failure(duckdb_pending_error(pending)) }
        // Step by step rather than in one call: DuckDB forgets an interrupt that arrives just before a query starts.
        while true {
            try cancellation.check()
            let state = duckdb_pending_execute_task(pending)
            if state == DUCKDB_PENDING_ERROR { throw failure(duckdb_pending_error(pending)) }
            if duckdb_pending_execution_is_finished(state) { break }
            if state == DUCKDB_PENDING_NO_TASKS_AVAILABLE { usleep(200) }
        }
        var result = duckdb_result()
        defer { duckdb_destroy_result(&result) }
        guard duckdb_execute_pending(pending, &result) == DuckDBSuccess else { throw failure(duckdb_result_error(&result)) }
        return try collect(&result, limit: limit)
    }

    /// DuckDB has to run such a statement in two steps, which a `COPY` can't hold. Every other mistake is left for the caller to find.
    func isPivotWithoutList(_ sql: String) throws -> Bool {
        var extracted: duckdb_extracted_statements?, statement: duckdb_prepared_statement?
        defer { duckdb_destroy_extracted(&extracted); duckdb_destroy_prepare(&statement) }
        guard duckdb_extract_statements(connection, sql, &extracted) == 1,
              duckdb_prepare_extracted_statement(connection, extracted, 0, &statement) == DuckDBSuccess else { return false }
        return duckdb_prepared_statement_type(statement) == DUCKDB_STATEMENT_TYPE_MULTI
    }

    private func collect(_ result: inout duckdb_result, limit: Int) throws -> QueryResult {
        let types = (0..<duckdb_column_count(&result)).map { column in
            var type = duckdb_column_logical_type(&result, column)
            defer { duckdb_destroy_logical_type(&type) }
            return ColumnType(type)
        }
        let columns = types.indices.map { TableInfo.Column(name: String(cString: duckdb_column_name(&result, idx_t($0))), type: types[$0].name) }
        if let index = types.firstIndex(where: { !$0.isReadable }) {
            throw ShellError(.invalid, String(localized: "The column “\(columns[index].name)” has the type \(columns[index].type), which can’t be shown."),
                             recovery: String(localized: "Convert it with CAST(… AS VARCHAR)."))
        }
        var rows: [[JSONValue]] = [], bytes = 0, truncated = false
        reading: while true {
            try cancellation.check()
            var chunk = duckdb_fetch_chunk(result)
            guard chunk != nil else {
                if let error = duckdb_result_error(&result) { throw failure(error) }
                break
            }
            defer { duckdb_destroy_data_chunk(&chunk) }
            let vectors = types.indices.map { duckdb_data_chunk_get_vector(chunk, idx_t($0)) }
            for row in 0..<Int(duckdb_data_chunk_get_size(chunk)) {
                guard rows.count < limit, bytes < limits.resultBytes else { truncated = true; break reading }
                let values = types.indices.map { types[$0].cell(vectors[$0], row) }
                bytes += values.reduce(0) { $0 + 16 + ($1.stringValue?.utf8.count ?? 0) }
                rows.append(values)
            }
        }
        return QueryResult(columns: columns, rows: rows, truncated: truncated, seconds: 0)
    }

    /// Runs a SELECT that reads nothing but `tables`, and refuses any other query before it starts.
    func run(_ sql: String, limit: Int, onlyTables tables: Set<String>) throws -> QueryResult {
        let parsed = try read("SELECT json_serialize_sql(\(literal(sql)))::VARCHAR").first?.first?.stringValue
        try ReadCheck(tables: tables).check(parsed.flatMap { try? JSONValue(parsing: $0) })
        // A second opinion from DuckDB itself. It has none on some queries that ReadCheck can read, such as UNPIVOT.
        let allowed = Set(tables.map(ReadCheck.Name.init))
        if let other = tableNames(in: sql)?.first(where: { !allowed.contains(ReadCheck.Name($0)) }) {
            throw ShellError(.notAllowed, String(localized: "This query can’t read from “\(other)” here."))
        }
        return try run(sql, limit: limit, readOnly: true)
    }

    func tablesRead(by sql: String) throws -> Set<String> {
        if let names = tableNames(in: sql) { return names }
        _ = try run("EXPLAIN \(sql)", limit: 0, readOnly: true) // Throws DuckDB's own message.
        throw ShellError(.invalid, String(localized: "The query could not be read."))
    }

    /// Nil when DuckDB can't tell.
    private func tableNames(in sql: String) -> Set<String>? {
        var names = duckdb_get_table_names(connection, sql, false)
        guard names != nil else { return nil }
        defer { duckdb_destroy_value(&names) }
        return Set((0..<duckdb_get_list_size(names)).compactMap { index in
            var child = duckdb_get_list_child(names, index)
            defer { duckdb_destroy_value(&child) }
            return take(duckdb_get_varchar(child))
        })
    }

    // MARK: Tables

    func exists(_ table: String) throws -> Bool {
        try !read("SELECT 1 FROM duckdb_tables() WHERE schema_name = 'main' AND lower(table_name) = lower(\(literal(table)))").isEmpty
    }

    func info(_ table: String) throws -> TableInfo {
        let columns = try read("""
            SELECT table_name, column_name, data_type FROM duckdb_columns()
            WHERE schema_name = 'main' AND lower(table_name) = lower(\(literal(table))) ORDER BY column_index
            """)
        let rows = try read("SELECT count(*) FROM \(identifier(table))").first?.first?.numberValue ?? 0
        return TableInfo(name: columns.first?.first?.stringValue ?? table, rows: Int64(rows),
                         columns: columns.map { .init(name: $0[1].stringValue ?? "", type: $0[2].stringValue ?? "") })
    }

    // MARK: Dates in a CSV file

    /// The columns that DuckDB would read as dates.
    func dates(in source: String) throws -> [String] {
        try read("SELECT column_name FROM (DESCRIBE SELECT * FROM \(source)) WHERE column_type IN ('DATE', 'TIMESTAMP')").compactMap(\.first?.stringValue)
    }

    /// Those of `columns` whose dates all fit more than one order, so nobody can tell whether 03/04/2026 is in April or in March.
    /// `source` gives them as text.
    func unclear(_ columns: [String], in source: String) throws -> [String] {
        let names = columns.map { "\"\($0.replacing("\"", with: "\"\""))\"" }
        let texts = names.map { #"regexp_replace(\#($0), '^\s*(\d+)\D(\d+)\D(\d+).*', '\1/\2/\3') AS \#($0)"# }.joined(separator: ", ")
        let tests = names.map { name in
            ["%d/%m/%Y", "%m/%d/%Y", "%y/%m/%d"].map { "(count(try_strptime(\(name), '\($0)')) = count(\(name)))::INT" }.joined(separator: " + ") + " > 1"
        }.joined(separator: ", ")
        let found = try read("SELECT \(tests) FROM (SELECT \(texts) FROM \(source))").first ?? []
        return zip(columns, found).filter { $0.1 == true }.map(\.0)
    }

    /// DuckDB writes its errors as JSON, sometimes after a word or two.
    private func failure(_ message: UnsafePointer<CChar>?) -> any Error {
        do { try cancellation.check() } catch { return error }
        let text = message.map { String(cString: $0) } ?? ""
        let details = text.firstIndex(of: "{").flatMap { try? JSONValue(parsing: String(text[$0...])) }
        return explain(type: details?["exception_type"]?.stringValue ?? "", details?["exception_message"]?.stringValue ?? text)
    }

    private func explain(type: String, _ text: String) -> ShellError {
        if type == "Permission" {
            return ShellError(.notAllowed, String(localized: "Queries can only read the app’s own tables, not files or web addresses."))
        }
        if text.contains("read-only mode") { return ShellError(.notAllowed, String(localized: "Only queries that read data can run here.")) }
        if type == "Out of Memory" {
            return ShellError(.failed, String(localized: "This needs more memory than the app allows."), recovery: String(localized: "Read fewer rows or columns, or add a filter."))
        }
        // DuckDB's own words point at the mistake in the SQL.
        return ShellError(.invalid, text.isEmpty ? String(localized: "The query failed.") : text)
    }
}

/// Copies and frees a string that DuckDB allocated.
func take(_ text: UnsafeMutablePointer<CChar>?) -> String? {
    guard let text else { return nil }
    defer { duckdb_free(text) }
    return String(cString: text)
}
