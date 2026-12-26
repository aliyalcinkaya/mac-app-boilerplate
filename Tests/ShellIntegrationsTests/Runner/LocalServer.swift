import Foundation
import Network
import Synchronization
@testable import ShellIntegrations

/// A web server on 127.0.0.1, so requests go over a real connection but never leave this Mac.
final class LocalServer: Sendable {
    struct Request: Sendable {
        var method = "", target = "", headers: [String: String] = [:], body = ""
        var path: String { String(target.prefix { $0 != "?" }) }
        var query: [String: String] { Dictionary(pairs.map { ($0.0, $0.1) }) { $1 } }
        var pairs: [(String, String)] { Self.pairs(target.contains("?") ? String(target.drop { $0 != "?" }.dropFirst()) : "") }
        var form: [String: String] { Dictionary(Self.pairs(body)) { $1 } }
        var json: Value { Value(json: Data(body.utf8)) ?? .null }
        private static func pairs(_ text: String) -> [(String, String)] {
            text.split(separator: "&").map { part in
                let sides = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map { String($0).removingPercentEncoding! }
                return (sides[0], sides.count > 1 ? sides[1] : "")
            }
        }
    }
    struct Reply: Sendable {
        var status = 200, headers: [String: String] = [:], body = ""
        init(_ body: String, status: Int = 200, headers: [String: String] = [:]) { self.body = body; self.status = status; self.headers = headers }
    }

    private let listener: NWListener, me: String?, handler: @Sendable (Request) async -> Reply, log = Mutex<[Request]>([])
    var requests: [Request] { log.withLock { $0 } }
    let port: Int

    /// `me` answers the question whose key it is, which is not among `requests`. Nil leaves it to `handler`.
    init(me: String? = #"{"id":1,"name":"Example"}"#, _ handler: @escaping @Sendable (Request) async -> Reply) async throws {
        self.me = me; self.handler = handler
        let settings = NWParameters.tcp
        settings.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: settings)
        let accept = Mutex<(@Sendable (NWConnection) -> Void)?>(nil)
        listener.newConnectionHandler = { connection in accept.withLock { $0 }?(connection) }
        self.port = try await withCheckedThrowingContinuation { done in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: listener.stateUpdateHandler = nil; done.resume(returning: Int(listener.port!.rawValue))
                case .failed(let error): listener.stateUpdateHandler = nil; done.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: .global())
        }
        self.listener = listener
        accept.withLock { $0 = { [weak self] in self?.serve($0) } }
    }

    deinit { listener.cancel() }

    /// Sends every request here, whatever host it names.
    var transport: Transport {
        let port = port, web = Transport.web
        return Transport { [self] request, limit in
            _ = self
            var local = request, parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            local.setValue(request.url!.host(), forHTTPHeaderField: "X-Host")
            parts.scheme = "http"; parts.host = "127.0.0.1"; parts.port = port
            local.url = parts.url
            return try await web.send(local, limit)
        }
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: .global())
        Task {
            defer { connection.cancel() }
            var data = Data()
            while true {
                guard let part = await Self.receive(connection) else { return }
                data.append(part)
                guard let head = data.range(of: Data("\r\n\r\n".utf8)) else { continue }
                let lines = String(decoding: data[..<head.lowerBound], as: UTF8.self).components(separatedBy: "\r\n"), first = lines[0].split(separator: " ")
                var request = Request(method: String(first[0]), target: String(first[1]))
                for line in lines.dropFirst() { let sides = line.split(separator: ":", maxSplits: 1); request.headers[sides[0].lowercased()] = sides[1].trimmingCharacters(in: .whitespaces) }
                let length = Int(request.headers["content-length"] ?? "0")!
                guard data.count - head.upperBound >= length else { continue }
                request.body = String(decoding: data[head.upperBound...], as: UTF8.self)
                let own = request.path == "/v1/me" ? me.map { Reply($0) } : nil
                if own == nil { log.withLock { [request] in $0.append(request) } }
                let reply = if let own { own } else { await handler(request) }
                var text = "HTTP/1.1 \(reply.status) Reply\r\nContent-Length: \(reply.body.utf8.count)\r\nConnection: close\r\n"
                for (name, value) in reply.headers { text += "\(name): \(value)\r\n" }
                await withCheckedContinuation { done in connection.send(content: Data((text + "\r\n" + reply.body).utf8), completion: .contentProcessed { _ in done.resume() }) }
                return
            }
        }
    }

    private static func receive(_ connection: NWConnection) async -> Data? {
        await withCheckedContinuation { done in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, _, _ in done.resume(returning: data?.isEmpty == false ? data : nil) }
        }
    }
}

/// The waits a sync asked for; time passes at once.
final class Clock: Sendable {
    private let state: Mutex<(now: Date, waits: [TimeInterval])>
    init(_ now: String = "2026-10-10T12:00:00Z") { state = Mutex((Moment.parse(now)!, [])) }
    var waits: [TimeInterval] { state.withLock { $0.waits } }
    func pass(_ seconds: TimeInterval) { state.withLock { $0.now += seconds } }
    var pace: Pace {
        Pace(now: { self.state.withLock { $0.now } }, sleep: { wait in try Task.checkCancellation(); self.state.withLock { $0.now += wait; $0.waits.append(wait) } })
    }
}

/// A connector from the parts a test cares about. `streams` and `more` are JSON.
func declared(_ server: LocalServer, _ streams: String, auth: String = #"{"type":"bearer","token":"{{ secrets.key }}"}"#, more: String = "", clock: Clock = Clock(),
              fields: String = #"[{"key":"key","kind":"secret","label":"Key"}]"#) throws -> DeclaredConnector {
    let file = """
    {"format":1,"id":"demo","name":"Demo","summary":"Reads a test server.","category":"data","status":"untested","tier":1,
     "source":{"from":"test","version":"1","licence":"Apache-2.0"},"hosts":["api.example.com","*.pages.example.com"],"fields":\(fields),"auth":\(auth),
     "http":{"base_url":"https://api.example.com/v1"},"check":{"request":{"url":"/me"}}\(more.isEmpty ? "" : "," + more),"streams":[\(streams)]}
    """
    var connector = DeclaredConnector(try ConnectorFile.read(Data(file.utf8)))
    connector.transport = server.transport; connector.pace = clock.pace
    return connector
}

/// One table named `items` with an id and, when asked for, more.
func stream(_ parts: String = "", name: String = "items", url: String = "/items", schema: String = #"{"text":["id"]}"#, keys: String = #"["id"]"#) -> String {
    #"{"name":"\#(name)","title":"\#(name)","table":"demo_\#(name)","request":{"url":"\#(url)"},"records":{"path":"data"},"schema":\#(schema),"keys":\#(keys)\#(parts.isEmpty ? "" : "," + parts)}"#
}

extension DeclaredConnector {
    /// Every table's rows. With `folder`, goes on from the last sync.
    func rows(_ token: String = "secret-key", folder: URL? = nil) async throws -> [String: [Value]] {
        let output = if let folder { try await sync(token: token, folder: folder, renew: nil) { _, _ in } } else { try await sync(token: token) { _, _ in } }
        defer { output.files.values.forEach { try? FileManager.default.removeItem(at: $0) } }
        var rows: [String: [Value]] = output.tables.mapValues { _ in [] }
        for (table, file) in output.files { rows[table] = try Data(contentsOf: file).split(separator: 10).map { Value(json: $0)! } }
        return rows
    }

    func ids(_ token: String = "secret-key", folder: URL? = nil, table: String = "demo_items") async throws -> [String] {
        try await rows(token, folder: folder)[table]!.map { $0["id"].asText }
    }
}

/// `{"data":[{"id":"1"},…]}` with more fields beside `data`.
func page(_ ids: [Int], _ more: String = "") -> LocalServer.Reply {
    .init(#"{"data":[\#(ids.map { #"{"id":"\#($0)"}"# }.joined(separator: ","))]\#(more.isEmpty ? "" : "," + more)}"#)
}

func newFolder() -> URL { FileManager.default.temporaryDirectory.appending(path: "runner-test-\(UUID().uuidString)") }
