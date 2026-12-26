import Foundation
import ShellCore
@testable import ShellIntegrations
import Synchronization
import Testing

/// The files in the repo, so the test also works where the package has no resource bundle.
private let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../../Sources/ShellIntegrations/Resources/Connectors").standardizedFileURL
/// An invented connector, so that these tests also have something to read when the app comes without any.
private let examples = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Examples")
private let recorded = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Recorded")
private func json(_ folder: URL) -> [URL] {
    ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }
}

/// Every connector file: those the app offers and the example.
let connectorFiles = json(folder) + json(examples)
func connectorFile(_ id: String) throws -> URL { try #require(connectorFiles.first { $0.deletingPathExtension().lastPathComponent == id }) }

struct CatalogTests {
    @Test func everyFileIsWhole() throws {
        let files = connectorFiles, templates = Templates()
        #expect(!files.isEmpty)
        var ids = Set<String>(), tables = Set<String>()
        for url in files {
            let name = url.deletingPathExtension().lastPathComponent
            let data = try Data(contentsOf: url)
            let file: ConnectorFile
            do { file = try ConnectorFile.read(data) } catch { Issue.record("\(name): \(error)"); continue }
            func check(_ holds: Bool, _ what: String) { if !holds { Issue.record("\(name): \(what)") } }
            check(file.format == 1 && file.id == name && ids.insert(name).inserted, "id")
            check(!file.name.isEmpty && !file.summary.isEmpty && !file.source.licence.isEmpty, "name, summary or licence")
            check(!file.hosts.isEmpty && !file.streams.isEmpty, "hosts or tables")
            check(file.hosts.allSatisfy { $0.hasPrefix("{{") || $0.wholeMatch(of: /(\*\.)?[a-z0-9.-]+\.[a-z]+/) != nil }, "a host is not a name")
            check(FileManager.default.fileExists(atPath: recorded.appending(path: "\(name).json").path) == (file.status == .recorded), "status")
            check((file.auth.type == .oauth) == (file.oauth != nil), "sign-in")
            check(file.oauth.map { [$0.authorize, $0.token].allSatisfy { $0.scheme == "https" } } ?? true, "sign-in address")
            check(Set(file.fields.map(\.key)).count == file.fields.count && !file.fields.contains { $0.key == "tables_to_read" }, "fields")
            for stream in file.streams {
                check(tables.insert(stream.table).inserted && (stream.forEachTableIn != nil || stream.table.wholeMatch(of: /[a-z0-9_]+/) != nil), "table \(stream.table)")
                let columns = Set((stream.schema ?? [:]).values.joined())
                check(stream.schema.map { Set($0.keys).isSubset(of: ["text", "int", "number", "bool", "time", "date", "json"]) } ?? (stream.forEachTableIn != nil), "\(stream.name) has no columns")
                check(stream.schema == nil || Set(stream.keys ?? []).isSubset(of: columns), "\(stream.name) keys")
                check(stream.each?.from.map { from in file.streams.contains { $0.name == from.stream && $0.each?.from == nil } } ?? true, "\(stream.name) goes through a table that is not there")
                check(stream.request != nil || stream.parent?.embedded?.only == true, "\(stream.name) has no request")
                for request in [stream.request, stream.parent?.request, stream.lookup?.request].compactMap(\.self) {
                    check(request.budget.map { file.limits?[$0] != nil } ?? true, "\(stream.name) budget")
                }
            }
            // Every template can be read, and secrets are named only where a request is signed.
            func walk(_ value: Value, _ path: [String]) {
                switch value {
                case .string(let text):
                    let isExpression = ["when", "filter", "stop_when", "expect", "on_success"].contains(path.last ?? "")
                    if text.contains("{{") || text.contains("{%") || isExpression {
                        do { try templates.check(isExpression ? "{{ \(text) }}" : text) } catch { check(false, "\(path.joined(separator: ".")): \(error)") }
                    }
                    check(!text.hasPrefix("http:"), "an address without https")
                    if text.contains("secrets.") { check(path.first == "auth" || path.contains("headers"), "a secret in \(path.joined(separator: "."))") }
                case .array(let items): items.forEach { walk($0, path) }
                case .object(let fields): fields.forEach { walk($1, path + [$0]) }
                default: break
                }
            }
            walk(Value(json: data)!, [])
        }
    }

    /// Whatever a form calls a key is hidden as one.
    @Test func hidesEveryKeyInAForm() throws {
        let open = try connectorFiles.flatMap { url in
            let file = try ConnectorCatalog.read(url).file
            return file.fields.filter { $0.kind == .text && $0.label.contains(/(?i)\b(key|token|secret|password)\b/) }.map { "\(file.id).\($0.key)" }
        }
        #expect(open.isEmpty, "Add a key here when it is public by design")
    }

    /// Needs the package's resource bundle.
    @Test(.enabled(if: ConnectorCatalog.isFound)) func theAppOffersEveryConnector() {
        #expect(ConnectorCatalog.all.count == json(folder).count)
        for connector in ConnectorCatalog.all { #expect(!connector.symbol.isEmpty && !connector.fields.isEmpty) }
    }

    /// Runs a connector against the answers a test server gave, and compares the rows with those checked when they were recorded.
    @Test(arguments: json(recorded).map { $0.deletingPathExtension().lastPathComponent }) func readsRecordedAnswers(id: String) async throws {
        let record = Value(json: try Data(contentsOf: recorded.appending(path: "\(id).json")))!
        let left = Mutex(record["answers"].items!)
        var connector = try ConnectorCatalog.read(connectorFile(id))
        connector.pace = Clock(record["now"].text!).pace
        connector.transport = Transport { request, _ in
            let body = request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? "", target = "\(request.httpMethod!) \(request.url!.absoluteString)"
            let answer = left.withLock { left in left.firstIndex { $0["request"].text == target && ($0["body"].text ?? "") == body }.map { left.remove(at: $0) } }
            guard let answer else { throw ShellError(.failed, "not recorded: \(target) \(body)") }
            let headers = answer["headers"].fields?.compactMapValues(\.text)
            let reply = answer["reply"]
            return (Data((reply.text ?? (reply == .undefined ? "" : reply.json)).utf8), HTTPURLResponse(url: request.url!, statusCode: Int(answer["status"].number ?? 200), httpVersion: nil, headerFields: headers)!)
        }
        let token = ConnectorForm.token(record["form"].fields!.compactMapValues(\.text), accessToken: record["access_token"].text)
        #expect(try await connector.verify(token: token) == record["account"].text)
        let rows = try await connector.rows(token), expected = record["tables"].fields!
        #expect(rows.keys.sorted() == expected.keys.sorted())
        for (table, rows) in rows {
            #expect(rows.count == expected[table]?["rows"].number.map { Int($0) }, "\(table)")
            for (row, first) in zip(rows, expected[table]?["first"].items ?? []) { #expect(row == first, "\(table)") }
        }
        #expect(left.withLock { $0.isEmpty }, "answers were left over")
    }
}
