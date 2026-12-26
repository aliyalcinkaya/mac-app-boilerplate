import Foundation
import ShellCore
@testable import ShellIntegrations
import ShellTesting
import Synchronization
import Testing

private let identity = AppIdentity(name: "Starter", bundleID: "com.example.starter", urlScheme: "starter", version: "1", build: "1")

private func failure(isolation: isolated (any Actor)? = #isolation, _ work: () async throws -> some Any) async -> ShellError? {
    do { _ = try await work(); return nil } catch { return error as? ShellError }
}

private func query(_ url: URL?) -> [String: String] {
    Dictionary((URLComponents(url: url!, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { $1 }
}
private func form(_ body: String) -> [String: String] { query(URL(string: "https://x/?" + body)) }

/// A manager with everything faked, and its parts.
private struct Setup {
    let store = InMemoryStore(), secrets = FakeSecrets(), warehouse = FakeWarehouse()
    let jobs = Mutex2<[String]>([]), progress = Mutex2<[String]>([])
    let manager: ConnectionManager

    init(_ connectors: [any Connector] = [FakeConnector()], syncs: URL? = nil, session: URLSession? = nil, browser: @escaping SignInBrowser = { _, _ in throw CancellationError() }) {
        manager = ConnectionManager(identity: identity, store: store, secrets: secrets, warehouse: warehouse, connectors: connectors, syncs: syncs,
                                    runJob: { [jobs, progress] title, _, _, work in
                                        jobs.change { $0.append(title) }
                                        _ = try? await work { _, detail in progress.change { $0.append(detail) } }
                                    }, urlSession: session, browser: browser)
    }
    func stored(_ connection: Connection) throws -> Connection? { try store.connections().first { $0.id == connection.id } }
    func setCredential(_ credential: Credential, _ connection: Connection) throws {
        try secrets.set(String(decoding: JSONEncoder().encode(credential), as: UTF8.self), for: SecretKey.connection(connection.id))
    }
    func credential(_ connection: Connection) throws -> Credential? {
        try secrets.secret(for: SecretKey.connection(connection.id)).map { try JSONDecoder().decode(Credential.self, from: Data($0.utf8)) }
    }
}

private final class Mutex2<Value: Sendable>: Sendable {
    private let mutex: Mutex<Value>
    init(_ value: Value) { mutex = Mutex(value) }
    var value: Value { mutex.withLock { $0 } }
    func change(_ body: (inout sending Value) -> Void) { mutex.withLock { body(&$0) } }
}

@Suite struct ConnectionTests {
    @Test func connectSyncDisconnect() async throws {
        let s = Setup()
        #expect(await failure { try await s.manager.connect(connectorID: "fake", token: "  ") }?.kind == .invalid)
        #expect(await failure { try await s.manager.connect(connectorID: "fake", token: "bad") }?.kind == .notAllowed)
        #expect(try s.secrets.keys.isEmpty && s.store.connections().isEmpty)

        let connection = try await s.manager.connect(connectorID: "fake", token: " one\n")
        #expect(connection.label == "account-one" && connection.status == .connected)
        try await s.manager.sync(connection)
        #expect(s.warehouse.rows("fake_items") == 1 && s.jobs.value == ["Sync Fake"] && s.progress.value.contains("Half"))
        #expect(try s.stored(connection)?.lastSyncedAt != nil)
        #expect(try ConnectionManager.tables(of: connection.id, in: s.store) == ["fake_items"])

        try await s.manager.disconnect(connection)
        #expect(try s.secrets.keys.isEmpty && s.store.connections().isEmpty)
        #expect(await failure { try await s.manager.sync(connection) }?.kind == .notFound)
    }

    @Test func accountsKeepSeparateTables() async throws {
        let s = Setup()
        _ = try await s.warehouse.importRows([], table: "Fake_Items") // The person's own table.
        let one = try await s.manager.connect(connectorID: "fake", token: "1"), two = try await s.manager.connect(connectorID: "fake", token: "2")
        for connection in [one, two, one] { try await s.manager.sync(connection) }
        #expect(s.warehouse.names == ["Fake_Items", "fake_items_2", "fake_items_3"] && s.warehouse.rows("Fake_Items") == 0)
        try await s.manager.disconnect(one)
        let three = try await s.manager.connect(connectorID: "fake", token: "3")
        try await s.manager.sync(three)
        #expect(try ConnectionManager.tables(of: three.id, in: s.store) == ["fake_items_2"])
    }

    @Test func expiredSignInIsNotRetried() async throws {
        let calls = Mutex2(0)
        let s = Setup([FakeConnector(onSync: { token in
            calls.change { $0 += 1 }
            guard token == "new" else { throw ShellError(.signInExpired, "Expired.") }
            return ["fake_items": []]
        })])
        var connection = try await s.manager.connect(connectorID: "fake", token: "old")
        connection.agentAccess = .off
        try s.store.save(connection)
        for _ in 0..<3 { #expect(await failure { try await s.manager.sync(connection) }?.kind == .signInExpired) }
        #expect(calls.value == 1)
        #expect(try s.stored(connection)?.status == .expired)

        let again = try await s.manager.reconnect(connection, token: "new")
        #expect(again.id == connection.id && again.agentAccess == .off && again.status == .connected && again.lastError == nil && again.label == "account-new")
        try await s.manager.sync(again)
        #expect(calls.value == 2)
    }

    @Test func otherFailuresKeepTheSignIn() async throws {
        let kind = Mutex2<ShellError.Kind?>(.offline)
        let s = Setup([FakeConnector(onSync: { _ in if let kind = kind.value { throw ShellError(kind, "Failed.", recovery: "Try again after 15:30.") }; return [:] })])
        let connection = try await s.manager.connect(connectorID: "fake", token: "1")
        #expect(await failure { try await s.manager.sync(connection) }?.kind == .offline)
        #expect(try s.stored(connection)?.status == .connected)
        kind.change { $0 = .failed }
        #expect(await failure { try await s.manager.sync(connection) }?.kind == .failed)
        #expect(try s.stored(connection)?.status == .error && s.stored(connection)?.lastError == "Failed. Try again after 15:30.")
        let again = try await s.manager.reconnect(connection, token: "2")
        #expect(again.status == .connected && again.lastError == nil && again.label == "account-2", "a new key is taken after any failure")
        kind.change { $0 = nil }
        try await s.manager.sync(connection)
        #expect(try s.stored(connection)?.status == .connected && s.stored(connection)?.lastError == nil)
    }

    @Test func filesAreImportedAndAlwaysDeleted() async throws {
        func file(_ bytes: [UInt8]) throws -> URL {
            let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).csv")
            try Data(bytes).write(to: url)
            return url
        }
        for (bytes, works) in [(Array("a\n1\n2\n".utf8), true), ([0xFF, 0xFE, 0xFF], false)] {
            let url = try file(bytes)
            let s = Setup([FakeConnector(files: ["fake_file": url])])
            let connection = try await s.manager.connect(connectorID: "fake", token: "1")
            #expect(await failure { try await s.manager.sync(connection) } == nil || !works)
            #expect(s.warehouse.rows("fake_file") == (works ? 3 : nil) && (s.warehouse.rows("fake_items") == 1 || !works))
            #expect(try s.stored(connection)?.status == (works ? .connected : .error))
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
    }

    @Test func aQueuedJobAlwaysEnds() async throws {
        let s = Setup(), connection = Connection(connectorID: "gone", label: "Old account")
        try s.store.save(connection)
        #expect(await failure { try await s.manager.sync(connection, jobID: "queued") }?.kind == .notFound)
        #expect(s.jobs.value == ["Sync Old account"])
    }

    @Test func twoSyncsAtOnceRunOnce() async throws {
        let calls = Mutex2(0)
        let s = Setup([FakeConnector(onSync: { _ in calls.change { $0 += 1 }; try await Task.sleep(for: .milliseconds(200)); return [:] })])
        let connection = try await s.manager.connect(connectorID: "fake", token: "1")
        async let first: Void = s.manager.sync(connection)
        async let second: Void = s.manager.sync(connection, jobID: "queued")
        _ = try await (first, second)
        #expect(calls.value == 1 && s.jobs.value.count == 2)
    }

    /// A stopped sync fetched nothing, so one that waited for it has to do the work.
    @Test func aStoppedSyncHandsItsTurnOn() async throws {
        let calls = Mutex2(0), results = Mutex2<[String]>([])
        let connector = FakeConnector(onSync: { _ in
            calls.change { $0 += 1 }
            if calls.value == 1 { try await Task.sleep(for: .seconds(30)) }
            return ["fake_items": [["a": 1]]]
        })
        let tasks = Mutex2<[String: Task<Void, Never>]>([:]), store = InMemoryStore(), warehouse = FakeWarehouse()
        let manager = ConnectionManager(identity: identity, store: store, secrets: FakeSecrets(), warehouse: warehouse, connectors: [connector], runJob: { _, id, _, work in
            let task = Task { do { let summary = try await work { _, _ in }; results.change { $0.append(summary) } } catch { results.change { $0.append(error is CancellationError ? "stopped" : "failed") } } }
            tasks.change { $0[id] = task }
        })
        let connection = try await manager.connect(connectorID: "fake", token: "1")
        func start(_ id: String) -> Task<ShellError?, Never> { Task { await failure { try await manager.sync(connection, jobID: id) } } }
        let first = start("first")
        while calls.value == 0 { try await Task.sleep(for: .milliseconds(5)) }
        let others = [start("second"), start("third"), start("stopped while waiting")]
        while tasks.value.count < 4 { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(100))
        tasks.value["stopped while waiting"]?.cancel()
        _ = await others[2].value
        #expect(results.value == ["stopped"] && calls.value == 1, "it does not wait for the first to end")
        tasks.value["first"]?.cancel()
        for task in [first] + others { _ = await task.value }
        for task in tasks.value.values { await task.value }
        #expect(calls.value == 2 && warehouse.rows("fake_items") == 1)
        #expect(results.value.sorted() == ["1 rows read from Fake.", "Already up to date.", "stopped", "stopped"])
    }

    @Test func tablesStayHiddenAfterDisconnecting() async throws {
        let fails = Mutex2(false)
        let s = Setup([FakeConnector(onSync: { _ in ["fake_items": [["a": fails.value ? .number(.nan) : 1]]] })])
        let first = try await s.manager.connect(connectorID: "fake", token: "1")
        try await s.manager.sync(first)
        #expect(try ConnectionManager.hiddenTables(in: s.store).isEmpty)
        try s.manager.setAgentAccess(.off, for: first.id)
        #expect(try ConnectionManager.hiddenTables(in: s.store) == ["fake_items"])
        // `first` still says .read, as a copy on a page can.
        try await s.manager.disconnect(first)
        #expect(try s.store.connections().isEmpty && ConnectionManager.hiddenTables(in: s.store) == ["fake_items"])

        // The next account of the service takes the table over. The old rows stay hidden until its own are saved.
        let second = try await s.manager.connect(connectorID: "fake", token: "2")
        fails.change { $0 = true }
        #expect(await failure { try await s.manager.sync(second) } != nil)
        #expect(try ConnectionManager.tables(of: second.id, in: s.store) == ["fake_items"] && ConnectionManager.hiddenTables(in: s.store) == ["fake_items"])
        fails.change { $0 = false }
        try await s.manager.sync(second)
        #expect(try ConnectionManager.hiddenTables(in: s.store).isEmpty)
        try await s.manager.disconnect(second)
        #expect(try ConnectionManager.hiddenTables(in: s.store).isEmpty, "its access was on")
    }

    @Test func claimsFromBeforeStillLoad() throws {
        let old = #"{"claims":{"a":{"connectionID":"1","connectorID":"fake","source":"a","name":"A"}}}"#, store = InMemoryStore()
        try store.set(Data(old.utf8), forKey: TableClaims.key)
        #expect(try ConnectionManager.tables(of: "1", in: store) == ["A"] && ConnectionManager.hiddenTables(in: store).isEmpty)
    }

    /// Each round is one chance for one of the changes to overwrite another.
    @Test func changesAtTheSameMomentAllCount() async throws {
        let s = Setup()
        for round in 0..<20 {
            var connections: [Connection] = []
            for account in 0..<4 { connections.append(try await s.manager.connect(connectorID: "fake", token: "\(round)-\(account)")) }
            try await withThrowingTaskGroup(of: Void.self) { group in
                for connection in connections {
                    group.addTask { try await s.manager.sync(connection) }
                    group.addTask { try s.manager.setAgentAccess(.off, for: connection.id) }
                }
                try await group.waitForAll()
            }
            let tables = try connections.flatMap { try ConnectionManager.tables(of: $0.id, in: s.store) }
            #expect(tables.count == 4 && Set(tables).count == 4)
            #expect(try connections.allSatisfy { try s.stored($0)?.agentAccess == .off && s.stored($0)?.lastSyncedAt != nil })
        }
        #expect(throws: ShellError.self) { try s.manager.setAgentAccess(.off, for: "missing") }
    }

    @Test func agentAccessDecidesWhatAToolMayDo() throws {
        let store = InMemoryStore()
        for access in AgentAccess.allCases { try store.save(Connection(id: access.rawValue, connectorID: "fake", label: "Work", agentAccess: access)) }
        func problem(_ id: String?, toWrite: Bool) -> ShellError.Kind? {
            do { _ = try ConnectionManager.connectionForAgent(id, toWrite: toWrite, in: store); return nil } catch { return (error as? ShellError)?.kind }
        }
        #expect(AgentAccess.allCases.map { problem($0.rawValue, toWrite: false) } == [.notAllowed, nil, nil])
        #expect(AgentAccess.allCases.map { problem($0.rawValue, toWrite: true) } == [.notAllowed, .notAllowed, nil])
        #expect(problem("missing", toWrite: false) == .notFound && problem(nil, toWrite: true) == .notFound)
    }

    @Test func removedDuringSyncStaysRemoved() async throws {
        let s = Setup([FakeConnector(onSync: { _ in try await Task.sleep(for: .milliseconds(200)); return ["fake_items": [["a": 1]]] })])
        let connection = try await s.manager.connect(connectorID: "fake", token: "1")
        async let sync = failure { try await s.manager.sync(connection) }
        try await Task.sleep(for: .milliseconds(50))
        try await s.manager.disconnect(connection)
        #expect(await sync?.kind == .notFound)
        #expect(try s.store.connections().isEmpty && s.secrets.keys.isEmpty && s.warehouse.names.isEmpty)
    }

    @Test @MainActor func worksWithJobCenter() async throws {
        let store = InMemoryStore(), jobs = JobCenter(store: store)
        let manager = ConnectionManager(identity: identity, store: store, secrets: FakeSecrets(), warehouse: FakeWarehouse(),
                                        connectors: [FakeConnector(onSync: { _ in try await Task.sleep(for: .seconds(30)); return [:] })],
                                        runJob: { title, id, request, work in await MainActor.run { _ = jobs.run(title, id: id, request: request, work: work) } })
        let connection = try await manager.connect(connectorID: "fake", token: "1")
        let sync = Task { try await manager.sync(connection, jobID: "j") }
        while jobs.jobs.first?.detail != "Half" { try await Task.sleep(for: .milliseconds(10)) }
        jobs.cancel("j")
        await #expect(throws: CancellationError.self) { try await sync.value }
        await jobs.waitUntilIdle()
        #expect(jobs.jobs.first?.state == .cancelled && jobs.jobs.first?.id == "j" && jobs.jobs.first?.request == "sync:\(connection.id)")
        #expect(try store.connections().first?.lastError == nil)
    }
}

@Suite struct OAuthTests {
    @Test func challengeMatchesTheStandard() {
        // RFC 7636, appendix B.
        #expect(OAuthAttempt.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        #expect(OAuthAttempt().verifier.count == 43 && OAuthAttempt().state != OAuthAttempt().state)
    }

    @Test @MainActor func signInThroughTheAppScheme() async throws {
        let seen = Mutex2<[String: String]>([:]), sent = Mutex2<[String: String]>([:])
        let server = StubServer { _, body in sent.change { $0 = form(body) }; return .json(["access_token": "t1", "refresh_token": "r1", "expires_in": "3600"]) }
        let s = Setup(session: server.session) { url, scheme in
            #expect(scheme == "starter")
            seen.change { $0 = query(url) }
            return URL(string: "starter://oauth?code=c%2B1&state=\(seen.value["state"]!)")!
        }
        #expect(!s.manager.hasOAuthClient(connectorID: "fake"))
        #expect(await failure { try await s.manager.signIn(connectorID: "fake") }?.kind == .unavailable)
        try s.manager.setOAuthClient(id: "client", secret: "a+&b", connectorID: "fake")
        #expect(s.manager.hasOAuthClient(connectorID: "fake"))

        let connection = try await s.manager.signIn(connectorID: "fake")
        #expect(seen.value["access_type"] == "offline" && seen.value["scope"] == "read a+b" && seen.value["code_challenge_method"] == "S256")
        #expect(seen.value["redirect_uri"] == "starter://oauth" && s.manager.redirectAddress(connectorID: "fake") == "starter://oauth")
        #expect(sent.value["code"] == "c+1" && sent.value["client_secret"] == "a+&b" && sent.value["grant_type"] == "authorization_code")
        #expect(OAuthAttempt.challenge(for: sent.value["code_verifier"]!) == seen.value["code_challenge"])
        let credential = try #require(try s.credential(connection))
        #expect(credential.accessToken == "t1" && credential.refreshToken == "r1" && abs(credential.expiresAt!.timeIntervalSinceNow - 3600) < 60)
        try s.manager.setOAuthClient(id: "", secret: nil, connectorID: "fake")
        #expect(!s.manager.hasOAuthClient(connectorID: "fake"))
    }

    @Test @MainActor func refusesWrongRepliesAndCancel() async throws {
        let server = StubServer { _, _ in .json(["error": "invalid_grant"], status: 400) }
        for (reply, kind) in [("code=x&state=wrong", ShellError.Kind.notAllowed), ("code=x", .notAllowed), ("error=access_denied&state=STATE", .notAllowed),
                              ("state=STATE", .failed), ("code=x&state=STATE", .signInExpired)] {
            let s = Setup(session: server.session) { url, _ in URL(string: "starter://oauth?" + reply.replacing("STATE", with: query(url)["state"]!))! }
            try s.manager.setOAuthClient(id: "client", secret: nil, connectorID: "fake")
            #expect(await failure { try await s.manager.signIn(connectorID: "fake") }?.kind == kind, "\(reply)")
            #expect(try s.store.connections().isEmpty)
        }
        #expect(server.requests.count == 1)
        let s = Setup()
        try s.manager.setOAuthClient(id: "client", secret: nil, connectorID: "fake")
        await #expect(throws: CancellationError.self) { try await s.manager.signIn(connectorID: "fake") }
    }

    @Test @MainActor func signInThroughTheLoopbackListener() async throws {
        let sent = Mutex2<[String: String]>([:]), codes = Mutex2<[Int]>([])
        let server = StubServer { _, body in sent.change { $0 = form(body) }; return .json(["access_token": "t1"]) }
        let s = Setup([FakeConnector(redirect: .loopback)], session: server.session) { url, _ in
            let fields = query(url), redirect = fields["redirect_uri"]!
            // A stray request first, then the real one. The browser itself never ends the sign-in.
            for address in ["\(redirect)?code=evil&state=wrong", "\(redirect)?code=good&state=\(fields["state"]!)"] {
                let (_, response) = try await URLSession(configuration: .ephemeral).data(from: URL(string: address)!)
                codes.change { $0.append((response as? HTTPURLResponse)?.statusCode ?? 0) }
            }
            try await Task.sleep(for: .seconds(60))
            throw CancellationError()
        }
        try s.manager.setOAuthClient(id: "client", secret: nil, connectorID: "fake")
        _ = try await s.manager.signIn(connectorID: "fake")
        #expect(sent.value["code"] == "good" && sent.value["redirect_uri"]!.hasPrefix("http://127.0.0.1:"))
        #expect(codes.value.first == 404)
        #expect(s.manager.redirectAddress(connectorID: "fake") == "http://127.0.0.1/")
    }

    private func signedIn(_ setup: Setup, expiresIn: TimeInterval, refresh: String? = "r1") async throws -> Connection {
        let connection = try await setup.manager.connect(connectorID: "fake", token: "old")
        try setup.manager.setOAuthClient(id: "client", secret: nil, connectorID: "fake")
        try setup.setCredential(Credential(accessToken: "old", refreshToken: refresh, expiresAt: .now.addingTimeInterval(expiresIn)), connection)
        return connection
    }

    @Test func refreshesBeforeExpiry() async throws {
        let used = Mutex2<[String]>([])
        let connector = FakeConnector(onSync: { token in used.change { $0.append(token) }; return [:] })
        let server = StubServer { _, body in
            #expect(form(body)["refresh_token"] == "r1")
            return .json(["access_token": "new", "expires_in": 3600])
        }
        let s = Setup([connector], session: server.session)
        let connection = try await signedIn(s, expiresIn: 60)
        for _ in 0..<2 { try await s.manager.sync(connection) }
        #expect(used.value == ["new", "new"] && server.requests.count == 1)
        #expect(try s.credential(connection)?.refreshToken == "r1")
    }

    /// Some services give a token for a few minutes and nothing to renew it with.
    @Test func aShortTokenIsUsedUntilItEnds() async throws {
        let used = Mutex2<[String]>([]), server = StubServer { _, _ in .json([:], status: 400) }
        let s = Setup([FakeConnector(onSync: { token in used.change { $0.append(token) }; return [:] })], session: server.session)
        try await s.manager.sync(try await signedIn(s, expiresIn: 60, refresh: nil))
        #expect(used.value == ["old"] && server.requests.isEmpty)
    }

    /// A long table takes more than one access token. It goes on at the same page, each time with the next token.
    @Test func aTokenThatEndsDuringASyncIsRenewed() async throws {
        let folder = newFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        let service = try await LocalServer { request in
            let number = Int(request.query["page"]!)!
            return request.headers["authorization"] == "Bearer t\(number)" ? page(number < 4 ? [number] : []) : .init("{}", status: 401)
        }
        let given = Mutex2(1)
        let server = StubServer { _, body in
            #expect(form(body)["refresh_token"] == "r\(given.value)")
            given.change { $0 += 1 }
            return .json(["access_token": .string("t\(given.value)"), "refresh_token": .string("r\(given.value)"), "expires_in": 3600])
        }
        let oauth = #""oauth":{"authorize":"https://api.example.com/a","token":"https://api.example.com/t","scopes":["read"],"secret":true}"#
        let demo = try declared(service, stream(#""paginator":{"type":"page","param":"page"}"#), auth: #"{"type":"oauth"}"#, more: oauth, fields: "[]")
        let s = Setup([demo], syncs: folder, session: server.session)
        let connection = try await s.manager.connect(connectorID: "demo", token: "t1")
        try s.manager.setOAuthClient(id: "client", secret: "secret", connectorID: "demo")
        try s.setCredential(Credential(accessToken: "t1", refreshToken: "r1", expiresAt: .now.addingTimeInterval(3600)), connection)
        try await s.manager.sync(connection)
        #expect(service.requests.map { $0.query["page"] } == ["1", "2", "2", "3", "3", "4", "4"])
        #expect(s.warehouse.rows("demo_items") == 3 && server.requests.count == 3)
        #expect(try s.credential(connection)?.refreshToken == "r4")
    }

    @Test func aRefusedRefreshExpiresTheConnection() async throws {
        let server = StubServer { _, _ in .json(["error": "invalid_grant"], status: 400) }
        let s = Setup(session: server.session)
        let connection = try await signedIn(s, expiresIn: -60)
        for _ in 0..<2 { #expect(await failure { try await s.manager.sync(connection) }?.kind == .signInExpired) }
        #expect(try s.stored(connection)?.status == .expired && server.requests.count == 1)
        let other = Setup(session: server.session)
        let plain = try await signedIn(other, expiresIn: -60, refresh: nil)
        #expect(await failure { try await other.manager.sync(plain) }?.kind == .signInExpired)
    }

    @Test func offlineRefresh() async throws {
        let server = StubServer { _, _ in throw URLError(.notConnectedToInternet) }
        let s = Setup(session: server.session)
        try await s.manager.sync(try await signedIn(s, expiresIn: 60)) // Still valid for a minute.
        let ended = try await signedIn(s, expiresIn: -60)
        #expect(await failure { try await s.manager.sync(ended) }?.kind == .offline)
        #expect(try s.stored(ended)?.status == .connected)
    }

    @Test func refreshesOnceWhenTheTokenEndsEarly() async throws {
        let used = Mutex2<[String]>([])
        let connector = FakeConnector(onSync: { token in used.change { $0.append(token) }; throw ShellError(.signInExpired, "no") })
        let server = StubServer { _, _ in .json(["access_token": "new"]) }
        let s = Setup([connector], session: server.session)
        let connection = try await signedIn(s, expiresIn: 3600)
        #expect(await failure { try await s.manager.sync(connection) }?.kind == .signInExpired)
        #expect(used.value == ["old", "new"])
        #expect(try s.stored(connection)?.status == .expired)
    }
}

@Suite struct HTTPTests {
    private let request = URLRequest(url: URL(string: "https://api.example/x")!)

    @Test func waitsForRateLimits() async throws {
        let waits = StubServer.Waits(), left = Mutex2(3)
        let reset = String(Int(Date.now.timeIntervalSince1970) + 30)
        let server = StubServer { _, _ in
            left.change { $0 -= 1 }
            return switch left.value {
            case 2: .init(status: 429, headers: ["Retry-After": "7"])
            case 1: .init(status: 403, headers: ["X-RateLimit-Remaining": "0", "X-RateLimit-Reset": reset])
            default: .json(["ok": true])
            }
        }
        #expect(try await server.http(waits: waits).json(request).0 == ["ok": true])
        #expect(waits.values.first == 7 && (28...32).contains(waits.values.last ?? 0))
    }

    @Test func givesUpOnLongWaitsAndDeadServers() async throws {
        let waits = StubServer.Waits()
        let limited = StubServer { _, _ in .init(status: 429, headers: ["Retry-After": "3600"]) }
        #expect(await failure { try await limited.http(waits: waits).json(request) }?.kind == .unavailable)
        #expect(waits.values.isEmpty && limited.requests.count == 1)
        let dead = StubServer { _, _ in .init(status: 503) }
        #expect(await failure { try await dead.http(waits: waits).json(request) }?.kind == .unavailable)
        #expect(waits.values == [1, 2, 4] && dead.requests.count == 4)
    }

    /// `TimeInterval("inf")`, `"nan"` and `"0x10"` are all numbers to Swift.
    @Test(arguments: ["inf", "nan", "-5", "0x10", "1e3", "99999999999999999999", "Wed, 21 Oct 2026 07:28:00 GMT", ""])
    func aWaitThatIsNoNumberCountsAsNone(header: String) async throws {
        for (status, name) in [(429, "Retry-After"), (403, "X-RateLimit-Reset")] {
            let waits = StubServer.Waits()
            let server = StubServer { _, _ in .init(status: status, headers: [name: header, "X-RateLimit-Remaining": "0"]) }
            _ = await failure { try await server.http(waits: waits).json(request) }
            #expect(waits.values.allSatisfy { (1...60).contains($0) }, "\(name): \(header)")
        }
    }

    @Test(arguments: [(401, ShellError.Kind.signInExpired), (403, .notAllowed), (404, .notFound), (418, .failed)])
    func mapsErrors(status: Int, kind: ShellError.Kind) async {
        let server = StubServer { _, _ in .init(status: status) }
        #expect(await failure { try await server.http().json(request) }?.kind == kind)
        #expect(server.requests.count == 1)
    }

    @Test func offlineAndBrokenReplies() async {
        let offline = StubServer { _, _ in throw URLError(.notConnectedToInternet) }
        #expect(await failure { try await offline.http().json(request) }?.kind == .offline)
        let broken = StubServer { _, _ in .init(body: Data("<html>".utf8)) }
        #expect(await failure { try await broken.http().json(request) }?.kind == .failed)
    }

    @Test func redirectsKeepTheTokenAtHome() {
        var first = URLRequest(url: URL(string: "https://a.example/1")!)
        first.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
        first.setValue("secret", forHTTPHeaderField: "X-Api-Key"); first.setValue("text/csv", forHTTPHeaderField: "Accept")
        func follow(_ url: String) -> URLRequest? {
            var next = first; next.url = URL(string: url)
            return RedirectGuard.follow(next, from: first)
        }
        #expect(follow("https://a.example/2")?.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
        #expect(follow("https://b.example/2")?.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(follow("https://a.example/2")?.value(forHTTPHeaderField: "X-Api-Key") == "secret")
        #expect(follow("https://b.example/2")?.allHTTPHeaderFields == ["Accept": "text/csv"])
        #expect(follow("https://b.example/2")?.url?.host() == "b.example")
        #expect(follow("https://a.example:8443/2")?.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(follow("http://a.example/2") == nil)
    }

    /// 307 and 308 repeat the request with its body, such as a refresh token and a client secret.
    @Test func redirectsKeepTheBodyAtHome() {
        var first = URLRequest(url: URL(string: "https://a.example/token")!)
        first.httpMethod = "POST"; first.httpBody = Data("refresh_token=secret".utf8)
        func follow(_ url: String, _ method: String) -> URLRequest? {
            var next = first; next.url = URL(string: url); next.httpMethod = method
            return RedirectGuard.follow(next, from: first)
        }
        #expect(follow("https://b.example/token", "POST") == nil && follow("https://a.example:8443/token", "PUT") == nil)
        #expect(follow("https://a.example/v2/token", "POST")?.httpBody == first.httpBody)
        #expect(follow("https://b.example/done", "GET") != nil, "after a 303 nothing is repeated")
    }
}

@Suite struct ConnectorTests {
    @Test func gitHub() async throws {
        let server = StubServer { request, _ in
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer t")
            let fields = query(request.url)
            switch (request.url!.path, fields["page"]) {
            case ("/user", _): return .json(["login": "octocat"])
            case ("/user/repos", nil):
                return .json([["id": 1, "name": "a", "full_name": "octocat/a", "stargazers_count": 5, "owner": ["login": "octocat"]]],
                             ["Link": "<https://api.github.com/user/repos?page=2>; rel=\"next\", <https://api.github.com/user/repos?page=2>; rel=\"last\""])
            case ("/user/repos", "2"): return .json([["id": 1, "name": "a"], ["id": 2, "name": "b"]], ["Link": "<https://api.github.com/user/repos?page=1>; rel=\"prev\""])
            case ("/issues", _):
                #expect(fields["filter"] == "all" && fields["state"] == "all" && fields["since"]?.hasSuffix("Z") == true)
                return .json([["id": 9, "number": 3, "title": "Bug", "labels": [["name": "x"], ["name": "y"]], "repository": ["full_name": "octocat/a"], "pull_request": [:]]],
                             ["Link": "<https://evil.example/issues?page=2>; rel=\"next\""])
            default: return .init(status: 404)
            }
        }
        let connector = GitHubConnector(http: server.http("GitHub"))
        #expect(try await connector.verify(token: "t") == "octocat")
        let tables = try await connector.sync(token: "t") { _, _ in }.tables
        let repositories = try #require(tables["github_repositories"]), issue = try #require(tables["github_issues"]?.first)
        #expect(repositories.map { $0["id"] } == [1, 2], "a row that comes twice is kept once")
        #expect(repositories[0]["stars"] == 5 && repositories[0]["owner"] == "octocat" && repositories[1]["stars"] == .null)
        #expect(tables["github_issues"]?.count == 1 && issue["labels"] == "x, y" && issue["is_pull_request"] == true && issue["repository"] == "octocat/a")
    }

    @Test func notion() async throws {
        let server = StubServer { request, body in
            #expect(request.value(forHTTPHeaderField: "Notion-Version") == "2026-03-11")
            let cursor = body.isEmpty ? nil : try JSONValue(parsing: body)["start_cursor"]?.stringValue
            func page(_ id: String, _ properties: JSONValue) -> JSONValue { ["object": "page", "id": .string(id), "properties": properties] }
            switch request.url!.path {
            case "/v1/users/me": return .json(["name": "Bot", "bot": ["workspace_name": "Acme"]])
            case "/v1/search":
                #expect(try JSONValue(parsing: body)["filter"]?["value"] == "data_source")
                return .json(["results": [["id": "d2", "title": [["plain_text": "My Tasks!"]]], ["id": "d1", "title": [["plain_text": "My tasks"]]], ["id": "d3", "title": []]], "has_more": false])
            case "/v1/data_sources/d1/query":
                return cursor == nil ? .json(["results": [page("p1", ["Name": ["type": "title", "title": [["plain_text": "One"]]]])], "has_more": true, "next_cursor": "c"])
                    : .json(["results": [page("p2", ["Name": ["type": "title", "title": []]]), ["object": "data_source"]], "has_more": false, "request_status": ["type": "incomplete"]])
            case "/v1/data_sources/d2/query", "/v1/data_sources/d3/query": return .json(["results": [], "has_more": false])
            default: return .init(status: 404)
            }
        }
        let connector = NotionConnector(http: server.http("Notion"))
        #expect(try await connector.verify(token: "t") == "Acme")
        let tables = try await connector.sync(token: "t") { _, _ in }.tables
        #expect(Set(tables.keys) == ["notion_databases", "notion_my_tasks", "notion_my_tasks_2", "notion_untitled"])
        #expect(tables["notion_my_tasks"]?.map { $0["Name"] } == ["One", .null])
        #expect(tables["notion_databases"]?.first?["is_complete"] == false && tables["notion_databases"]?.first?["rows"] == 2)
    }

    @Test(arguments: [
        ("{\"type\":\"number\",\"number\":8}", 8), ("{\"type\":\"select\",\"select\":null}", .null), ("{\"type\":\"status\",\"status\":{\"name\":\"Done\"}}", "Done"),
        ("{\"type\":\"multi_select\",\"multi_select\":[{\"name\":\"a\"},{\"name\":\"b\"}]}", "a, b"), ("{\"type\":\"checkbox\",\"checkbox\":true}", true),
        ("{\"type\":\"date\",\"date\":{\"start\":\"2026-01-02\",\"end\":null}}", "2026-01-02"), ("{\"type\":\"people\",\"people\":[{\"id\":\"u1\"}]}", "u1"),
        ("{\"type\":\"formula\",\"formula\":{\"type\":\"boolean\",\"boolean\":false}}", false), ("{\"type\":\"unique_id\",\"unique_id\":{\"number\":42,\"prefix\":\"TASK\"}}", "TASK-42"),
        ("{\"type\":\"rollup\",\"rollup\":{\"type\":\"number\",\"number\":3}}", 3), ("{\"type\":\"button\",\"button\":{}}", .null),
        ("{\"type\":\"rollup\",\"rollup\":{\"type\":\"array\",\"array\":[{\"type\":\"number\",\"number\":3},{\"type\":\"url\",\"url\":\"u\"}]}}", "3, u"),
    ] as [(String, JSONValue)])
    func notionProperties(json: String, expected: JSONValue) throws {
        #expect(NotionConnector.value(try JSONValue(parsing: json)) == expected)
    }

    @Test func file() async throws {
        let server = StubServer { request, _ in
            switch request.url!.path {
            case "/Q3 Sales.csv": return .init(headers: ["Content-Type": "application/octet-stream"], body: Data("a,b\n1,2\n".utf8))
            case "/data": return .init(headers: ["Content-Type": "application/octet-stream"], body: Data(" [{\"a\":1}]".utf8))
            case "/page": return .init(headers: ["Content-Type": "text/html; charset=utf-8"], body: Data("<html>".utf8))
            default: return .init(status: 404)
            }
        }
        let connector = FileConnector(http: server.http())
        #expect(try await connector.verify(token: "https://files.example/Q3%20Sales.csv secret") == "Q3 Sales.csv (files.example)")
        #expect(server.requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
        #expect(await failure { try await connector.verify(token: "https://files.example/page") }?.kind == .invalid)
        for bad in ["http://files.example/a.csv", "file:///etc/hosts", "nonsense", "https://a.example b c"] {
            #expect(await failure { try await connector.verify(token: bad) }?.kind == .invalid, "\(bad)")
        }
        let s = Setup([connector])
        let connection = try await s.manager.connect(connectorID: "file", token: "https://files.example/Q3%20Sales.csv")
        try await s.manager.sync(connection)
        #expect(s.warehouse.rows("file_q3_sales") == 2)
        let json = try await connector.sync(token: "https://files.example/data") { _, _ in }.files
        #expect(json["file_data"]?.pathExtension == "json")
        json.values.forEach { try? FileManager.default.removeItem(at: $0) }
        #expect(await failure { try await connector.sync(token: "https://files.example/missing.csv") { _, _ in } }?.kind == .notFound)
    }
}
