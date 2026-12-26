import Foundation
import ShellCore
@testable import ShellIntegrations
import Synchronization

/// Answers a session's requests from a closure, so nothing reaches the network.
final class StubServer: Sendable {
    struct Reply { var status = 200; var headers: [String: String] = [:]; var body = Data() }
    typealias Handler = @Sendable (_ request: URLRequest, _ body: String) throws -> Reply
    private static let servers = Mutex<[String: StubServer]>([:])
    private let id = UUID().uuidString
    private let handler: Handler
    private let log = Mutex<[URLRequest]>([])
    let session: URLSession
    var requests: [URLRequest] { log.withLock { $0 } }

    init(_ handler: @escaping Handler) {
        self.handler = handler
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Stub.self]
        configuration.httpAdditionalHeaders = ["X-Stub": id]
        session = URLSession(configuration: configuration)
        Self.servers.withLock { $0[id] = self }
    }

    func http(_ service: String = "Test", waits: Waits = Waits()) -> ConnectorHTTP { ConnectorHTTP(service: service, session: session) { waits.add($0) } }

    final class Waits: Sendable {
        private let all = Mutex<[TimeInterval]>([])
        var values: [TimeInterval] { all.withLock { $0 } }
        func add(_ wait: TimeInterval) { all.withLock { $0.append(wait) } }
    }

    private final class Stub: URLProtocol, @unchecked Sendable {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            guard let id = request.value(forHTTPHeaderField: "X-Stub"), let server = StubServer.servers.withLock({ $0[id] }) else {
                client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return
            }
            server.log.withLock { $0.append(request) }
            var body = Data()
            if let stream = request.httpBodyStream {
                stream.open(); defer { stream.close() }
                var buffer = [UInt8](repeating: 0, count: 4096)
                while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { body += buffer[..<count] }
            }
            do {
                let reply = try server.handler(request, String(decoding: body, as: UTF8.self))
                let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: reply.body)
                client?.urlProtocolDidFinishLoading(self)
            } catch { client?.urlProtocol(self, didFailWithError: error) }
        }
    }
}

extension StubServer.Reply {
    static func json(_ value: JSONValue, status: Int = 200, _ headers: [String: String] = [:]) -> Self {
        .init(status: status, headers: headers.merging(["Content-Type": "application/json"]) { a, _ in a }, body: Data(value.canonicalText.utf8))
    }
}

final class FakeSecrets: SecretStore {
    private let all = Mutex<[String: String]>([:])
    var keys: Set<String> { all.withLock { Set($0.keys) } }
    func set(_ secret: String, for key: String) throws { all.withLock { $0[key] = secret } }
    func secret(for key: String) throws -> String? { all.withLock { $0[key] } }
    func delete(_ key: String) throws { _ = all.withLock { $0.removeValue(forKey: key) } }
    func deleteAll() throws { all.withLock { $0 = [:] } }
    func reveal(_ key: String, reason: String) async throws -> String? { try secret(for: key) }
}

final class FakeWarehouse: Warehouse {
    private let all = Mutex<[String: Int]>([:])
    var names: Set<String> { all.withLock { Set($0.keys) } }
    func rows(_ table: String) -> Int? { all.withLock { $0[table] } }
    func tables() async throws -> [TableInfo] { all.withLock { $0.map { TableInfo(name: $0.key, rows: Int64($0.value), columns: []) } } }
    func importRows(_ rows: [[String: JSONValue]], table: String) async throws -> TableInfo {
        // As the real one does with a number that JSON can't hold.
        guard rows.allSatisfy({ $0.values.allSatisfy { $0.numberValue?.isFinite ?? true } }) else { throw ShellError(.invalid, "A row could not be saved.") }
        all.withLock { $0[table] = rows.count }
        return TableInfo(name: table, rows: Int64(rows.count), columns: [])
    }
    func importFile(_ url: URL, table: String) async throws -> TableInfo {
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n").count
        all.withLock { $0[table] = lines }
        return TableInfo(name: table, rows: Int64(lines), columns: [])
    }
    func query(_ sql: String, limit: Int) async throws -> QueryResult { throw ShellError(.unavailable, "unused") }
    func tablesRead(by sql: String) async throws -> Set<String> { throw ShellError(.unavailable, "unused") }
    func export(_ sql: String, to url: URL, format: ExportFormat) async throws {}
    func dropTable(_ name: String) async throws { _ = all.withLock { $0.removeValue(forKey: name) } }
}

/// A connector with an OAuth sign-in whose sync does what a test says.
struct FakeConnector: Connector {
    let id = "fake", name = "Fake", summary = "", symbol = "circle"
    var redirect = OAuthRedirect.appScheme
    var auth: ConnectorAuth {
        .oauth(OAuthProvider(authorizeURL: URL(string: "https://fake.example/authorize?access_type=offline")!, tokenURL: URL(string: "https://fake.example/token")!,
                             scopes: ["read", "a+b"], needsClientSecret: false, redirect: redirect))
    }
    var onSync: @Sendable (String) async throws -> [String: [[String: JSONValue]]] = { _ in ["fake_items": [["a": 1]]] }
    var files: [String: URL] = [:]
    func verify(token: String) async throws -> String {
        if token == "bad" { throw ShellError(.signInExpired, "no") }
        return "account-\(token)"
    }
    func sync(token: String, progress: @escaping @Sendable (Double?, String) -> Void) async throws -> SyncOutput {
        progress(0.5, "Half"); return SyncOutput(tables: try await onSync(token), files: files)
    }
}
