import CryptoKit
import Foundation
import OSLog
import Synchronization

/// Who the app is. One value per app, shared by the app and its MCP helper.
public struct AppIdentity: Sendable, Equatable {
    public var name: String
    public var bundleID: String
    /// Deep links: `starter://projects/2`.
    public var urlScheme: String
    public var version: String
    public var build: String
    public var helpURL: URL?
    public var feedbackURL: URL?
    /// Where usage statistics and crash reports go. Nil means nothing is ever sent.
    public var telemetryURL: URL?

    public init(name: String, bundleID: String, urlScheme: String, version: String, build: String,
                helpURL: URL? = nil, feedbackURL: URL? = nil, telemetryURL: URL? = nil) {
        self.name = name; self.bundleID = bundleID; self.urlScheme = urlScheme
        self.version = version; self.build = build
        self.helpURL = helpURL; self.feedbackURL = feedbackURL; self.telemetryURL = telemetryURL
    }

    /// Version and build from the running bundle; `0.0.0` when it runs outside one.
    public static func versionInfo(_ bundle: Bundle = .main) -> (version: String, build: String) {
        let info = bundle.infoDictionary ?? [:]
        return (info["CFBundleShortVersionString"] as? String ?? "0.0.0", info["CFBundleVersion"] as? String ?? "0")
    }
}

/// Where the app keeps its files. `SHELL_DATA_DIR` moves everything, so a preview or test build never touches real data.
public struct AppPaths: Sendable, Equatable {
    public static let overrideVariable = "SHELL_DATA_DIR"
    public let root: URL
    /// True when `SHELL_DATA_DIR` is set.
    public let isIsolated: Bool

    public init(root: URL, isIsolated: Bool = false) { self.root = root; self.isIsolated = isIsolated }

    public init(identity: AppIdentity, environment: [String: String] = ProcessInfo.processInfo.environment) {
        if let path = environment[Self.overrideVariable], !path.isEmpty {
            self.init(root: URL(filePath: path, directoryHint: .isDirectory), isIsolated: true)
        } else {
            self.init(root: URL.applicationSupportDirectory.appending(path: identity.bundleID, directoryHint: .isDirectory))
        }
    }

    public var database: URL { root.appending(path: "app.sqlite") }
    public var warehouse: URL { root.appending(path: "warehouse.duckdb") }
    public var backups: URL { root.appending(path: "Backups", directoryHint: .isDirectory) }
    public var crashReports: URL { root.appending(path: "Crash Reports", directoryHint: .isDirectory) }
    /// A Unix socket's path has at most 103 bytes. When the data folder's is too long for that, the socket goes in this account's
    /// own temporary folder, under a name that belongs to this data folder.
    public var engineSocket: URL {
        let url = root.appending(path: "engine.sock")
        guard url.path(percentEncoded: false).utf8.count > 103 else { return url }
        let name = SHA256.hash(data: Data(root.standardizedFileURL.path.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        return FileManager.default.temporaryDirectory.appending(path: "engine-\(name).sock")
    }
    /// Photos in notes and other files the app keeps. Records name them as `files/<name>`.
    public var files: URL { root.appending(path: "files", directoryHint: .isDirectory) }
    /// The debug build's test channel.
    public var agentSocket: URL { root.appending(path: "agent.sock") }
    public var telemetry: URL { root.appending(path: "Telemetry", directoryHint: .isDirectory) }
    /// Present and locked while the app runs. See `AppPresence`.
    public var presenceLock: URL { root.appending(path: "app.lock") }

    public func createDirectories() throws {
        for url in [root, backups, crashReports] {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
    }
}

/// Lets the MCP helper know whether the app is open: the app holds an exclusive lock on a file while it runs.
public final class AppPresence: @unchecked Sendable { // Holds only a file descriptor that never changes.
    private let descriptor: Int32

    /// Takes the lock. Nil when another copy of the app already holds it.
    public convenience init?(paths: AppPaths) {
        guard let fd = try? Self.lock(paths) else { return nil }
        self.init(descriptor: fd)
    }

    private init(descriptor: Int32) { self.descriptor = descriptor }

    /// Takes the lock before anything opens the data folder, and keeps trying for `patience`, because a helper that asks whether the
    /// app is open holds it for a moment. Nil means another copy of the app is running: do not open the store. Throws when the lock
    /// file cannot be opened. Keep the value for as long as the app runs. Only the app calls this, never the helper.
    public static func claim(paths: AppPaths, patience: Duration = .seconds(1)) throws -> AppPresence? {
        try paths.createDirectories()
        let end = ContinuousClock.now + patience
        while true {
            if let fd = try lock(paths) { return AppPresence(descriptor: fd) }
            guard ContinuousClock.now < end else { return nil }
            usleep(50_000)
        }
    }

    /// Nil when someone else holds it.
    private static func lock(_ paths: AppPaths) throws -> Int32? {
        let fd = open(paths.presenceLock.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { return fd }
        let reason = errno
        close(fd)
        guard reason == EWOULDBLOCK || reason == EINTR else { throw POSIXError(POSIXErrorCode(rawValue: reason) ?? .EIO) }
        return nil
    }

    deinit { flock(descriptor, LOCK_UN); close(descriptor) }

    public static func isAppOpen(paths: AppPaths) -> Bool {
        let fd = open(paths.presenceLock.path, O_RDWR | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        guard flock(fd, LOCK_SH | LOCK_NB) == 0 else { return true }
        flock(fd, LOCK_UN)
        return false
    }
}

/// The one logging setup. Never log secrets, tokens or record contents; mark other values `privacy: .public` on purpose.
public enum ShellLog {
    private static let subsystem = Mutex("mac-app-boilerplate")
    /// Call once at launch, before anything logs.
    public static func configure(identity: AppIdentity) { subsystem.withLock { $0 = identity.bundleID } }
    public static func logger(_ category: String) -> Logger { Logger(subsystem: currentSubsystem, category: category) }
    public static var currentSubsystem: String { subsystem.withLock { $0 } }
}

/// An error a person can act on: what happened, and what to do about it.
public struct ShellError: LocalizedError, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case offline, signInExpired, notAllowed, notFound, invalid, unavailable, failed }
    public var kind: Kind
    public var message: String
    public var recovery: String?
    public init(_ kind: Kind, _ message: String, recovery: String? = nil) {
        self.kind = kind; self.message = message; self.recovery = recovery
    }
    public var errorDescription: String? { message }
    public var recoverySuggestion: String? { recovery }

    /// Any error as a `ShellError`; a lost connection becomes `.offline`.
    public static func wrap(_ error: any Error) -> ShellError {
        if let error = error as? ShellError { return error }
        if let error = error as? URLError,
           [.notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .timedOut].contains(error.code) {
            return ShellError(.offline, String(localized: "You’re offline."), recovery: String(localized: "Check your connection, then try again."))
        }
        return ShellError(.failed, error.localizedDescription)
    }

    /// What happened and what to do about it, as one text.
    public static func text(_ error: any Error) -> String {
        let error = wrap(error)
        return [error.message, error.recovery].compactMap(\.self).joined(separator: " ")
    }
}
