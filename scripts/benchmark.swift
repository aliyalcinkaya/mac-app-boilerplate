// Reads one table through a connector file and loads it into DuckDB, as a sync in the app does. Run it with scripts/benchmark.
import Foundation
@testable import ShellCore
@testable import ShellData
@testable import ShellIntegrations

@main enum Benchmark {
    static func main() async throws {
        let arguments = CommandLine.arguments
        guard arguments.count == 5, let port = Int(arguments[2]) else { print("usage: benchmark CONNECTOR.json PORT FOLDER START_DATE"); exit(64) }
        var connector = try ConnectorCatalog.read(URL(filePath: arguments[1]))
        // The connector's own rules stay on; only the address changes, to the pretend service on this Mac.
        connector.transport = Transport { request, limit in
            var local = request, parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            parts.scheme = "http"; parts.host = "127.0.0.1"; parts.port = port; local.url = parts.url
            return try await Transport.web.send(local, limit)
        }
        let folder = URL(filePath: arguments[3])
        let token = ConnectorForm.token(["api_key": "example", "start_date": arguments[4], "time_zone": "UTC", Settings.tables: "payments"], accessToken: nil)
        let clock = ContinuousClock(), start = clock.now
        let output = try await connector.sync(token: token, folder: folder.appending(path: "state")) { _, _ in }
        let read = clock.now
        var rows = 0
        let warehouse = DuckDBWarehouse(file: folder.appending(path: "benchmark.duckdb"))
        for (table, file) in output.files { rows += Int(try await warehouse.importFile(file, table: table).rows); try FileManager.default.removeItem(at: file) }
        let end = clock.now
        var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1e6 }
        let all = (end - start) / .seconds(1)
        print(String(format: "rows %d  reading %.2f s  loading %.2f s  all %.2f s  %.0f rows/s  processor %.2f s  memory %.0f MB", rows,
                     (read - start) / .seconds(1), (end - read) / .seconds(1), all, Double(rows) / all, seconds(usage.ru_utime) + seconds(usage.ru_stime), Double(usage.ru_maxrss) / 1_048_576))
    }
}
