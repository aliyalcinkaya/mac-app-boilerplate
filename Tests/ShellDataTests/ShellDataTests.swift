import Foundation
import ShellCore
@testable import ShellData
import Testing

/// A folder that goes away with the test.
final class Folder: Sendable {
    let url = FileManager.default.temporaryDirectory.appending(path: "ShellDataTests-\(UUID().uuidString)")
    init() throws { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
    deinit { try? FileManager.default.removeItem(at: url) }
    var warehouse: DuckDBWarehouse { DuckDBWarehouse(file: url.appending(path: "warehouse.duckdb")) }
    func write(_ text: String, _ name: String) throws -> URL {
        let file = url.appending(path: name)
        try Data(text.utf8).write(to: file)
        return file
    }
}

private func kind(_ work: () async throws -> some Any) async -> ShellError.Kind? {
    do { _ = try await work(); return nil } catch { return (error as? ShellError)?.kind }
}

@Suite struct ReadingTests {
    let folder: Folder, warehouse: DuckDBWarehouse
    init() async throws { folder = try Folder(); warehouse = folder.warehouse }

    private func value(_ sql: String) async throws -> JSONValue? { try await warehouse.query("SELECT " + sql, limit: 1).rows.first?.first }

    @Test func emptyWarehouse() async throws {
        #expect(try await warehouse.tables().isEmpty)
        #expect(try await warehouse.query("SELECT 1 AS one", limit: 10).rows == [[1]])
        #expect(!FileManager.default.fileExists(atPath: folder.url.appending(path: "warehouse.duckdb").path))
    }

    @Test(arguments: [
        ("9007199254740992", 9007199254740992), ("9007199254740993", "9007199254740993"), ("-9223372036854775808", "-9223372036854775808"),
        ("18446744073709551615::UBIGINT", "18446744073709551615"), ("sum(x) FROM (VALUES (1::BIGINT), (2)) t(x)", 3),
        ("-170141183460469231731687303715884105727::HUGEINT", "-170141183460469231731687303715884105727"),
        ("340282366920938463463374607431768211455::UHUGEINT", "340282366920938463463374607431768211455"),
        ("12.50::DECIMAL(4,2)", 12.5), ("-0.05::DECIMAL(9,2)", -0.05), ("0.1::DECIMAL(18,1)", 0.1),
        ("12345678901234567.89::DECIMAL(19,2)", "12345678901234567.89"), ("-0.00000000000000012345678901234567890::DECIMAL(38,35)", "-0.00000000000000012345678901234567890"),
        ("0.1::FLOAT", 0.1), ("0.1::DOUBLE", 0.1), ("'nan'::DOUBLE", "NaN"), ("'-inf'::DOUBLE", "-Infinity"), ("true", true), ("NULL", .null),
        ("DATE '2026-01-02'", "2026-01-02"), ("TIMESTAMP '2026-01-02 03:04:05.678'", "2026-01-02T03:04:05.678"),
        ("TIMESTAMPTZ '2026-01-02 03:04:05+02'", "2026-01-02T01:04:05Z"), ("TIMESTAMP_NS '2026-01-02 03:04:05.123456789'", "2026-01-02T03:04:05.123456789"),
        ("TIMESTAMP_S '2026-01-02 03:04:05'", "2026-01-02T03:04:05"), ("TIMESTAMP_MS '2026-01-02 03:04:05.5'", "2026-01-02T03:04:05.5"),
        ("TIME '03:04:05'", "03:04:05"), ("'infinity'::TIMESTAMP", "infinity"), ("INTERVAL 1 MONTH", "1 month"),
        ("'short'", "short"), ("'a much longer piece of text, with an é'", "a much longer piece of text, with an é"),
        ("UUID '0a1b2c3d-0000-4000-8000-00000000ffff'", "0a1b2c3d-0000-4000-8000-00000000ffff"), ("'ab\\x01'::BLOB", "ab\\x01"), ("'0101'::BIT", "0101"),
        ("'b'::ENUM ('a', 'b')", "b"), ("[1, NULL, 3]", "[1,null,3]"), ("[]::INTEGER[]", "[]"), ("[1, 2]::INTEGER[2]", "[1,2]"),
        ("{'a': 1, 'b': [{'c': 'x'}]}", "{\"a\":1,\"b\":[{\"c\":\"x\"}]}"), ("MAP {'k': 1.5}", "{\"k\":1.5}"),
        ("union_value(n := 7)", 7), ("'{\"a\":1}'::JSON", "{\"a\":1}"),
    ] as [(String, JSONValue)])
    func keepsEveryValue(sql: String, expected: JSONValue) async throws {
        #expect(try await value(sql) == expected)
    }

    @Test func nestedValuesPastTheFirstRow() async throws {
        let result = try await warehouse.query("SELECT [i, i + 1] AS l, [i, -i]::BIGINT[2] AS a, {'v': i} AS s FROM range(3000) t(i)", limit: 3000)
        #expect(result.rows.last == ["[2999,3000]", "[2999,-2999]", "{\"v\":2999}"])
        #expect(result.columns.map(\.type) == ["BIGINT[]", "BIGINT[2]", "STRUCT(v BIGINT)"])
    }

    @Test func rowAndSizeLimits() async throws {
        let some = try await warehouse.query("SELECT * FROM range(1000000000)", limit: 5000)
        #expect(some.rows.count == 5000 && some.truncated)
        let all = try await warehouse.query("SELECT * FROM range(5000)", limit: 5000)
        #expect(all.rows.count == 5000 && !all.truncated)
        let small = DuckDBWarehouse(file: folder.url.appending(path: "small.duckdb"), limits: .init(memory: "100MB", resultBytes: 100_000, lockWait: .seconds(1)))
        let wide = try await small.query("SELECT repeat('x', 1000) FROM range(5000)", limit: 5000)
        #expect(wide.truncated && wide.rows.count < 200)
        #expect(await kind { try await small.query("SELECT list(repeat('x', 1000) || i) FROM range(1000000) t(i)", limit: 1) } == .failed)
    }

    @Test func duplicateColumnNames() async throws {
        let result = try await warehouse.query("SELECT 1 AS a, 2 AS a", limit: 1)
        #expect(result.columns.map(\.name) == ["a", "a"] && result.rows == [[1, 2]])
    }

    @Test func pivotAndDescribe() async throws {
        _ = try await warehouse.importRows([["k": "a", "v": 1], ["k": "b", "v": 2]], table: "t")
        #expect(try await warehouse.query("PIVOT t ON k USING sum(v)", limit: 5).rows == [[1, 2]])
        #expect(try await warehouse.query("DESCRIBE t;", limit: 5).rows.count == 2)
        #expect(try await warehouse.query("SHOW TABLES -- all", limit: 5).rows == [["t"]])
    }

    @Test(arguments: [true, false])
    func refusesEverythingButReading(withFile: Bool) async throws {
        if withFile { _ = try await warehouse.importRows([["a": 1]], table: "t") }
        let outside = try folder.write("secret", "outside.txt").path
        for sql in ["INSERT INTO t VALUES (2)", "CREATE TABLE x AS SELECT 1", "CREATE TEMP TABLE x AS SELECT 1", "DROP TABLE t", "ATTACH ':memory:' AS m",
                    "COPY (SELECT 1) TO '\(folder.url.path)/leak.csv'", "SET enable_external_access = true", "RESET lock_configuration", "INSTALL httpfs", "LOAD httpfs",
                    "SELECT 1; SELECT 2", "SELECT 1; DROP TABLE t", "BEGIN", "CHECKPOINT", "EXPORT DATABASE '\(folder.url.path)'", "", "-- nothing",
                    "SELECT * FROM read_text('\(outside)')", "SELECT * FROM '\(outside)'", "SELECT * FROM glob('/*')",
                    "SELECT * FROM read_csv('https://example.com/a.csv')", "SELECT * FROM query('SELECT 1; DROP TABLE t')"] {
            await #expect(throws: ShellError.self, "\(sql)") { try await warehouse.query(sql, limit: 10) }
        }
        #expect(!FileManager.default.fileExists(atPath: folder.url.path + "/leak.csv"))
        if withFile { #expect(try await warehouse.query("SELECT * FROM t", limit: 5).rows == [[1]]) }
    }

    @Test func findsTheTablesAQueryReads() async throws {
        for name in ["a", "b", "odd \"name\""] { _ = try await warehouse.importRows([["x": 1]], table: name) }
        #expect(try await warehouse.tablesRead(by: "WITH w AS (SELECT * FROM a) SELECT (SELECT max(x) FROM main.b) FROM w") == ["a", "b"])
        #expect(try await warehouse.tablesRead(by: "SELECT * FROM query('FROM a')") == ["a"])
        #expect(try await warehouse.tablesRead(by: "SELECT * FROM query_table('b')") == ["b"])
        #expect(try await warehouse.tablesRead(by: "FROM \"odd \"\"name\"\"\"") == ["odd \"name\""])
        await #expect(throws: ShellError.self) { try await warehouse.tablesRead(by: "SELEC 1") }
    }
}

/// What an AI tool may reach when one table is kept from it.
@Suite struct OnlyTablesTests {
    let folder: Folder, warehouse: DuckDBWarehouse
    var file: String { folder.url.appending(path: "warehouse.duckdb").path }
    init() async throws {
        folder = try Folder(); warehouse = folder.warehouse
        _ = try await warehouse.importRows([["a": 1, "k": "x"], ["a": 2, "k": "y"]], table: "Open")
        for table in ["hidden", "tasks", "caf\u{E9}"] { _ = try await warehouse.importRows([["secret": 42]], table: table) }
    }

    @Test(arguments: [
        ("SELECT sum(a) FROM open", [[3]]), ("FROM main.\"Open\" SELECT a ORDER BY a DESC LIMIT 1;", [[2]]), ("TABLE open LIMIT 1", [[1, "x"]]),
        ("WITH w AS (SELECT a FROM open), v AS (FROM w) SELECT max(v.a) FROM v, w", [[2]]),
        ("WITH hidden AS (SELECT 7 AS n) SELECT n FROM hidden", [[7]]),
        ("WITH RECURSIVE t(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM t WHERE n < 3) SELECT max(n) FROM t", [[3]]),
        ("SELECT a FROM open WHERE a = (SELECT max(a) FROM open) UNION ALL SELECT 5", [[2], [5]]),
        ("SELECT count(*) FROM range(3) r, unnest([1, 2]) u, (VALUES (1)) v, open JOIN open o USING (a)", [[12]]),
        ("PIVOT open ON k IN ('x', 'y') USING sum(a)", [[1, 2]]), ("SELECT value FROM (UNPIVOT open ON a) ORDER BY 1", [[1], [2]]),
        ("SELECT a::DECIMAL(9,2) / 4, 'it''s -- hidden' FROM open ORDER BY row_number() OVER (ORDER BY a) LIMIT 1", [[0.25, "it's -- hidden"]]),
    ] as [(String, [[JSONValue]])])
    func runsOverTheAllowedTables(sql: String, expected: [[JSONValue]]) async throws {
        #expect(try await warehouse.query(sql, limit: 10, onlyTables: ["Open"]).rows == expected)
    }

    @Test(arguments: [
        "SELECT * FROM hidden", "SELECT * FROM main.HIDDEN", "SELECT * FROM warehouse.main.hidden", "SELECT * FROM warehouse.hidden", "TABLE hidden",
        "SELECT * FROM read_duckdb('FILE', table_name = 'hidden')", "SELECT * FROM READ_DUCKDB('FILE', table_name = 'hidden')", "SELECT * FROM 'FILE'",
        "SELECT (SELECT max(secret) FROM hidden)", "SELECT * FROM open WHERE a IN (SELECT secret FROM hidden)", "SELECT * FROM open, LATERAL (SELECT * FROM hidden)",
        "SELECT * FROM (SELECT * FROM (FROM hidden))", "SELECT a FROM open UNION SELECT secret FROM hidden", "SELECT a FROM open ORDER BY (SELECT max(secret) FROM hidden)",
        "SELECT unnest((SELECT list(secret) FROM hidden))", "SELECT * FROM range((SELECT max(secret) FROM hidden))",
        // A WITH name does not count in its own query, before it, or outside its brackets.
        "WITH w AS (SELECT * FROM hidden) SELECT * FROM w", "WITH hidden AS (SELECT * FROM hidden) SELECT * FROM hidden",
        "WITH RECURSIVE hidden AS (SELECT * FROM hidden UNION ALL SELECT * FROM hidden) SELECT * FROM hidden",
        "WITH w AS (SELECT * FROM hidden), hidden AS (SELECT 1) SELECT * FROM w", "SELECT * FROM (WITH hidden AS (SELECT 1) SELECT * FROM hidden), hidden",
        "WITH hidden AS (SELECT 1) SELECT * FROM main.hidden", "SELECT * FROM (WITH \"FILE\" AS (SELECT 1) FROM \"FILE\"), 'FILE'",
        // Swift takes these WITH names for the hidden table's, DuckDB does not: a Kelvin sign for the k, and é written as two characters.
        "WITH \"tas\u{212A}s\" AS (SELECT 1 AS x) SELECT * FROM (UNPIVOT tasks ON secret)",
        "WITH \"cafe\u{301}\" AS (SELECT 1 AS x) SELECT * FROM (UNPIVOT \"caf\u{E9}\" ON secret)",
        "SHOW hidden", "SHOW TABLES", "SHOW ALL TABLES", "DESCRIBE hidden", "DESC hidden", "DESCRIBE SELECT * FROM hidden", "SUMMARIZE hidden", "SUMMARIZE open",
        "SELECT * FROM (DESCRIBE hidden)", "SELECT * FROM (SHOW TABLES)", "SELECT * FROM (SUMMARIZE hidden)",
        "PRAGMA table_info('hidden')", "SELECT * FROM pragma_table_info('hidden')", "SELECT * FROM pragma_storage_info('hidden')", "CALL pragma_storage_info('hidden')",
        "PRAGMA show_tables", "SELECT * FROM duckdb_tables()", "SELECT * FROM duckdb_columns()", "SELECT * FROM duckdb_databases()", "SELECT * FROM main.duckdb_tables()",
        "SELECT * FROM duckdb_tables", "SELECT * FROM sqlite_master", "SELECT * FROM information_schema.tables", "SELECT * FROM information_schema.columns", "SELECT * FROM pg_catalog.pg_class",
        "PIVOT hidden ON secret IN (42) USING count(*)", "PIVOT hidden ON secret USING count(*)", "PIVOT open ON k USING sum(a)", "SELECT * FROM (PIVOT open ON k USING sum(a))",
        "PIVOT open ON k IN (SELECT secret::VARCHAR FROM hidden) USING sum(a)", "UNPIVOT hidden ON secret",
        "SELECT * FROM query('FROM hidden')", "SELECT * FROM query_table('hidden')", "SELECT * FROM query_table('hid' || 'den')", "SELECT * FROM histogram_values('hidden', secret)",
        "SELECT * FROM json_execute_serialized_sql(json_serialize_sql('FROM hidden'))", "PRAGMA json_execute_serialized_sql('{}')",
        "EXPLAIN SELECT * FROM hidden", "EXPLAIN ANALYZE SELECT * FROM hidden", "COPY hidden TO '/tmp/hidden.csv'", "COPY (FROM hidden) TO '/tmp/hidden.csv'", "ATTACH 'FILE' AS other",
        "SELECT 1; SELECT * FROM hidden", "SELECT 1; SELECT 2", "CREATE TEMP VIEW v AS FROM hidden", "SET VARIABLE x = (SELECT max(secret) FROM hidden)", "SELECT * FROM missing", "SELEC 1", "",
    ])
    func refusesEveryOtherWay(sql: String) async throws {
        let sql = sql.replacing("FILE", with: file)
        await #expect(throws: ShellError.self) { try await warehouse.query(sql, limit: 10, onlyTables: ["Open"]) }
    }

    /// With one table in the file, its path alone would give the rows.
    @Test func refusesTheFileWithOneTable() async throws {
        for table in ["Open", "tasks", "caf\u{E9}"] { try await warehouse.dropTable(table) }
        #expect(try await warehouse.query("SELECT * FROM '\(file)'", limit: 1).rows == [[42]], "the way in is real")
        #expect(await kind { try await warehouse.query("SELECT * FROM '\(file)'", limit: 1, onlyTables: ["warehouse"]) } == .notAllowed)
    }

    @Test func refusesViews() async throws {
        let session = try Session(file: URL(filePath: file), access: .write, files: [], limits: .init(memory: "1GB", lockWait: .seconds(1)), cancellation: Cancellation())
        try session.write("CREATE VIEW v AS FROM hidden"); try session.write("CREATE VIEW sneaky AS SELECT * FROM duckdb_columns()")
        for sql in ["FROM v", "FROM sneaky", "SELECT * FROM (WITH v AS (SELECT 1) FROM v), v"] {
            #expect(throws: ShellError.self, "\(sql)") { try session.run(sql, limit: 5, onlyTables: ["Open"]) }
        }
    }

    @Test func saysWhatToChange() async throws {
        func problem(_ sql: String) async -> ShellError? {
            do { _ = try await warehouse.query(sql, limit: 1, onlyTables: ["Open"]); return nil } catch { return error as? ShellError }
        }
        let pivot = await problem("PIVOT open ON k USING sum(a)")
        #expect(pivot?.kind == .notAllowed && pivot?.recovery?.contains("PIVOT needs a fixed list of values") == true)
        #expect(await problem("SELECT * FROM hidden")?.message.contains("hidden") == true)
        let typo = await problem("SELEC 1"), column = await problem("SELECT nope FROM open")
        #expect(typo?.kind == .invalid && typo?.message.contains("SELEC") == true && column?.kind == .invalid && column?.message.contains("nope") == true)
        #expect(await problem("SELECT " + String(repeating: "(", count: 700) + "1" + String(repeating: ")", count: 700)) == nil)
    }

    /// The person's own SQL has none of these limits.
    @Test func thePersonsQueriesStayAsTheyWere() async throws {
        for sql in ["SHOW TABLES", "DESCRIBE hidden", "SUMMARIZE hidden", "PIVOT open ON k USING sum(a)", "SELECT * FROM duckdb_tables()", "SELECT * FROM query_table('hidden')", "FROM hidden"] {
            #expect(try await !warehouse.query(sql, limit: 10).rows.isEmpty, "\(sql)")
        }
    }
}

@Suite struct WritingTests {
    let folder: Folder, warehouse: DuckDBWarehouse
    init() async throws { folder = try Folder(); warehouse = folder.warehouse }

    @Test func oddNames() async throws {
        let file = try folder.write("a,A,\"say \"\"hi\"\"\",a,\"x; DROP TABLE t\"\n1,2,3,4,5\n", "odd [1]* 'file'.csv")
        let name = "my \"table\"; DROP TABLE t; -- é"
        let info = try await warehouse.importFile(file, table: name)
        #expect(info.name == name && info.rows == 1 && info.columns.count == 5 && info.columns[2].name == "say \"hi\"")
        #expect(try await warehouse.tables() == [info])
        try await warehouse.dropTable(name)
        #expect(try await warehouse.tables().isEmpty)
        #expect(await kind { try await warehouse.dropTable(name) } == .notFound)
        #expect(await kind { try await warehouse.importFile(file, table: "  ") } == .invalid)
    }

    @Test func aFailedImportKeepsTheOldTable() async throws {
        _ = try await warehouse.importRows([["a": 1]], table: "t")
        let broken = try folder.write("[{\"a\": 2}, {\"a\": ", "broken.json")
        await #expect(throws: ShellError.self) { try await warehouse.importFile(broken, table: "t") }
        #expect(await kind { try await warehouse.importFile(folder.url.appending(path: "missing.csv"), table: "t") } == .notFound)
        #expect(await kind { try await warehouse.importFile(try folder.write("x", "a.zip"), table: "t") } == .invalid)
        #expect(try await warehouse.query("SELECT * FROM t", limit: 5).rows == [[1]])
    }

    @Test func importsReplaceAndReadLateTypes() async throws {
        let csv = try folder.write("n\n" + String(repeating: "1\n", count: 30000) + "late\n", "late.csv")
        #expect(try await warehouse.importFile(csv, table: "t").rows == 30001)
        let json = try folder.write("{\"a\":1}\n{\"a\":2}\n", "lines.jsonl")
        #expect(try await warehouse.importFile(json, table: "T").rows == 2)
        #expect(try await warehouse.tables().count == 1)
    }

    /// 03/04/2026 is in April for some and in March for others. Only a row such as 26/04/2026 tells which.
    @Test func aDateThatFitsTwoOrdersStaysText() async throws {
        let csv = try folder.write("""
            id,"it's ""either"" way",day,ISO,short
            1,03/04/2026,26/04/2026,2026-04-03,25/12/26
            2,5/6/2026,05/06/2026,2026-06-05,03/01/26
            3,,,,

            """, "dates.csv")
        #expect(try await warehouse.importFile(csv, table: "t").columns.map(\.type) == ["BIGINT", "VARCHAR", "DATE", "TIMESTAMP", "VARCHAR"])
        #expect(try await warehouse.query("SELECT * EXCLUDE (id, ISO) FROM t ORDER BY id", limit: 2).rows
            == [["03/04/2026", "2026-04-26", "25/12/26"], ["5/6/2026", "2026-06-05", "03/01/26"]])

        for (rows, type, first) in [("03/04/2026\n04/26/2026\n", "DATE", "2026-03-04"), ("2026-03-04\n2026-05-06\n", "DATE", "2026-03-04"),
                                    ("26.04.2026 10:11:12\n", "TIMESTAMP", "2026-04-26T10:11:12"), ("03.04.2026 10:11:12\n05.06.2026 01:02:03\n", "VARCHAR", "03.04.2026 10:11:12")] {
            #expect(try await warehouse.importFile(try folder.write("day\n" + rows, "one.csv"), table: "t").columns.map(\.type) == [type], "\(rows)")
            #expect(try await warehouse.query("SELECT day FROM t", limit: 1).rows == [[.string(first)]], "\(rows)")
        }
    }

    @Test func rows() async throws {
        let info = try await warehouse.importRows([
            ["id": "9007199254740993", "n": 1, "at": "2026-01-02T03:04:05Z", "tags": ["x", "y"]], ["id": "2", "n": 1.5, "extra": true], [:],
        ], table: "t")
        #expect(info.rows == 3 && info.columns.map(\.name) == ["at", "id", "n", "tags", "extra"])
        #expect(try await warehouse.query("SELECT id, n, \"at\", tags, extra FROM t", limit: 5).rows.first == ["9007199254740993", 1, "2026-01-02T03:04:05Z", "[\"x\",\"y\"]", .null])
        #expect(try await warehouse.importRows([], table: "t").columns.count == 5)
        #expect(try await warehouse.query("SELECT * FROM t", limit: 5).rows.isEmpty)
        #expect(try await warehouse.importRows([], table: "new").columns.isEmpty)
        #expect(await kind { try await warehouse.importRows([["n": .number(.nan)]], table: "t") } == .invalid)
    }

    @Test(arguments: ExportFormat.allCases)
    func exportsAndReadsBack(format: ExportFormat) async throws {
        _ = try await warehouse.importRows([["a": 1, "b": "it's, \"quoted\"\nand long"], ["a": 2, "b": .null]], table: "t")
        let file = folder.url.appending(path: "out 'put'.\(format.rawValue)")
        try Data("old".utf8).write(to: file)
        try await warehouse.export("SELECT * FROM t ORDER BY a; -- done", to: file, format: format)
        #expect(try await warehouse.importFile(file, table: "back").rows == 2)
        #expect(try await warehouse.query("SELECT a, b FROM back ORDER BY a", limit: 5).rows == [[1, "it's, \"quoted\"\nand long"], [2, .null]])

        let before = try Data(contentsOf: file)
        for sql in ["SELECT nope FROM t", "SELECT 1) TO '\(folder.url.path)/leak'; --", "DROP TABLE t", "SELECT 1; SELECT 2", "SELECT * FROM read_text('/etc/hosts')"] {
            await #expect(throws: ShellError.self, "\(sql)") { try await warehouse.export(sql, to: file, format: format) }
        }
        #expect(try Data(contentsOf: file) == before)
        #expect(try await warehouse.tables().count == 2)
    }

    @Test func exportsEveryTable() async throws {
        for name in ["a/b", "a:b", "../up", "plain"] { _ = try await warehouse.importRows([["x": 1]], table: name) }
        let target = folder.url.appending(path: "Export")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try await warehouse.exportTables(to: target)
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: target.path)) == ["a-b.csv", "a-b 2.csv", "_..-up.csv", "plain.csv"])
        #expect(try String(contentsOf: target.appending(path: "plain.csv"), encoding: .utf8) == "x\n1\n")
    }

    @Test func copyReplaceDelete() async throws {
        let copy = folder.url.appending(path: "copy.duckdb")
        #expect(try await warehouse.copyFile(to: copy) == false)
        _ = try await warehouse.importRows([["a": 1]], table: "t")
        #expect(try await warehouse.copyFile(to: copy))
        _ = try await warehouse.importRows([["a": 2]], table: "t")
        let junk = try folder.write("not a database", "junk")
        await #expect(throws: ShellError.self) { try await warehouse.replaceFile(with: junk) }
        #expect(try await warehouse.query("SELECT a FROM t", limit: 1).rows == [[2]])
        try await warehouse.replaceFile(with: copy)
        #expect(try await warehouse.query("SELECT a FROM t", limit: 1).rows == [[1]])
        try await warehouse.deleteFile()
        #expect(try await warehouse.tables().isEmpty)
    }

    /// Otherwise it would stop the backup that comes before every restore and every update.
    @Test func aDamagedFileIsKeptAndCanBeReplaced() async throws {
        let good = folder.url.appending(path: "good.duckdb"), copy = folder.url.appending(path: "copy.duckdb"), files = FileManager.default
        _ = try await warehouse.importRows([["a": 1]], table: "t")
        #expect(try await warehouse.copyFile(to: good))
        for name in ["warehouse.duckdb", "warehouse.duckdb.wal"] { _ = try folder.write("damaged \(name)", name) }
        await #expect(throws: ShellError.self) { try await warehouse.tables() }

        #expect(try await warehouse.copyFile(to: copy) == false)
        #expect(!files.fileExists(atPath: copy.path))
        #expect(files.contents(atPath: copy.path + ".damaged") == Data("damaged warehouse.duckdb".utf8))
        #expect(files.contents(atPath: copy.path + ".damaged.wal") == Data("damaged warehouse.duckdb.wal".utf8))
        let target = folder.url.appending(path: "Export")
        try files.createDirectory(at: target, withIntermediateDirectories: true)
        try await warehouse.exportTables(to: target)
        #expect(files.contents(atPath: target.appending(path: "warehouse.duckdb.damaged").path) == Data("damaged warehouse.duckdb".utf8))

        try await warehouse.replaceFile(with: good)
        #expect(try await warehouse.query("SELECT a FROM t", limit: 1).rows == [[1]])
    }
}

@Suite struct SharingTests {
    let folder: Folder, warehouse: DuckDBWarehouse
    init() async throws { folder = try Folder(); warehouse = folder.warehouse }

    @Test func manyAtOnce() async throws {
        let second = folder.warehouse
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<30 {
                group.addTask {
                    let used = i.isMultiple(of: 2) ? warehouse : second
                    if i < 10 { _ = try await used.importRows([["i": .number(Double(i))]], table: "t\(i)") } else { _ = try await used.tables() }
                }
            }
            try await group.waitForAll()
        }
        #expect(try await warehouse.tables().count == 10)
    }

    @Test func cancelStopsRunningAndWaitingQueries() async throws {
        let endless = "SELECT count(*) FROM range(1000000000000) a WHERE a.range % 7 = 3"
        let running = Task { try await warehouse.query(endless, limit: 1) }
        try await Task.sleep(for: .milliseconds(300))
        let waiting = Task { try await warehouse.query(endless, limit: 1) }
        try await Task.sleep(for: .milliseconds(50))
        let clock = ContinuousClock()
        let took = await clock.measure {
            waiting.cancel()
            await #expect(throws: CancellationError.self) { try await waiting.value }
            running.cancel()
            await #expect(throws: CancellationError.self) { try await running.value }
        }
        #expect(took < .seconds(5))
        #expect(try await warehouse.query("SELECT 1", limit: 1).rows == [[1]])
    }

    /// Holds the same lock another copy of DuckDB would.
    private func lockElsewhere(_ file: URL) throws -> Process {
        let process = Process(), ready = Pipe()
        process.executableURL = URL(filePath: "/usr/bin/python3")
        process.arguments = ["-c", "import fcntl,sys,time\nf=open(sys.argv[1],'r+b')\nfcntl.lockf(f,fcntl.LOCK_EX)\nprint('locked',flush=True)\ntime.sleep(60)", file.path]
        process.standardOutput = ready
        try process.run()
        _ = ready.fileHandleForReading.availableData
        return process
    }

    @Test func waitsForAnotherProcess() async throws {
        let file = folder.url.appending(path: "warehouse.duckdb")
        _ = try await warehouse.importRows([["a": 1]], table: "t")
        let other = try lockElsewhere(file)
        defer { other.terminate() }
        let impatient = DuckDBWarehouse(file: file, lockWait: .milliseconds(200))
        #expect(await kind { try await impatient.query("SELECT 1", limit: 1) } == .unavailable)
        #expect(await kind { try await impatient.deleteFile() } == .unavailable)
        #expect(await kind { try await impatient.copyFile(to: folder.url.appending(path: "copy")) } == .unavailable)
        #expect(!FileManager.default.fileExists(atPath: folder.url.appending(path: "copy.damaged").path), "a busy file is not a damaged one")
        let patient = Task { try await warehouse.query("SELECT a FROM t", limit: 1) }
        try await Task.sleep(for: .milliseconds(200))
        other.terminate()
        #expect(try await patient.value.rows == [[1]])
    }
}
