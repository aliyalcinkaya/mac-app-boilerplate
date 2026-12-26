import Foundation
import ShellCore

/// Web requests for a connector: waits out rate limits, retries a struggling server, and turns failures into `ShellError`.
/// For requests that only read, since they may be sent more than once.
public struct ConnectorHTTP: Sendable {
    /// Longer waits end the sync; the person can start it again later.
    static let longestWait: TimeInterval = 120
    static let tries = 4

    let service: String
    let session: URLSession
    let sleep: @Sendable (TimeInterval) async throws -> Void

    /// `service` is the name used in messages, such as "GitHub".
    public init(service: String, session: URLSession? = nil) {
        self.init(service: service, session: session) { try await Task.sleep(for: .seconds($0)) }
    }

    init(service: String, session: URLSession?, sleep: @escaping @Sendable (TimeInterval) async throws -> Void) {
        self.service = service; self.session = session ?? Self.privateSession; self.sleep = sleep
    }

    /// Keeps no cookies and no cache.
    private static let privateSession = URLSession(configuration: .ephemeral)

    public func json(_ request: URLRequest) async throws -> (JSONValue, HTTPURLResponse) {
        let (data, response) = try await data(request)
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            throw ShellError(.failed, String(localized: "\(service) sent a reply that could not be read."))
        }
        return (value, response)
    }

    /// `accepting` lists error codes whose reply the caller wants to read itself.
    func data(_ request: URLRequest, accepting: Set<Int> = [], tries: Int = Self.tries) async throws -> (Data, HTTPURLResponse) {
        try await attempt(request, accepting: accepting, tries: tries) { try await session.data(for: $0, delegate: RedirectGuard()) }
    }

    /// The file is the caller's to delete.
    func download(_ request: URLRequest) async throws -> (URL, HTTPURLResponse) {
        try await attempt(request) { request in
            let (file, response) = try await session.download(for: request, delegate: RedirectGuard())
            if let code = (response as? HTTPURLResponse)?.statusCode, !(200..<300 ~= code) { try? FileManager.default.removeItem(at: file) }
            return (file, response)
        }
    }

    /// The reply's headers only; the rest is not downloaded.
    func headers(_ request: URLRequest) async throws -> HTTPURLResponse {
        try await attempt(request) { request in
            let (bytes, response) = try await session.bytes(for: request, delegate: RedirectGuard())
            bytes.task.cancel()
            return ((), response)
        }.1
    }

    private func attempt<Body>(_ request: URLRequest, accepting: Set<Int> = [], tries: Int = Self.tries,
                               _ call: (URLRequest) async throws -> (Body, URLResponse)) async throws -> (Body, HTTPURLResponse) {
        var tried = 0
        while true {
            let body: Body, reply: URLResponse
            do { (body, reply) = try await call(request) }
            catch let error as URLError where error.code == .cancelled { throw CancellationError() }
            catch { throw ShellError.wrap(error) }
            guard let response = reply as? HTTPURLResponse else {
                throw ShellError(.failed, String(localized: "\(service) sent a reply that could not be read."))
            }
            if 200..<300 ~= response.statusCode || accepting.contains(response.statusCode) { return (body, response) }
            tried += 1
            if tried < tries, let wait = retryDelay(response, tried: tried), wait <= Self.longestWait {
                try await sleep(wait)
            } else {
                throw failure(response)
            }
        }
    }

    private func isRateLimited(_ response: HTTPURLResponse) -> Bool {
        switch response.statusCode {
        case 429, 529: true
        // GitHub reports its limits as 403.
        case 403: response.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0" || response.value(forHTTPHeaderField: "retry-after") != nil
        default: false
        }
    }

    private func retryDelay(_ response: HTTPURLResponse, tried: Int) -> TimeInterval? {
        let backoff = pow(2, Double(tried - 1))
        if isRateLimited(response) {
            // A date, or a number no server means, counts as nothing said.
            func number(_ header: String, below limit: Int64) -> TimeInterval? {
                guard let text = response.value(forHTTPHeaderField: header), !text.isEmpty, text.allSatisfy({ $0.isASCII && $0.isNumber }),
                      let value = Int64(text), value < limit else { return nil }
                return TimeInterval(value)
            }
            if let seconds = number("retry-after", below: 366 * 86_400) { return max(seconds, 1) }
            if response.value(forHTTPHeaderField: "x-ratelimit-remaining") == "0",
               let reset = number("x-ratelimit-reset", below: 10_000_000_000) {
                return max(reset - Date.now.timeIntervalSince1970, 0) + 1
            }
            return backoff
        }
        return [500, 502, 503, 504].contains(response.statusCode) ? backoff : nil
    }

    private func failure(_ response: HTTPURLResponse) -> ShellError {
        if isRateLimited(response) {
            let until = Date.now.addingTimeInterval(retryDelay(response, tried: 1) ?? 1)
            let time = until.formatted(date: Calendar.current.isDateInToday(until) ? .omitted : .abbreviated, time: .shortened)
            return ShellError(.unavailable, String(localized: "\(service) is limiting requests right now."), recovery: String(localized: "Try again after \(time)."))
        }
        return switch response.statusCode {
        case 401: ShellError(.signInExpired, String(localized: "\(service) no longer accepts this sign-in."), recovery: String(localized: "Reconnect to continue."))
        case 403: ShellError(.notAllowed, String(localized: "This sign-in is not allowed to read that from \(service)."), recovery: String(localized: "Check its permissions, then reconnect."))
        case 404, 410: ShellError(.notFound, String(localized: "\(service) could not find what was asked for."))
        case 500...: ShellError(.unavailable, String(localized: "\(service) is having problems right now."), recovery: String(localized: "Try again later."))
        default: ShellError(.failed, String(localized: "\(service) refused the request (code \(response.statusCode))."))
        }
    }
}

/// Follows redirects over https only, and never hands the sign-in or what a request sends to another server.
final class RedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        Self.follow(request, from: task.originalRequest)
    }

    static func follow(_ request: URLRequest, from original: URLRequest?) -> URLRequest? {
        guard let to = request.url, let from = original?.url, to.scheme == "https" else { return nil }
        var next = request
        let isSameServer = to.host == from.host && (to.port ?? 443) == (from.port ?? 443)
        // A 307 or 308 repeats the body, which can hold a sign-in code, a refresh token or a client secret.
        guard isSameServer || ["GET", "HEAD"].contains(request.httpMethod ?? "GET") else { return nil }
        next.setValue(isSameServer ? original?.value(forHTTPHeaderField: "Authorization") : nil, forHTTPHeaderField: "Authorization")
        // A key can be in any other header.
        if !isSameServer {
            for name in (next.allHTTPHeaderFields ?? [:]).keys where !["accept", "accept-language", "user-agent"].contains(name.lowercased()) { next.setValue(nil, forHTTPHeaderField: name) }
        }
        return next
    }
}
