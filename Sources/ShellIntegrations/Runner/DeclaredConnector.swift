import CryptoKit
import Foundation
import ShellCore
import Synchronization

/// A connector that can go on from where its last sync stopped.
public protocol ResumableConnector: Connector {
    /// `folder` belongs to one connection; the connector keeps its place and rows there. Delete it with the connection.
    /// `renew` gives a new access token when the one in `token` ends during the sync. Nil when there is no way to get one.
    func sync(token: String, folder: URL, renew: RenewToken?, progress: @escaping @Sendable (Double?, String) -> Void) async throws -> SyncOutput
    /// Somebody signed in again, perhaps with another account, whose rows don't go with those in `folder`.
    func signedInAgain(folder: URL)
}

public typealias RenewToken = @Sendable () async throws -> String

extension ResumableConnector {
    public func signedInAgain(folder: URL) { try? FileManager.default.removeItem(at: folder) }
}

/// A connector described by a file instead of code.
public struct DeclaredConnector: FormConnector, ResumableConnector {
    /// Where the description came from.
    public struct Origin: Sendable, Hashable { public var name: String, version: String, licence: String }

    let file: ConnectorFile
    var transport = Transport.web, pace = Pace()
    public var limits = SyncLimits()
    private let templates = Templates()

    init(_ file: ConnectorFile) { self.file = file }

    public var id: String { file.id }
    public var name: String { file.name }
    public var summary: String { translated(file.summary) }
    public var symbol: String { file.category.symbol }
    public var category: ConnectorCategory { file.category }
    public var status: ConnectorStatus? { file.status }
    public var origin: Origin { Origin(name: file.source.from, version: file.source.version, licence: file.source.licence) }
    /// The hosts it may talk to, as the file writes them.
    public var hosts: [String] { file.hosts }

    public var helpURL: URL? {
        if let register = file.oauth?.register { return register }
        guard let help = file.fields.first(where: { $0.kind == .secret })?.help, let found = help.firstMatch(of: /https:\/\/[^\s,)]+/) else { return nil }
        return URL(string: found.0.trimmingCharacters(in: [".", ":"]))
    }

    /// The token is `ConnectorForm.token(…)`, or the bare key when the form has one question without a standard answer.
    public var auth: ConnectorAuth {
        if let oauth = file.oauth {
            return .oauth(OAuthProvider(authorizeURL: oauth.authorize, tokenURL: oauth.token, scopes: oauth.scopes, needsClientSecret: oauth.secret, registerURL: oauth.register, redirect: .loopback,
                                        usesBasicClient: oauth.basic == true))
        }
        let field = file.fields.singleQuestion ?? file.fields.first { $0.kind == .secret }
        return .token(label: field?.shownLabel ?? String(localized: "Key"), help: field?.help.map(translated) ?? "", helpURL: helpURL)
    }

    /// The setup form: the file's questions, then which tables to read.
    public var fields: [ConnectorField] {
        var fields = file.fields.map { field in
            ConnectorField(key: field.key, label: field.shownLabel, help: field.help.map(translated) ?? "", placeholder: field.placeholder ?? "", kind: field.kind, isRequired: field.required != false,
                           defaultValue: field.default.flatMap { try? templates.render($0, ["now": .string(Moment.rfc3339(pace.now()))]) },
                           options: (field.options ?? []).map { .init(value: $0.value, label: translated($0.label)) }, allowsOther: field.allowCustom == true)
        }
        if file.streams.allSatisfy({ $0.forEachTableIn == nil }) {
            fields.append(ConnectorField(key: Settings.tables, label: String(localized: "Tables"), help: String(localized: "What to read. Fewer tables make a faster sync."), placeholder: "", kind: .list,
                                         isRequired: false, defaultValue: file.streams.filter { $0.default != false }.map(\.name).joined(separator: ","),
                                         options: file.streams.map { .init(value: $0.name, label: translated($0.title)) }, allowsOther: false))
        }
        return fields
    }

    public func check(_ answers: [String: String]) throws {
        _ = try Settings(file, token: ConnectorForm.token(answers, accessToken: file.auth.type == .oauth ? "-" : nil), now: pace.now(), templates: templates)
    }

    public func verify(token: String) async throws -> String {
        let reader = try await reader(token, renew: nil, progress: { _, _ in })
        do { return try await reader.check() } catch { throw await reader.explained(error, nil) }
    }

    /// Reads everything from the start.
    public func sync(token: String, progress: @escaping @Sendable (Double?, String) -> Void) async throws -> SyncOutput {
        let folder = FileManager.default.temporaryDirectory.appending(path: "sync-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        return try await sync(token, folder, isKept: false, nil, progress)
    }

    public func sync(token: String, folder: URL, renew: RenewToken?, progress: @escaping @Sendable (Double?, String) -> Void) async throws -> SyncOutput {
        try await sync(token, folder, isKept: true, renew, progress)
    }

    /// The next sync looks at whose account it is.
    public func signedInAgain(folder: URL) {
        guard var state = SyncState.read(folder) else { return }
        state.key = ""; state.isNewSignIn = true
        do { try state.save(folder) } catch { try? FileManager.default.removeItem(at: folder) }
    }

    private func sync(_ token: String, _ folder: URL, isKept: Bool, _ renew: RenewToken?, _ progress: @escaping @Sendable (Double?, String) -> Void) async throws -> SyncOutput {
        let reader = try await reader(token, renew: renew, progress: progress), files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        func fingerprint(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined() }
        // A table that keeps a reading for each day can't read the days before again. It only ends with another account.
        let history = Set(file.streams.filter { $0.keepUnlisted == true }.map(\.table))
        // A row's place depends on the answers, so other answers start again.
        let settings = fingerprint(Value.object(reader.settings.given).json)
        var state = SyncState.read(folder) ?? SyncState(settings: settings)
        if state.settings != settings { state.settings = settings; state.startAgain(except: history) }
        let key = fingerprint(state.salt + Value.array(reader.settings.hidden.sorted().map(Value.string)).json)
        if isKept, state.key != key {
            let account: String?
            do { account = try await reader.account().map { fingerprint(state.salt + $0) } } catch { throw await reader.explained(error, nil) }
            if account == nil || state.account == nil {
                // A browser sign-in has a new token every hour, so there only a new sign-in counts.
                if file.auth.type != .oauth || state.isNewSignIn == true { state.startAgain(except: history) }
            } else if account != state.account { state.startAgain() }
            state.key = key; state.account = account ?? state.account; state.isNewSignIn = nil
        }
        let used = Set(state.tables.values.flatMap { [$0.file, $0.file + ".keys"] })
        for name in try files.contentsOfDirectory(atPath: folder.path) where name.contains(".ndjson") && !used.contains(name) { try? files.removeItem(at: folder.appending(path: name)) }
        var output = SyncOutput()
        do {
            for (table, file) in try await reader.read(into: folder, state: &state) {
                guard let file else { output.tables[table] = []; continue }
                let copy = files.temporaryDirectory.appending(path: "\(table)-\(UUID().uuidString).ndjson")
                try files.copyItem(at: folder.appending(path: file), to: copy)
                output.files[table] = copy
            }
        } catch {
            output.files.values.forEach { try? files.removeItem(at: $0) }
            throw error
        }
        return output
    }

    /// Everything ready for the first request, with the answers the service itself can give filled in.
    private func reader(_ token: String, renew: RenewToken?, progress: @escaping @Sendable (Double?, String) -> Void) async throws -> Reader {
        let now = pace.now()
        var settings = try Settings(file, token: token, now: now, templates: templates)
        func make() throws -> Reader {
            let names: [String: Value]
            do { names = try Reader.names(file, settings, now: now, templates: templates) }
            catch { throw ShellError(.invalid, String(localized: "One of the answers for \(file.name) does not fit."), recovery: String(localized: "Check the answers in the setup form.")) }
            let gateway = try Gateway(file, settings, names: names, templates: templates, transport: transport, pace: pace, limits: limits, renew: renew)
            return Reader(file: file, settings: settings, templates: templates, gateway: gateway, names: names, now: now, limits: limits, progress: progress)
        }
        for field in file.fields {
            guard let choices = field.choices, settings.config[field.key] == .string("") else { continue }
            let reader = try make()
            do { settings.config[field.key] = .string(try await Reader.choose(field, choices, reader)) } catch { throw await reader.explained(error, nil) }
        }
        return try make()
    }
}

/// The connectors that come as files, in Resources/Connectors. The folder starts empty.
public enum ConnectorCatalog {
    /// By name. Files are read once, side by side, because the app waits for them when it starts.
    public static let all: [DeclaredConnector] = {
        let files = Self.files, found = Mutex<[DeclaredConnector]>([])
        DispatchQueue.concurrentPerform(iterations: files.count) { index in
            if let connector = try? read(files[index]) { found.withLock { $0.append(connector) } }
        }
        return found.withLock { $0 }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }()

    public static func connector(_ id: String) -> DeclaredConnector? { all.first { $0.id == id } }

    static func read(_ url: URL) throws -> DeclaredConnector { DeclaredConnector(try ConnectorFile.read(Data(contentsOf: url))) }

    static var isFound: Bool { folder != nil }
    static var files: [URL] {
        guard let folder else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }
    }

    /// The package's resource bundle, wherever the app or a test keeps it. Not `Bundle.module`, which stops the app when the bundle is missing.
    private static let folder: URL? = {
        final class Here {}
        let name = "ShellIntegrations.bundle", main = Bundle.main, here = Bundle(for: Here.self)
        let places = [main.resourceURL, main.bundleURL, main.executableURL?.deletingLastPathComponent(), here.resourceURL, here.bundleURL.deletingLastPathComponent()].compactMap(\.self)
        for place in places {
            let bundles = ((try? FileManager.default.contentsOfDirectory(at: place.resolvingSymlinksInPath(), includingPropertiesForKeys: nil)) ?? []).filter { $0.lastPathComponent.hasSuffix("_" + name) }
            for bundle in bundles {
                if let found = Bundle(url: bundle)?.resourceURL?.appending(path: "Connectors"), FileManager.default.fileExists(atPath: found.path) { return found }
            }
        }
        return nil
    }()
}
