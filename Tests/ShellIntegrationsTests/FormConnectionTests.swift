import Foundation
import ShellCore
@testable import ShellIntegrations
import ShellTesting
import Synchronization
import Testing

/// A connector with a form that keeps its place in a folder.
private struct PlaceConnector: FormConnector, ResumableConnector {
    let id = "place", name = "Place", summary = "", symbol = "circle", helpURL: URL? = nil
    var signsIn = false, usesBasicClient = false
    var onSync: @Sendable (String, URL) async throws -> Void = { _, folder in
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("1".utf8).write(to: folder.appending(path: "place"))
    }
    var auth: ConnectorAuth {
        signsIn ? .oauth(OAuthProvider(authorizeURL: URL(string: "https://place.example/authorize?prompt=consent")!, tokenURL: URL(string: "https://place.example/token")!,
                                       scopes: [], needsClientSecret: true, usesBasicClient: usesBasicClient)) : .token(label: "Key", help: "", helpURL: nil)
    }
    var fields: [ConnectorField] { [ConnectorField(key: "shop", label: "Shop"), ConnectorField(key: "key", label: "Key", kind: .secret, isRequired: false)] }
    func check(_ answers: [String: String]) throws { if answers["shop", default: ""].isEmpty { throw ShellError(.invalid, "Fill in Shop.") } }
    func verify(token: String) async throws -> String {
        let form = try #require(ConnectorForm.read(token))
        if form.answers["shop"] == "refused" { throw ShellError(.notAllowed, "no") }
        return form.answers["shop"] ?? ""
    }
    func sync(token: String, progress: @escaping @Sendable (Double?, String) -> Void) async throws -> SyncOutput { throw ShellError(.failed, "without its folder") }
    func sync(token: String, folder: URL, renew: RenewToken?, progress: @escaping @Sendable (Double?, String) -> Void) async throws -> SyncOutput {
        try await onSync(token, folder)
        return SyncOutput(tables: ["place": [["a": 1]]])
    }
}

private final class Bench: Sendable {
    let store = InMemoryStore(), secrets = FakeSecrets(), manager: ConnectionManager
    let syncs = FileManager.default.temporaryDirectory.appending(path: "syncs-\(UUID().uuidString)")
    init(_ connector: any Connector, session: URLSession? = nil, browser: @escaping SignInBrowser = { _, _ in throw CancellationError() }) {
        manager = ConnectionManager(identity: AppIdentity(name: "Starter", bundleID: "com.example.starter", urlScheme: "starter", version: "1", build: "1"), store: store, secrets: secrets,
                                    warehouse: FakeWarehouse(), connectors: [connector], syncs: syncs, runJob: { _, _, _, work in _ = try? await work { _, _ in } }, urlSession: session, browser: browser)
    }
    deinit { try? FileManager.default.removeItem(at: syncs) }
    func hasPlace(_ connection: Connection) -> Bool { FileManager.default.fileExists(atPath: syncs.appending(path: connection.id).path) }
    func saved(_ connection: Connection) throws -> Credential {
        try JSONDecoder().decode(Credential.self, from: Data(#require(try secrets.secret(for: SecretKey.connection(connection.id))).utf8))
    }
}

/// The browser agrees at once.
private let agrees: SignInBrowser = { url, _ in
    let state = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "state" }?.value
    return URL(string: "starter://oauth?code=c&state=\(state!)")!
}

@Suite struct FormConnectionTests {
    @Test func aFormIsCheckedBeforeItIsSaved() async throws {
        let bench = Bench(PlaceConnector())
        await #expect(throws: ShellError.self) { try await bench.manager.connect(connectorID: "place", answers: [:]) }
        await #expect(throws: ShellError.self) { try await bench.manager.connect(connectorID: "place", answers: ["shop": "refused"]) }
        #expect(try bench.secrets.keys.isEmpty && bench.store.connections().isEmpty)
        let connection = try await bench.manager.connect(connectorID: "place", answers: ["shop": "one", "key": "secret"])
        #expect(connection.label == "one")
        #expect(try bench.manager.answers(of: connection) == ["shop": "one"], "no secret leaves the Keychain here")

        await #expect(throws: ShellError.self) { try await bench.manager.change(connection, answers: ["shop": "refused"]) }
        #expect(try bench.saved(connection).answers == ["shop": "one", "key": "secret"])
        let changed = try await bench.manager.change(connection, answers: ["shop": "two"])
        #expect(changed.id == connection.id && changed.label == "two")
        #expect(try bench.saved(connection).answers == ["shop": "two", "key": "secret"], "a secret left out stays")
    }

    @Test func aSyncKeepsItsPlaceUntilDisconnected() async throws {
        let bench = Bench(PlaceConnector())
        let one = try await bench.manager.connect(connectorID: "place", answers: ["shop": "one"]), two = try await bench.manager.connect(connectorID: "place", answers: ["shop": "two"])
        for connection in [one, two] { try await bench.manager.sync(connection) }
        #expect(bench.hasPlace(one) && bench.hasPlace(two))
        #expect(try bench.manager.tables(of: one) == ["place"] && bench.manager.tables(of: two) == ["place_2"])
        try await bench.manager.disconnect(one)
        #expect(!bench.hasPlace(one) && bench.hasPlace(two))
    }

    /// The sync writes to its folder after the connection is gone.
    @Test func aPlaceIsNotLeftByASyncThatWasRunning() async throws {
        let started = Mutex(false)
        let connector = PlaceConnector(onSync: { _, folder in
            started.withLock { $0 = true }
            try await Task.sleep(for: .milliseconds(200))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        })
        let bench = Bench(connector), connection = try await bench.manager.connect(connectorID: "place", answers: ["shop": "one"])
        let sync = Task { try? await bench.manager.sync(connection) }
        while !started.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
        try await bench.manager.disconnect(connection)
        await sync.value
        #expect(!bench.hasPlace(connection))
    }

    @Test @MainActor func answersStayWithASignIn() async throws {
        let used = Mutex<[String]>([]), calls = Mutex(0)
        let connector = PlaceConnector(signsIn: true, usesBasicClient: true, onSync: { token, folder in
            used.withLock { $0.append(token) }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        })
        let server = StubServer { request, body in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Basic " + Data("client:s:1".utf8).base64EncodedString())
            #expect(!body.contains("client_id") && !body.contains("client_secret"))
            let call = calls.withLock { $0 += 1; return $0 }
            return .json(["access_token": .string("t\(call)"), "refresh_token": "r", "expires_in": 3600])
        }
        let bench = Bench(connector, session: server.session, browser: agrees)
        try bench.manager.setOAuthClient(id: "client", secret: "s:1", connectorID: "place")
        await #expect(throws: ShellError.self) { try await bench.manager.signIn(connectorID: "place", answers: [:]) }
        #expect(server.requests.isEmpty, "a mistake in the form does not open the browser")
        let connection = try await bench.manager.signIn(connectorID: "place", answers: ["shop": "one"])
        try await bench.manager.sync(connection)

        var old = try bench.saved(connection)
        old.expiresAt = .now.addingTimeInterval(30)
        try bench.secrets.set(String(decoding: JSONEncoder().encode(old), as: UTF8.self), for: SecretKey.connection(connection.id))
        try await bench.manager.sync(connection)
        #expect(used.withLock { $0 } == ["t1", "t2"].map { ConnectorForm.token(["shop": "one"], accessToken: $0) })
        #expect(try bench.saved(connection).answers == ["shop": "one"])

        let changed = try await bench.manager.change(connection, answers: ["shop": "two"])
        #expect(try changed.label == "two" && bench.saved(connection).accessToken == "t2", "the same sign-in")
        #expect(bench.hasPlace(connection))
        let again = try await bench.manager.reconnect(changed, token: nil)
        #expect(try again.label == "two" && bench.saved(connection).accessToken == "t3" && !bench.hasPlace(connection), "it may be another account")
    }

    /// The person saves the form while a sync that began before still runs, and then that sync has to renew its sign-in.
    @Test @MainActor func answersChangedDuringASyncStay() async throws {
        let holder = Mutex<Bench?>(nil), used = Mutex<[String]>([]), calls = Mutex(0)
        let connector = PlaceConnector(signsIn: true, onSync: { token, _ in
            guard used.withLock({ $0.append(token); return $0.count }) == 1, let bench = holder.withLock({ $0 }) else { return }
            _ = try await bench.manager.change(try bench.store.connections()[0], answers: ["shop": "two"])
            throw ShellError(.signInExpired, "Expired.")
        })
        let server = StubServer { _, _ in
            let call = calls.withLock { $0 += 1; return $0 }
            return .json(["access_token": .string("t\(call)"), "refresh_token": "r", "expires_in": 3600])
        }
        let made = Bench(connector, session: server.session, browser: agrees)
        holder.withLock { $0 = made }
        defer { holder.withLock { $0 = nil } }
        try made.manager.setOAuthClient(id: "client", secret: "s", connectorID: "place")
        let connection = try await made.manager.signIn(connectorID: "place", answers: ["shop": "one"])
        try await made.manager.sync(connection)
        #expect(used.withLock { $0 } == [ConnectorForm.token(["shop": "one"], accessToken: "t1"), ConnectorForm.token(["shop": "two"], accessToken: "t2")])
        #expect(try made.saved(connection).answers == ["shop": "two"])
    }

    @Test func aFormBodyIsEncodedOnBothSides() { #expect(formEncoded([("a b", "c&d"), ("e", "f=g")]) == "a%20b=c%26d&e=f%3Dg") }

    @Test func aTurnGoesToOneAndTheOthersWait() async throws {
        let turns = SyncTurns()
        #expect(try await turns.begin("a"))
        let waiting = (0..<2).map { _ in Task { try await turns.begin("a") } }
        try await Task.sleep(for: .milliseconds(50))
        await turns.end("a", stopped: true)
        try await Task.sleep(for: .milliseconds(50))
        await turns.end("a", stopped: false)
        var results: [Bool] = []
        for task in waiting { results.append(try await task.value) }
        #expect(results.sorted { $0 && !$1 } == [true, false])
        #expect(await !turns.isTaken("a"))
    }

    @Test func everyFormCanBeDrawn() throws {
        let all = try connectorFiles.map(ConnectorCatalog.read)
        #expect(Set(all.map(\.id)).count == all.count)
        #expect(Set(all.map(\.id)).isDisjoint(with: [GitHubConnector().id, NotionConnector().id, FileConnector().id]))
        for connector in all {
            let fields = connector.fields
            #expect(Set(fields.map(\.key)).count == fields.count && !connector.name.isEmpty, "\(connector.id)")
            for field in fields where field.kind == .choice {
                #expect(!field.options.isEmpty && (field.defaultValue.map { answer in field.allowsOther || field.options.contains { $0.value == answer } } ?? true), "\(connector.id) \(field.key)")
            }
            // The standard answers are taken, and an answer for each other question is enough.
            let answers = fields.filter { $0.isRequired && $0.defaultValue == nil }.map { field in
                let answer = switch field.kind {
                case .date: "2026-01-31"
                case .choice: field.options[0].value
                case .timeZone: "Europe/London"
                case .toggle: "true"
                default: "1234567890"
                }
                return (field.key, answer)
            }
            do { try connector.check(Dictionary(uniqueKeysWithValues: answers)) }
            catch { #expect(answers.contains { $0.1 == "1234567890" }, "\(connector.id): \(error)") }
            if !answers.isEmpty { #expect(throws: ShellError.self, "\(connector.id)") { try connector.check([:]) } }
        }
    }
}
