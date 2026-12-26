import Foundation
import ShellCore
import Synchronization

/// How much one sync may do before it stops, so a mistake in a file or at a service can't run forever.
public struct SyncLimits: Sendable {
    /// Pages of one list.
    public var pages = 20_000
    /// Rows in one sync, all tables together.
    public var rows = 10_000_000
    public var duration: Duration = .seconds(6 * 3600)
    /// Bytes in one reply.
    public var replyBytes = 64 * 1024 * 1024
    /// The longest the runner waits because a service asks it to.
    public var wait: TimeInterval = 120
    public init() {}
}

/// The hosts a connector may talk to.
struct Hosts: Sendable {
    let patterns: [String]

    /// Only https, and only a declared host. `*.example.com` allows any name before `.example.com`.
    func allow(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user() == nil, url.password() == nil, let host = url.host()?.lowercased(), !host.isEmpty else { return false }
        return patterns.contains { $0.hasPrefix("*.") ? host.hasSuffix($0.dropFirst(1)) && host.count > $0.count - 1 : host == $0 }
    }

    /// Whether the file names this very server, not only a pattern that fits it.
    func names(_ url: URL) -> Bool { url.port ?? 443 == 443 && patterns.contains(url.host()?.lowercased() ?? "") }

    /// The host of an address a person typed, with or without `https://`.
    static func host(ofTyped text: String) -> String? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let host = URL(string: text.contains("://") ? text : "https://\(text)")?.host()?.lowercased(), !host.isEmpty else { return nil }
        return host
    }
}

/// Takes secrets out of any text that may be shown or kept.
struct Redactor: Sendable {
    private let hidden: [String]
    init(_ secrets: [String]) {
        hidden = Set(secrets.filter { $0.count >= 4 }.flatMap { [$0, $0.trimmingCharacters(in: ["="]), $0.percentEncoded(), Data($0.utf8).base64EncodedString().trimmingCharacters(in: ["="])] }).sorted { $0.count > $1.count }
    }
    func clean(_ text: String) -> String { hidden.reduce(text) { $0.replacingOccurrences(of: $1, with: "•••") } }
}

/// Sends one request and gives back the whole reply. Tests put a server on this Mac behind it.
struct Transport: Sendable {
    /// The second value is the most bytes to take.
    var send: @Sendable (URLRequest, Int) async throws -> (Data, HTTPURLResponse)

    static let web = Transport { try await Download.run($0, limit: $1, session: privateSession) }

    /// Keeps no cookies and no cache.
    static let privateSession: URLSession = {
        let settings = URLSessionConfiguration.ephemeral
        settings.httpCookieAcceptPolicy = .never; settings.httpShouldSetCookies = false; settings.urlCache = nil
        return URLSession(configuration: settings)
    }()
}

struct ReplyTooBig: Error {}

/// Collects a reply up to a limit. Redirects are not followed here: the gateway checks each one first.
final class Download: NSObject, URLSessionDataDelegate {
    private struct State { var data = Data(), response: HTTPURLResponse?, isTooBig = false, done: CheckedContinuation<(Data, HTTPURLResponse), any Error>? }
    private let state = Mutex(State()), limit: Int
    private init(limit: Int) { self.limit = limit }

    static func run(_ request: URLRequest, limit: Int, session: URLSession) async throws -> (Data, HTTPURLResponse) {
        let download = Download(limit: limit), task = session.dataTask(with: request)
        task.delegate = download
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                download.state.withLock { $0.done = done }
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse) async -> URLSession.ResponseDisposition {
        let isTooBig = response.expectedContentLength > Int64(limit)
        state.withLock { $0.response = response as? HTTPURLResponse; $0.isTooBig = isTooBig }
        return isTooBig ? .cancel : .allow
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let stop = state.withLock { state in
            if state.data.count + data.count > limit { state.isTooBig = true } else { state.data.append(data) }
            return state.isTooBig
        }
        if stop { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let state = state.withLock { state in defer { state.done = nil }; return state }
        let result: Result<(Data, HTTPURLResponse), any Error> =
            if state.isTooBig { .failure(ReplyTooBig()) }
            else if let error { .failure((error as? URLError)?.code == .cancelled ? CancellationError() : error) }
            else if let response = state.response { .success((state.data, response)) }
            else { .failure(URLError(.badServerResponse)) }
        state.done?.resume(with: result)
    }
}

/// The clock a sync runs by. Tests use one that does not wait.
struct Pace: Sendable {
    var now: @Sendable () -> Date = { .now }
    var sleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }
}

/// A refusal, with the code a split rule may look for.
struct Refusal: Error { let status: Int, category: String, error: ShellError }

/// All of one connection's web traffic: signs requests, keeps to the declared hosts and rate limits, waits and tries again, and explains refusals.
actor Gateway {
    private static let tries = 5, redirects = 5

    private let file: ConnectorFile, settings: Settings, templates: Templates, transport: Transport, pace: Pace, limits: SyncLimits, renew: RenewToken?
    private let hosts: Hosts, base: String, names: [String: Value], started: Date
    private var redactor: Redactor
    private var sent: [String: [Date]] = [:]
    private var access: (token: String, expires: Date)?
    private var refreshToken: String?
    /// Header values and keys as they were sent, such as a Basic sign-in's name and password together.
    private var signed = Set<String>()

    init(_ file: ConnectorFile, _ settings: Settings, names: [String: Value], templates: Templates, transport: Transport, pace: Pace, limits: SyncLimits, renew: RenewToken?) throws {
        self.file = file; self.settings = settings; self.names = names; self.templates = templates; self.transport = transport; self.pace = pace; self.limits = limits; self.renew = renew
        started = pace.now()
        redactor = Redactor(settings.hidden)
        do {
            hosts = Hosts(patterns: try file.hosts.map { try templates.render($0, names).lowercased() })
            base = try templates.render(file.http.baseUrl, names)
        } catch { throw ShellError(.invalid, String(localized: "The address for \(file.name) is not valid."), recovery: String(localized: "Check it, then try again.")) }
    }

    func clean(_ text: String) -> String { redactor.clean(text) }

    /// Stops a sync that has run for too long.
    func checkTime() throws {
        try Task.checkCancellation()
        guard pace.now().timeIntervalSince(started) < Double(limits.duration.components.seconds) else {
            throw ShellError(.unavailable, String(localized: "Reading \(file.name) takes too long, so it stopped."), recovery: String(localized: "Choose fewer tables or a later start date."))
        }
    }

    // MARK: Building

    struct Page: Sendable {
        /// The provider's own address for the next page, used as it is.
        var address: String?
        var params: [(String, String)] = [], form: [(String, String)] = [], json: [(String, Value)] = []
    }

    /// Where a request goes, before its parameters.
    func address(_ request: ConnectorFile.Request, _ names: [String: Value]) throws -> URL {
        let text = try templates.address(request.url, names)
        let whole = text.hasPrefix("https://") || text.hasPrefix("http://") ? text
            : base.trimmingSuffix("/") + (text.isEmpty || text.hasPrefix("/") || text.hasPrefix("?") ? text : "/" + text)
        return try allowed(whole)
    }

    private func allowed(_ text: String) throws -> URL {
        guard let url = URL(string: text), hosts.allow(url), !url.path(percentEncoded: false).split(whereSeparator: { "/\\".contains($0) }).contains("..") else {
            throw notAllowed
        }
        return url
    }

    private var notAllowed: ShellError { ShellError(.notAllowed, String(localized: "\(file.name) sent this app to an address it may not use, so it stopped.")) }

    private func headersHoldSecrets(_ request: ConnectorFile.Request) -> Bool {
        [file.http.headers, request.headers].contains { $0?.values.contains { $0.contains("secrets.") } == true }
    }

    /// Hides `values` from errors too, once they have been sent.
    private func hide(_ values: [String]) {
        let new = Set(values).subtracting(signed)
        guard !new.isEmpty else { return }
        signed.formUnion(new)
        redactor = Redactor(settings.hidden + [access?.token, refreshToken].compactMap(\.self) + signed)
    }

    private func build(_ request: ConnectorFile.Request, _ names: [String: Value], _ page: Page) async throws -> URLRequest {
        let home = try address(request, names)
        var url = try page.address.map(allowed) ?? home
        // Another server is never sent the sign-in, so asking it is no use: with `*.` in a host it may be anyone's.
        guard file.auth.type == .none && !headersHoldSecrets(request) || url.isSameServer(as: home) || hosts.names(url) else { throw notAllowed }
        var query: [(String, String)] = []
        if page.address == nil {
            let replaced = Set(page.params.map(\.0))
            for (name, param) in (request.params ?? [:]).sorted(by: { $0.key < $1.key }) where !replaced.contains(name) {
                for text in param.texts { query.append((name, try templates.render(text, names))) }
            }
            query += page.params
        }
        let secret = names.merging(["secrets": .object(settings.secrets)]) { $1 }
        var headers = ["Accept": "application/json", "User-Agent": Self.agent]
        for (name, text) in (file.http.headers ?? [:]).merging(request.headers ?? [:], uniquingKeysWith: { $1 }) {
            headers[name] = try templates.render(text, secret)
            if text.contains("secrets.") { hide([headers[name]!]) }
        }
        switch file.auth.type {
        case .none: break
        case .bearer: headers["Authorization"] = "Bearer " + (try templates.render(file.auth.token ?? "", secret))
        case .basic: headers["Authorization"] = Self.basic(try templates.render(file.auth.username ?? "", secret), try templates.render(file.auth.password ?? "", secret))
        case .apiKey:
            let value = try templates.render(file.auth.value ?? "", secret), name = file.auth.name ?? "Authorization"
            hide([value])
            if file.auth.in == "query" { query.removeAll { $0.0 == name }; query.append((name, value)); url = url.without(query: name) } else { headers[name] = value }
        case .oauth: headers["Authorization"] = "Bearer " + (access?.token ?? settings.accessToken ?? "")
        case .clientCredentials, .refreshToken, .tokenLogin:
            let token = try await freshToken(secret)
            if let name = file.auth.header { headers[name] = token } else { headers["Authorization"] = "Bearer " + token }
        }
        if let sent = headers["Authorization"], file.auth.type != .none { hide([sent, String(sent.drop { $0 != " " }.dropFirst())]) }
        query.removeAll { $0.1.isEmpty }
        if !query.isEmpty { url = url.adding(query) }
        var made = URLRequest(url: url, timeoutInterval: file.http.timeoutSeconds ?? 60)
        made.httpMethod = request.method ?? "GET"
        for (name, value) in headers where !value.isEmpty {
            guard !value.contains(where: \.isNewline) else { throw ShellError(.invalid, String(localized: "A key for \(file.name) has a line break in it."), recovery: String(localized: "Paste it again.")) }
            made.setValue(value, forHTTPHeaderField: name)
        }
        if request.form != nil || !page.form.isEmpty {
            let replaced = Set(page.form.map(\.0))
            let fields = try (request.form ?? [:]).filter { !replaced.contains($0.key) }.sorted { $0.key < $1.key }.map { ($0.key, try templates.render($0.value, names)) } + page.form
            made.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            made.httpBody = Data(Self.encoded(fields.filter { !$0.1.isEmpty }).utf8)
        } else if request.json != nil || !page.json.isEmpty {
            var body = try request.json.flatMap { try templates.json($0, names) } ?? .object([:])
            for (path, value) in page.json { body.set(value, at: path.split(separator: ".").map(String.init)[...]) }
            made.setValue("application/json", forHTTPHeaderField: "Content-Type")
            made.httpBody = Data(body.json.utf8)
        }
        return made
    }

    private static let agent = "\(appName)/\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0")"
    static let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "App"

    private static func basic(_ name: String, _ password: String) -> String { "Basic " + Data("\(name):\(password)".utf8).base64EncodedString() }

    /// Unlike `URLQueryItem`, leaves nothing for a server to read another way.
    static func encoded(_ fields: [(String, String)]) -> String { fields.map { "\($0.percentEncoded())=\($1.percentEncoded())" }.joined(separator: "&") }

    // MARK: Sending

    struct Reply: Sendable { let body: Value, headers: Value; var path = "" }

    /// Sends a request that only reads. `failing` lists codes the caller handles itself, so they are not tried again.
    func read(_ request: ConnectorFile.Request, _ names: [String: Value], page: Page = Page(), failing: Set<Int> = []) async throws -> Reply? {
        let mayRepeat = request.method ?? "GET" == "GET" || request.idempotent == true
        var tried = 0, renewed = false
        while true {
            try checkTime()
            let made = try await build(request, names, page)
            try await waitForTurn(request.budget)
            let refusal: Refusal, wait: TimeInterval?
            do {
                let (data, response) = try await follow(made)
                let headers = Self.headers(response)
                let body = Value(json: data)
                let isRefused = !(200..<300 ~= response.statusCode)
                if !isRefused, try !succeededButRefused(response, body, headers) {
                    if let body { return Reply(body: body, headers: headers, path: made.url?.path() ?? "") }
                    guard data.allSatisfy({ [9, 10, 13, 32].contains($0) }) else { throw ShellError(.failed, String(localized: "\(file.name) sent a reply that could not be read.")) }
                    return Reply(body: .null, headers: headers)
                }
                (refusal, wait) = try explain(response, body ?? .null, data, headers, path: made.url?.path() ?? "", names)
                if refusal.category == "empty" { return nil }
            } catch let error as URLError {
                refusal = Refusal(status: 0, category: error.code == .timedOut ? "timeout" : "offline", error: error.code == .timedOut
                    ? ShellError(.unavailable, String(localized: "\(file.name) took too long to answer."), recovery: String(localized: "Try again later.")) : ShellError.wrap(error))
                wait = nil
            } catch is ReplyTooBig {
                throw ShellError(.failed, String(localized: "\(file.name) sent more in one reply than this app takes."), recovery: String(localized: "Choose a later start date or fewer tables."))
            }
            if refusal.category == "auth", access != nil || renew != nil, !renewed {
                access = if let renew { (try await renew(), .distantFuture) } else { nil }
                renewed = true; continue
            }
            tried += 1
            guard mayRepeat, tried < Self.tries, !failing.contains(refusal.status),
                  ["rate_limit", "server", "timeout", "transient", "capacity", "offline"].contains(refusal.category) else { throw refusal }
            let pause = wait ?? pow(2, Double(tried - 1))
            guard pause <= max(limits.wait, file.errors?.maxWaitSeconds ?? 0) else {
                let until = shown(after: pause)
                throw Refusal(status: refusal.status, category: refusal.category,
                              error: ShellError(.unavailable, String(localized: "\(file.name) is limiting requests right now."), recovery: String(localized: "Try again after \(until).")))
            }
            try await pace.sleep(pause)
        }
    }

    /// Follows redirects within the declared hosts. Another host never gets the sign-in.
    private func follow(_ first: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var request = first
        for _ in 0...Self.redirects {
            let (data, response) = try await transport.send(request, limits.replyBytes)
            guard [301, 302, 303, 307, 308].contains(response.statusCode), let location = response.value(forHTTPHeaderField: "Location") else { return (data, response) }
            guard request.httpMethod == "GET", let from = request.url, let to = URL(string: location, relativeTo: from)?.absoluteURL else { break }
            let target = try allowed(to.absoluteString)
            var next = target.isSameServer(as: from) ? request : URLRequest(url: target, timeoutInterval: request.timeoutInterval)
            next.url = target
            if next.allHTTPHeaderFields?["Accept"] == nil { next.setValue("application/json", forHTTPHeaderField: "Accept"); next.setValue(Self.agent, forHTTPHeaderField: "User-Agent") }
            request = next
        }
        throw ShellError(.failed, String(localized: "\(file.name) keeps sending this app to another address."))
    }

    private static func headers(_ response: HTTPURLResponse) -> Value {
        var fields: [String: Value] = [:]
        for case let (name as String, text as String) in response.allHeaderFields {
            let starts = text.first { !$0.isWhitespace }
            fields[name.lowercased()] = (starts == "{" || starts == "[" ? Value(json: Data(text.utf8)) : nil) ?? .string(text)
        }
        return .object(fields)
    }

    // MARK: Rate limits

    private func waitForTurn(_ budget: String?) async throws {
        guard let budget, let rules = file.limits?[budget]?.rules else { return }
        // Requests go one after another, so a rule for how many may run at once always holds.
        for rule in rules {
            guard let most = rule.requests, let span = ["second": 1.0, "minute": 60, "hour": 3600, "day": 86_400][rule.per ?? "second"] else { continue }
            let now = pace.now(), key = "\(budget)/\(most)/\(span)"
            var recent = (sent[key] ?? []).filter { now.timeIntervalSince($0) < span }
            if recent.count >= most {
                let pause = span - now.timeIntervalSince(recent[recent.count - most])
                guard pause <= max(limits.wait, 60) else {
                    let until = shown(after: pause)
                    throw ShellError(.unavailable, String(localized: "\(file.name) allows no more requests for now."), recovery: String(localized: "Try again after \(until)."))
                }
                try await pace.sleep(pause)
            }
            recent.append(pace.now())
            sent[key] = recent
        }
    }

    /// A time today, or a day and time.
    private func shown(after pause: TimeInterval) -> String {
        let now = pace.now(), until = now.addingTimeInterval(pause)
        return until.formatted(date: Calendar.current.isDate(until, inSameDayAs: now) ? .omitted : .abbreviated, time: .shortened)
    }

    // MARK: Refusals

    /// Whether the file knows a reply that came with a success code as one that says there is nothing.
    func meansNothing(_ reply: Reply, _ names: [String: Value]) -> Bool {
        let context = names.merging(["status": .int(200), "error": .string(said(reply.body)), "display_name": .string(file.name), "response": reply.body, "headers": reply.headers, "path": .string(reply.path)]) { $1 }
        return file.errors?.rules?.contains { rule in
            rule.category == "empty" && rule.status?.contains(200) != false && rule.when.map { (try? templates.test($0, context)) ?? false } ?? false
        } ?? false
    }

    /// What a reply says went wrong.
    private func said(_ body: Value) -> String {
        var said = file.errors?.messagePath.map(body.at) ?? .undefined
        if said.isMissing { said = ["message", "error.message", "error_description", "error", "errors.0.message", "errors.0.detail", "detail", "title"].lazy.map(body.at).first { $0.text != nil } ?? .undefined }
        return shortened(said.isMissing ? "" : said.asText)
    }

    private func succeededButRefused(_ response: HTTPURLResponse, _ body: Value?, _ headers: Value) throws -> Bool {
        guard let rule = file.errors?.onSuccess else { return false }
        return (try? templates.test(rule, names.merging(["status": .int(Int64(response.statusCode)), "headers": headers, "response": body ?? .null]) { $1 })) ?? false
    }

    private func explain(_ response: HTTPURLResponse, _ body: Value, _ data: Data, _ headers: Value, path: String, _ names: [String: Value]) throws -> (Refusal, TimeInterval?) {
        let status = response.statusCode, error = said(body)
        let context = names.merging(["status": .int(Int64(status)), "error": .string(error), "display_name": .string(file.name), "response": body, "headers": headers, "path": .string(path)]) { $1 }
        let rule = file.errors?.rules?.first { rule in
            rule.status.map { $0.contains(status) } ?? true && rule.when.map { (try? templates.test($0, context)) ?? false } ?? true
        }
        let category = rule?.category ?? Self.category(status)
        var message = try (rule?.message ?? (rule == nil ? file.errors?.defaultMessage : nil)).map { try templates.render(translated($0), context) }.map(shortened)
        if message?.isEmpty == true { message = nil }
        let detail = error.isEmpty ? "" : " " + String(localized: "It says: \(error)")
        let shown: ShellError = switch category {
        case "auth", "credential": ShellError(.signInExpired, message ?? String(localized: "\(file.name) does not accept this sign-in.") + detail, recovery: String(localized: "Check it, then connect again."))
        case "permission": ShellError(.notAllowed, message ?? String(localized: "This sign-in may not read that from \(file.name).") + detail, recovery: String(localized: "Allow it at \(file.name), or turn that table off."))
        case "not_found": ShellError(.notFound, message ?? String(localized: "\(file.name) could not find what was asked for.") + detail, recovery: String(localized: "Check the answers in the setup form."))
        case "config": ShellError(.invalid, message ?? String(localized: "\(file.name) does not accept these settings.") + detail, recovery: String(localized: "Check the answers in the setup form."))
        case "rate_limit": ShellError(.unavailable, message ?? String(localized: "\(file.name) is limiting requests right now."), recovery: String(localized: "Try again later."))
        case "server", "timeout", "transient", "capacity": ShellError(.unavailable, message ?? String(localized: "\(file.name) is having problems right now."), recovery: String(localized: "Try again later."))
        default: ShellError(.failed, message ?? String(localized: "\(file.name) refused the request (code \(status)).") + detail)
        }
        var wait = try rule?.waitSeconds.map { try templates.render($0, context) }.flatMap(TimeInterval.init).flatMap { $0.isFinite ? $0 : nil }
        if wait == nil, let after = response.value(forHTTPHeaderField: "Retry-After") {
            // Whole seconds or a date; anything else says nothing.
            wait = after.allSatisfy { $0.isASCII && $0.isNumber } ? Int64(after).map(TimeInterval.init) : Self.httpDate(after).map { max($0.timeIntervalSince(pace.now()), 0) + 1 }
        }
        if let asked = wait, Moment.sane(pace.now().addingTimeInterval(asked)) == nil { wait = nil }
        return (Refusal(status: status, category: category, error: shown), wait.map { max($0, 0) })
    }

    private static func category(_ status: Int) -> String {
        switch status {
        case 401: "auth"
        case 403: "permission"
        case 404, 410: "not_found"
        case 408: "timeout"
        case 429, 529: "rate_limit"
        case 500...: "server"
        default: "validation"
        }
    }

    private func shortened(_ text: String) -> String {
        let clean = redactor.clean(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return clean.count > 300 ? clean.prefix(300) + "…" : clean
    }

    private static func httpDate(_ text: String) -> Date? {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX"); format.timeZone = Moment.utc; format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        return format.date(from: text)
    }

    // MARK: Tokens

    /// A token for this sync only, kept in memory and renewed five minutes before it ends.
    private func freshToken(_ secret: [String: Value]) async throws -> String {
        if let access, access.expires.timeIntervalSince(pace.now()) > 300 { return access.token }
        let auth = file.auth
        func text(_ template: String?) throws -> String { try template.map { try templates.render($0, secret) } ?? "" }
        var request: URLRequest
        if auth.type == .tokenLogin {
            request = URLRequest(url: try allowed(try text(auth.loginUrl)))
            let body = try (auth.body ?? [:]).mapValues { try text($0) }
            request.setValue(auth.bodyFormat == "json" ? "application/json" : "application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data((auth.bodyFormat == "json" ? Value.object(body.mapValues(Value.string)).json : Self.encoded(body.sorted { $0.key < $1.key })).utf8)
        } else {
            request = URLRequest(url: try allowed(try text(auth.tokenUrl)))
            var fields = [("grant_type", auth.type == .refreshToken ? "refresh_token" : "client_credentials")]
            if auth.type == .refreshToken { fields.append(("refresh_token", try refreshToken ?? text(auth.refreshToken))) }
            if let scope = auth.scope { fields.append(("scope", try text(scope))) }
            let id = try text(auth.clientId), key = try text(auth.clientSecret)
            if auth.clientAuth == "basic" {
                let sent = Self.basic(id, key)
                hide([sent, String(sent.dropFirst(6))])
                request.setValue(sent, forHTTPHeaderField: "Authorization")
            } else { fields += [("client_id", id), ("client_secret", key)] }
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = Data(Self.encoded(fields.filter { !$0.1.isEmpty }).utf8)
        }
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(Self.agent, forHTTPHeaderField: "User-Agent")
        var tried = 0
        while true {
            let data: Data, response: HTTPURLResponse
            do { (data, response) = try await transport.send(request, 1024 * 1024) }
            catch let error as URLError { throw ShellError.wrap(error) }
            let body = Value(json: data) ?? .null
            let token = body.at(auth.tokenPath ?? auth.tokenField ?? "access_token")
            if 200..<300 ~= response.statusCode, let token = token.text, !token.isEmpty {
                let lifetime = body["expires_in"].number ?? 3600
                refreshToken = body["refresh_token"].text ?? refreshToken
                access = (token, pace.now().addingTimeInterval(max(lifetime, 360)))
                hide([token, refreshToken].compactMap(\.self))
                return token
            }
            tried += 1
            guard response.statusCode == 429 || response.statusCode >= 500 else {
                throw ShellError(.signInExpired, String(localized: "\(file.name) does not accept this sign-in."), recovery: String(localized: "Check it, then connect again."))
            }
            guard tried < Self.tries else {
                throw ShellError(.unavailable, String(localized: "\(file.name) is having problems right now."), recovery: String(localized: "Try again later."))
            }
            try await pace.sleep(pow(2, Double(tried - 1)))
        }
    }
}

extension Value {
    /// Puts `value` at a path, making the objects on the way.
    mutating func set(_ value: Value, at path: ArraySlice<String>) {
        guard let key = path.first else { self = value; return }
        var fields = self.fields ?? [:]
        var inner = fields[key] ?? .object([:])
        inner.set(value, at: path.dropFirst())
        fields[key] = inner
        self = .object(fields)
    }
}

private extension String {
    func trimmingSuffix(_ suffix: String) -> String { hasSuffix(suffix) ? String(dropLast(suffix.count)) : self }
}

private extension URL {
    func isSameServer(as other: URL) -> Bool { host()?.lowercased() == other.host()?.lowercased() && port ?? 443 == other.port ?? 443 }

    func adding(_ query: [(String, String)]) -> URL {
        var parts = URLComponents(url: self, resolvingAgainstBaseURL: false)!
        parts.percentEncodedQuery = [parts.percentEncodedQuery, Gateway.encoded(query)].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: "&")
        return parts.url!
    }

    func without(query name: String) -> URL {
        guard var parts = URLComponents(url: self, resolvingAgainstBaseURL: false), let items = parts.percentEncodedQueryItems else { return self }
        let kept = items.filter { $0.name.removingPercentEncoding != name }
        parts.percentEncodedQueryItems = kept.isEmpty ? nil : kept
        return parts.url ?? self
    }
}
