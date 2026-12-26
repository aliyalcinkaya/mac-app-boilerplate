import Foundation
@testable import ShellIntegrations
import Testing

struct GuideTests {
    /// The example in docs/connections.md is a whole connector: it signs in, reads two pages and goes on from there.
    @Test func theExampleInTheGuideWorks() async throws {
        let guide = try String(contentsOf: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../docs/connections.md").standardizedFileURL, encoding: .utf8)
        let example = try #require(guide.firstMatch(of: /```json\n([\s\S]*?)```/)).1
        let server = try await LocalServer(me: nil) { request in
            guard request.path == "/v1/invoices" else { return .init(#"{"name":"Acme"}"#) }
            let first = (0..<100).map { #"{"id":"\#($0)","amount":10,"status":"paid","updated_at":"2026-10-09T10:00:00Z"}"# }
            let rows = request.query["page"] == "1" ? first : request.query["page"] == "2" ? [#"{"id":"last","amount":5,"status":"open","updated_at":"2026-10-10T10:00:00Z"}"#] : []
            return .init(#"{"data":[\#(rows.joined(separator: ","))]}"#)
        }
        var invoices = DeclaredConnector(try ConnectorFile.read(Data(example.utf8)))
        invoices.transport = server.transport; invoices.pace = Clock().pace
        let folder = newFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        let token = ConnectorForm.token(["api_key": "secret-key", "start_date": "2024-01-01"])
        #expect(try await invoices.verify(token: token) == "Acme")
        #expect(try await invoices.rows(token, folder: folder)["invoices"]?.count == 101)
        #expect(server.requests.contains { $0.query["updated_since"] == "2024-01-01" && $0.headers["authorization"] == "Bearer secret-key" })
        #expect(try await invoices.rows(token, folder: folder)["invoices"]?.count == 101)
        #expect(server.requests.last?.query["updated_since"]?.hasPrefix("2026-10") == true)
    }
}
