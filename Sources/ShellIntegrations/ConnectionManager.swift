import Foundation
import ShellCore
import Synchronization

/// Connects accounts, keeps their secrets in the secret store and syncs them into the warehouse.
public final class ConnectionManager: ConnectionManaging {
    public typealias JobWork = @Sendable (_ progress: @escaping JobCenter.Progress) async throws -> String
    /// Runs `work` as a job, such as with `JobCenter.run`, so its progress shows. It must always run `work`.
    public typealias JobRunner = @Sendable (_ title: String, _ id: String, _ request: String, _ work: @escaping JobWork) async -> Void

    public let connectors: [any Connector]
    private let identity: AppIdentity
    private let store: any RecordStore
    private let secrets: any SecretStore
    private let warehouse: any Warehouse
    private let runJob: JobRunner
    private let browser: SignInBrowser
    private let urlSession: URLSession?
    /// Where a `ResumableConnector` keeps its place, one folder for each connection.
    private let syncs: URL?
    private let turns = SyncTurns()
    /// Keeps a refreshed sign-in from being saved after its connection was removed.
    private let credentials = Mutex(())
    /// The refresh under way for each connection, so that two askers never send the same refresh token.
    private let refreshes = Mutex<[String: Task<Credential, any Error>]>([:])
    /// Held while a connection or the table claims are read, changed and saved, so that no change overwrites another.
    private let records = Mutex(())
    /// Refreshed this long before it ends, so it does not run out in the middle of a sync.
    private static let refreshAhead: TimeInterval = 5 * 60

    /// Without `syncs`, a folder of its own, a sync that stopped starts again from the beginning.
    public convenience init(identity: AppIdentity, store: any RecordStore, secrets: any SecretStore, warehouse: any Warehouse,
                            connectors: [any Connector], syncs: URL? = nil, runJob: @escaping JobRunner) {
        self.init(identity: identity, store: store, secrets: secrets, warehouse: warehouse, connectors: connectors, syncs: syncs, runJob: runJob,
                  urlSession: nil) { try await BrowserSignIn.open($0, scheme: $1) }
    }

    init(identity: AppIdentity, store: any RecordStore, secrets: any SecretStore, warehouse: any Warehouse, connectors: [any Connector],
         syncs: URL? = nil, runJob: @escaping JobRunner, urlSession: URLSession?, browser: @escaping SignInBrowser) {
        self.identity = identity; self.store = store; self.secrets = secrets; self.warehouse = warehouse; self.connectors = connectors
        self.syncs = syncs; self.runJob = runJob; self.urlSession = urlSession; self.browser = browser
    }

    /// The warehouse tables a connection fills. Also works in the MCP helper, which has no `ConnectionManager`.
    public static func tables(of connectionID: String, in store: any KeyValueStore) throws -> [String] {
        try TableClaims.load(store).names(connectionID: connectionID)
    }

    public func tables(of connection: Connection) throws -> [String] { try Self.tables(of: connection.id, in: store) }

    /// The tables AI tools must not see, in lowercase: those of connections with agent access off, also after such a connection was removed.
    public static func hiddenTables(in store: any RecordStore) throws -> Set<String> {
        // Connections first: removing one marks its tables before the connection goes.
        let off = try store.connections().filter { $0.agentAccess == .off }, claims = try TableClaims.load(store)
        return Set((off.flatMap { claims.names(connectionID: $0.id) } + claims.hiddenNames).map { $0.lowercased() })
    }

    /// The connection an AI tool asks for, when the person lets AI tools use it. A tool that writes to the service (`writesToService`)
    /// calls this with `toWrite: true` each time it runs, and then works only with "Read and write".
    public static func connectionForAgent(_ id: String?, toWrite: Bool, in store: any RecordStore) throws -> Connection {
        guard let connection = try store.connections().first(where: { $0.id == id }) else {
            throw ShellError(.notFound, "There is no connection with this id.")
        }
        switch connection.agentAccess {
        case .off: throw ShellError(.notAllowed, "Agent access to “\(connection.label)” is off. Only the person can change that, under Integrations.")
        case .read where toWrite:
            throw ShellError(.notAllowed, "Agent access to “\(connection.label)” is set to Read, so nothing can be written there. Only the person can change that, under Integrations.")
        case .read, .readWrite: return connection
        }
    }

    /// Goes through here, so that a sync that ends at the same moment does not put the old choice back.
    public func setAgentAccess(_ access: AgentAccess, for connectionID: String) throws {
        guard try update(connectionID, { $0.agentAccess = access }) != nil else { throw Self.gone }
    }

    // MARK: Connecting

    public func connect(connectorID: String, token: String) async throws -> Connection {
        let connector = try connector(connectorID)
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { throw Self.empty }
        let (credential, label) = try await check(Credential(accessToken: token), connector)
        return try add(connector, credential, label)
    }

    public func connect(connectorID: String, answers: [String: String]) async throws -> Connection {
        let connector = try connector(connectorID)
        let (credential, label) = try await check(Credential(accessToken: "", answers: answers), connector)
        return try add(connector, credential, label)
    }

    @MainActor public func signIn(connectorID: String, answers: [String: String]?) async throws -> Connection {
        let connector = try connector(connectorID)
        // Before the browser opens, so a mistake in the form does not cost a sign-in.
        if let answers { try (connector as? any FormConnector)?.check(answers) }
        let (credential, label) = try await browserSignIn(connector, answers: answers)
        return try add(connector, credential, label)
    }

    /// Without a token, signs in with the browser again. Id, answers, agent access and dates stay; the label follows the account.
    @MainActor public func reconnect(_ connection: Connection, token: String?, answers: [String: String]?) async throws -> Connection {
        let connector = try connector(connection.connectorID)
        if let token {
            let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else { throw Self.empty }
            let (credential, label) = try await check(Credential(accessToken: token), connector)
            return try renew(connection, credential, label)
        }
        let (credential, label) = try await browserSignIn(connector, answers: try answers.map { try withSecrets($0, of: connection) } ?? credential(connection)?.answers)
        while try await !turns.begin(connection.id) {}
        if let connector = connector as? any ResumableConnector, let folder = folder(connection.id) { connector.signedInAgain(folder: folder) }
        let result = Result { try renew(connection, credential, label) }
        await turns.end(connection.id, stopped: true)
        return try result.get()
    }

    public func answers(of connection: Connection) throws -> [String: String] {
        let secret = try secretKeys(connection)
        return (try credential(connection)?.answers ?? [:]).filter { !secret.contains($0.key) }
    }

    private func secretKeys(_ connection: Connection) throws -> Set<String> {
        Set((try connector(connection.connectorID) as? any FormConnector)?.fields.filter { $0.kind == .secret }.map(\.key) ?? [])
    }

    /// A secret that is left out stays as it was.
    private func withSecrets(_ answers: [String: String], of connection: Connection) throws -> [String: String] {
        let secret = try secretKeys(connection), saved = try credential(connection)?.answers ?? [:]
        return answers.merging(saved.filter { secret.contains($0.key) }) { $0.isEmpty ? $1 : $0 }
    }

    public func change(_ connection: Connection, answers: [String: String]) async throws -> Connection {
        let connector = try connector(connection.connectorID), answers = try withSecrets(answers, of: connection)
        if case .oauth = connector.auth {
            try (connector as? any FormConnector)?.check(answers)
            // Asks with a sign-in that still works, and saves only once the service took the answers.
            let label = try await withCredential(connection, connector) {
                var asked = $0
                asked.answers = answers
                return try await connector.verify(token: asked.token)
            }
            guard var credential = try credential(connection) else { throw Self.expired(connector) }
            credential.answers = answers
            return try renew(connection, credential, label)
        }
        let (credential, label) = try await check(Credential(accessToken: "", answers: answers), connector)
        return try renew(connection, credential, label)
    }

    private func renew(_ connection: Connection, _ credential: Credential, _ label: String) throws -> Connection {
        try save(credential, for: connection.id)
        guard let updated = try update(connection.id, { $0.label = label; $0.status = .connected; $0.lastError = nil }) else { throw Self.gone }
        return updated
    }

    /// Removes the sign-in and the connection. Tables already synced stay, and stay hidden from AI tools when agent access was off.
    public func disconnect(_ connection: Connection) async throws {
        try credentials.withLock { _ in
            // The secret goes first: if that fails, the connection still shows and can be removed again.
            try secrets.delete(SecretKey.connection(connection.id))
            try records.withLock { _ in
                if try stored(connection.id)?.agentAccess == .off { try changeClaims { $0.hide(connectionID: connection.id) } }
                try store.deleteConnection(id: connection.id)
            }
        }
        await clean(connection.id)
    }

    // MARK: The place of a sync

    private func folder(_ id: String) -> URL? { syncs?.appending(path: id, directoryHint: .isDirectory) }
    private func forgetPlace(_ id: String) { if let folder = folder(id) { try? FileManager.default.removeItem(at: folder) } }

    /// Whichever comes last, the end of a sync or the removal of its connection, takes the folder away.
    private func clean(_ id: String) async {
        if await !turns.isTaken(id), (try? stored(id)) == .some(nil) { forgetPlace(id) }
    }

    private func add(_ connector: any Connector, _ credential: Credential, _ label: String) throws -> Connection {
        let connection = Connection(connectorID: connector.id, label: label)
        try secrets.set(encoded(credential), for: SecretKey.connection(connection.id))
        do { try store.save(connection) } catch {
            try? secrets.delete(SecretKey.connection(connection.id))
            throw error
        }
        return connection
    }

    private func check(_ credential: Credential, _ connector: any Connector) async throws -> (Credential, String) {
        if let answers = credential.answers { try (connector as? any FormConnector)?.check(answers) }
        do { return (credential, try await connector.verify(token: credential.token)) }
        catch let error as ShellError where error.kind == .signInExpired {
            throw ShellError(.notAllowed, String(localized: "\(connector.name) does not accept this."), recovery: String(localized: "Check that you copied all of it, then try again."))
        }
    }

    // MARK: Browser sign-in

    /// An empty id removes the client.
    public func setOAuthClient(id: String, secret: String?, connectorID: String) throws {
        let provider = try provider(try connector(connectorID))
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines), secret = secret?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !id.isEmpty else { return try secrets.delete(SecretKey.oauthClient(connectorID)) }
        guard !provider.needsClientSecret || !secret.isEmpty else { throw ShellError(.invalid, String(localized: "This service also needs the client secret.")) }
        try secrets.set(encoded(OAuthClient(id: id, secret: secret.isEmpty ? nil : secret)), for: SecretKey.oauthClient(connectorID))
    }

    public func hasOAuthClient(connectorID: String) -> Bool { (try? oauthClient(connectorID)) != nil }

    public func redirectAddress(connectorID: String) -> String? {
        guard case .oauth(let provider) = connectors.first(where: { $0.id == connectorID })?.auth else { return nil }
        return switch provider.redirect {
        case .appScheme: appSchemeAddress
        case .loopback: "http://127.0.0.1\(LoopbackListener.path)" // Providers ignore the port here (RFC 8252).
        }
    }

    private var appSchemeAddress: String { "\(identity.urlScheme)://oauth" }

    private func provider(_ connector: any Connector) throws -> OAuthProvider {
        guard case .oauth(let provider) = connector.auth else {
            throw ShellError(.invalid, String(localized: "\(connector.name) does not use a browser sign-in."))
        }
        return provider
    }

    private func oauthClient(_ connectorID: String) throws -> OAuthClient? {
        try secrets.secret(for: SecretKey.oauthClient(connectorID)).flatMap { try? JSONDecoder().decode(OAuthClient.self, from: Data($0.utf8)) }
    }

    private func endpoint(_ connector: any Connector) throws -> TokenEndpoint {
        let provider = try provider(connector)
        guard let client = try oauthClient(connector.id) else {
            throw ShellError(.unavailable, String(localized: "Sign-in to \(connector.name) is not set up yet."), recovery: String(localized: "Add your own client ID for \(connector.name) first."))
        }
        return TokenEndpoint(provider: provider, client: client, http: ConnectorHTTP(service: connector.name, session: urlSession))
    }

    @MainActor private func browserSignIn(_ connector: any Connector, answers: [String: String]?) async throws -> (Credential, String) {
        let endpoint = try endpoint(connector), attempt = OAuthAttempt()
        let callback: URL, address: String
        switch endpoint.provider.redirect {
        case .appScheme:
            address = appSchemeAddress
            callback = try await browser(attempt.authorizeURL(endpoint.provider, client: endpoint.client, redirect: address), identity.urlScheme)
        case .loopback:
            let listener = try await LoopbackListener(state: attempt.state, appName: identity.name)
            address = "http://127.0.0.1:\(listener.port)\(LoopbackListener.path)"
            let url = attempt.authorizeURL(endpoint.provider, client: endpoint.client, redirect: address)
            // Whichever ends first: the reply arrives, or the person closes the sheet.
            callback = try await withThrowingTaskGroup(of: URL.self) { [browser, identity] group in
                group.addTask { try await browser(url, identity.urlScheme) }
                group.addTask { try await listener.callback() }
                defer { group.cancelAll() }
                return try await group.next()!
            }
        }
        var credential = try await endpoint.exchange(code: try attempt.code(from: callback, service: connector.name), attempt: attempt, redirect: address)
        credential.answers = answers
        return (credential, try await connector.verify(token: credential.token))
    }

    // MARK: Syncing

    /// Returns when the sync is done.
    public func sync(_ connection: Connection, jobID: String?) async throws {
        let id = connection.id
        // Every other problem is found inside the job, so a queued one always ends.
        let name = connectors.first { $0.id == connection.connectorID }?.name ?? connection.label
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            Task { [self] in
                await runJob(String(localized: "Sync \(name)"), jobID ?? UUID().uuidString, "sync:\(id)") { [self] progress in
                    do {
                        let summary = try await syncInTurn(id, progress)
                        done.resume()
                        return summary
                    } catch {
                        done.resume(throwing: error)
                        throw error
                    }
                }
            }
        }
    }

    private func syncInTurn(_ id: String, _ progress: @escaping JobCenter.Progress) async throws -> String {
        guard try await turns.begin(id) else {
            // Another sync of this connection was running and has just ended; its outcome is this one's too.
            guard let connection = try stored(id) else { throw Self.gone }
            if let error = connection.lastError { throw ShellError(connection.status == .expired ? .signInExpired : .failed, error) }
            return String(localized: "Already up to date.")
        }
        do {
            let summary = try await syncNow(id, progress)
            await turns.end(id, stopped: false)
            await clean(id)
            return summary
        } catch {
            await turns.end(id, stopped: error is CancellationError)
            await clean(id)
            throw error
        }
    }

    private func syncNow(_ id: String, _ progress: @escaping JobCenter.Progress) async throws -> String {
        guard let connection = try stored(id) else { throw Self.gone }
        let connector = try connector(connection.connectorID)
        // An expired sign-in stays expired until the person reconnects; trying again would only fail again.
        guard connection.status != .expired else { throw Self.expired(connector) }
        do {
            let rows = try await withCredential(connection, connector) { try await load(connection, connector, $0, progress) }
            try update(id) { $0.status = .connected; $0.lastError = nil; $0.lastSyncedAt = .now }
            return String(localized: "\(rows) rows read from \(connector.name).")
        } catch {
            if error is CancellationError || Task.isCancelled { throw CancellationError() }
            let error = ShellError.wrap(error)
            _ = try? update(id) {
                $0.lastError = ShellError.text(error)
                switch error.kind {
                case .signInExpired: $0.status = .expired
                case .offline: break // Says nothing about the connection itself.
                default: $0.status = .error
                }
            }
            throw error
        }
    }

    private func load(_ connection: Connection, _ connector: any Connector, _ credential: Credential, _ progress: @escaping JobCenter.Progress) async throws -> Int64 {
        @Sendable func renew() async throws -> String {
            guard let latest = try self.credential(connection) else { throw Self.expired(connector) }
            return try await refresh(latest, connection, connector).accessToken
        }
        let output = if let connector = connector as? any ResumableConnector, let folder = folder(connection.id) {
            try await connector.sync(token: credential.token, folder: folder, renew: credential.refreshToken == nil ? nil : renew, progress: progress)
        } else { try await connector.sync(token: credential.token, progress: progress) }
        defer { output.files.values.forEach { try? FileManager.default.removeItem(at: $0) } }
        typealias Write = (_ table: String) async throws -> TableInfo
        var writes: [String: Write] = output.tables.mapValues { rows in { [warehouse] in try await warehouse.importRows(rows, table: $0) } }
        for (source, file) in output.files { writes[source] = { [warehouse] in try await warehouse.importFile(file, table: $0) } }

        progress(nil, String(localized: "Saving…"))
        let existing = Set(try await warehouse.tables().map { $0.name.lowercased() })
        let sources = writes.keys.sorted()
        let tables = try records.withLock { _ in
            let live = Set(try store.connections().map(\.id))
            guard live.contains(connection.id) else { throw Self.gone }
            return try changeClaims { claims in sources.map { claims.claim($0, for: connection, existing: existing, liveConnections: live) } }
        }
        var rows: Int64 = 0
        for (source, table) in zip(sources, tables) {
            rows += try await writes[source]!(table).rows
            try records.withLock { _ in
                guard try TableClaims.load(store).hiddenNames.contains(table), try stored(connection.id) != nil else { return }
                try changeClaims { $0.unhide(table, connectionID: connection.id) }
            }
        }
        return rows
    }

    // MARK: Credentials

    private func credential(_ connection: Connection) throws -> Credential? {
        try secrets.secret(for: SecretKey.connection(connection.id)).flatMap { try? JSONDecoder().decode(Credential.self, from: Data($0.utf8)) }
    }

    private func withCredential<T>(_ connection: Connection, _ connector: any Connector, _ work: (Credential) async throws -> T) async throws -> T {
        guard let credential = try credential(connection) else {
            throw Self.expired(connector) // Such as after restoring a backup on another Mac.
        }
        // Without a refresh token, the sign-in is used until it ends.
        if credential.isExpired(within: credential.refreshToken == nil ? 0 : Self.refreshAhead) {
            let fresh: Credential
            do { fresh = try await refresh(credential, connection, connector) }
            catch let error as ShellError where [.offline, .unavailable].contains(error.kind) && !credential.isExpired() {
                fresh = credential // Still good for a few minutes.
            }
            return try await work(fresh)
        }
        do { return try await work(credential) }
        catch let error as ShellError where error.kind == .signInExpired && credential.refreshToken != nil {
            return try await work(try await refresh(credential, connection, connector)) // Ended earlier than the provider said. Tried once.
        }
    }

    private func refresh(_ credential: Credential, _ connection: Connection, _ connector: any Connector) async throws -> Credential {
        guard let token = credential.refreshToken else { throw Self.expired(connector) }
        let endpoint = try endpoint(connector), id = connection.id
        // One at a time for each connection. The refresh is a task of its own, so stopping one asker does not leave a new token unsaved;
        // an asker that is stopped still waits for it.
        let (task, isMine) = refreshes.withLock { running in
            if let task = running[id] { return (task, false) }
            let task = Task { [self] in
                // Another asker may have refreshed it since this one read it. A service that changes the refresh token each time refuses the old one.
                if let stored = try self.credential(connection), stored.refreshToken != token, !stored.isExpired(within: Self.refreshAhead) { return stored }
                var fresh = try await endpoint.refresh(token)
                fresh.answers = try self.credential(connection)?.answers ?? credential.answers // The person may have changed them meanwhile.
                try save(fresh, for: id) // Before its first use: the old refresh token may already be void.
                return fresh
            }
            running[id] = task
            return (task, true)
        }
        defer { if isMine { refreshes.withLock { $0[id] = nil } } }
        return try await task.value
    }

    private func save(_ credential: Credential, for id: String) throws {
        try credentials.withLock { _ in
            guard try stored(id) != nil else { throw Self.gone }
            try secrets.set(encoded(credential), for: SecretKey.connection(id))
        }
    }

    // MARK: Helpers

    private static let empty = ShellError(.invalid, String(localized: "Enter something to connect with."))
    private static let gone = ShellError(.notFound, String(localized: "This connection was removed."))
    private static func expired(_ connector: any Connector) -> ShellError {
        ShellError(.signInExpired, String(localized: "The sign-in to \(connector.name) has expired."), recovery: String(localized: "Reconnect to continue."))
    }

    private func connector(_ id: String) throws -> any Connector {
        guard let connector = connectors.first(where: { $0.id == id }) else {
            throw ShellError(.notFound, String(localized: "This app has no integration called “\(id)”."))
        }
        return connector
    }

    private func stored(_ id: String) throws -> Connection? { try store.connections().first { $0.id == id } }

    /// Changes the stored copy, so a setting the person changed during a sync is kept. Nil when the connection is gone.
    @discardableResult private func update(_ id: String, _ change: (inout Connection) -> Void) throws -> Connection? {
        try records.withLock { _ in
            guard var connection = try stored(id) else { return nil }
            change(&connection)
            try store.save(connection)
            return connection
        }
    }

    /// Only while `records` is held.
    private func changeClaims<T>(_ change: (inout TableClaims) -> T) throws -> T {
        var claims = try TableClaims.load(store)
        let result = change(&claims)
        try claims.save(store)
        return result
    }

    private func encoded(_ value: some Encodable) throws -> String { String(decoding: try JSONEncoder().encode(value), as: UTF8.self) }
}

/// One sync per connection at a time.
actor SyncTurns {
    /// What each sync that waits for a running one is told when that ends: whether it was stopped.
    private var waiting: [String: [UUID: CheckedContinuation<Bool, any Error>]] = [:]

    /// True when it is the caller's turn. False, after waiting for it to end, when another sync was running.
    func begin(_ id: String) async throws -> Bool {
        guard waiting[id] != nil else { waiting[id] = [:]; return true }
        let key = UUID()
        let isMine = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Bool, any Error>) in
                if Task.isCancelled { waiter.resume(throwing: CancellationError()) } else { waiting[id]?[key] = waiter }
            }
        } onCancel: { Task { await self.leave(id, key) } }
        // Stopped just as it got the turn, so the next one has it.
        if isMine, Task.isCancelled { end(id, stopped: true); throw CancellationError() }
        return isMine
    }

    /// A stopped sync fetched nothing, so one of those that waited takes its place and the others go on waiting.
    func end(_ id: String, stopped: Bool) {
        if stopped, let next = waiting[id]?.first { waiting[id]?[next.key] = nil; next.value.resume(returning: true); return }
        waiting.removeValue(forKey: id)?.values.forEach { $0.resume(returning: false) }
    }

    func isTaken(_ id: String) -> Bool { waiting[id] != nil }

    private func leave(_ id: String, _ key: UUID) { waiting[id]?.removeValue(forKey: key)?.resume(throwing: CancellationError()) }
}
