import Foundation
import Observation
import ShellCore

/// Which program is the engine, and how patiently it is started and watched.
public struct EngineConfiguration: Sendable {
    /// Inside the app bundle, such as `Contents/Helpers/engine`.
    public var executable: URL
    public var arguments: [String]
    /// Added to the few variables the engine gets. It does not inherit the app's whole environment.
    public var environment: [String: String]
    /// `AppPaths.engineSocket`.
    public var socket: URL
    /// The version `hello` must answer with. Nil accepts any.
    public var expectedVersion: String?
    public var startTimeout: Duration = .seconds(10)
    public var healthInterval: Duration = .seconds(15)
    public var healthTimeout: Duration = .seconds(5)
    /// Doubles after each failed try, up to 30 seconds.
    public var firstRestartDelay: Duration = .seconds(1)
    /// Tries in a row before giving up.
    public var restartLimit = 5
    /// After running this long, earlier failures no longer count.
    public var stableAfter: Duration = .seconds(60)

    public init(executable: URL, arguments: [String] = [], environment: [String: String] = [:], socket: URL, expectedVersion: String? = nil) {
        self.executable = executable; self.arguments = arguments; self.environment = environment
        self.socket = socket; self.expectedVersion = expectedVersion
    }
}

/// What the engine is doing now.
public enum EngineState: Sendable, Equatable {
    case stopped, starting, running(version: String), restarting(attempt: Int), failed(ShellError)
    public var isRunning: Bool { if case .running = self { true } else { false } }
}

/// Runs a separate program, in any language, as the app's background engine, and talks to it.
///
/// What the engine has to do:
/// 1. Read one line from standard input: the token for this launch.
/// 2. Listen on the Unix socket named by `SHELL_ENGINE_SOCKET`. No network port.
/// 3. Speak JSON-RPC 2.0, one message per line. The first request on a connection is `hello` with `{"token": "..."}`; answer
///    `{"version": "1.2.3"}`, or close the connection when the token is wrong.
/// 4. Answer `health` with anything, and exit after answering `shutdown`.
/// 5. Exit when standard input ends: the app has gone, even if it crashed.
///
/// A message without an id is a notification for `onNotification`. Output on stdout and stderr goes to the app's log, marked private.
@MainActor @Observable public final class EngineClient {
    public private(set) var state: EngineState = .stopped
    @ObservationIgnored public var onNotification: ((_ method: String, _ params: JSONValue) -> Void)?

    @ObservationIgnored private let configuration: EngineConfiguration
    @ObservationIgnored private var link: EngineLink?
    @ObservationIgnored private var child: EngineProcess?
    @ObservationIgnored private var supervisor: Task<Void, Never>?
    /// How long an engine gets to end before it is killed.
    @ObservationIgnored private var patience = EngineClient.longestPatience
    private static let longestPatience: Duration = .seconds(8)

    public init(_ configuration: EngineConfiguration) { self.configuration = configuration }

    /// Starts the engine and keeps it running. Also the "Try Again" action after `.failed`.
    public func start() {
        guard supervisor == nil else { return }
        patience = Self.longestPatience
        state = .starting
        supervisor = Task { await supervise() }
    }

    /// Asks the engine to finish, and kills it when it has not ended within about `limit`. Wait for this before the app quits, with a
    /// limit below the time that quitting may take. Safe to call at any moment, also when it is stopped or stopping already.
    public func stop(within limit: Duration = .seconds(8)) async {
        guard let supervisor else { state = .stopped; return }
        patience = min(patience, limit)
        if let link { _ = try? await link.call("shutdown", [:], timeout: limit * 3 / 8) }
        supervisor.cancel()
        await supervisor.value
        if self.supervisor == supervisor { self.supervisor = nil; state = .stopped }
    }

    public func call(_ method: String, _ params: JSONValue = [:], timeout: Duration = .seconds(30)) async throws -> JSONValue {
        guard let link else {
            throw ShellError(.unavailable, String(localized: "The background engine is not running."))
        }
        return try await link.call(method, params, timeout: timeout)
    }

    public func call<Params: Encodable, Result: Decodable>(_ method: String, _ params: Params, as type: Result.Type,
                                                           timeout: Duration = .seconds(30)) async throws -> Result {
        let params = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(params))
        return try JSONDecoder().decode(type, from: JSONEncoder().encode(try await call(method, params, timeout: timeout)))
    }

    // MARK: Keeping it running

    /// A problem another try would not fix.
    private struct Unfixable: Error { var error: ShellError }

    private func supervise() async {
        let log = ShellLog.logger("engine")
        var attempt = 0
        while !Task.isCancelled {
            let began = ContinuousClock.now
            var reason: ShellError
            do {
                try await runOnce()
                reason = ShellError(.unavailable, String(localized: "The background engine stopped."))
            } catch let problem as Unfixable {
                if !Task.isCancelled { supervisor = nil; state = .failed(problem.error) }
                return
            } catch { reason = ShellError.wrap(error) }
            if Task.isCancelled { return }
            if ContinuousClock.now - began >= configuration.stableAfter { attempt = 0 }
            attempt += 1
            log.error("Engine ended, try \(attempt): \(reason.message, privacy: .public)")
            guard attempt <= configuration.restartLimit else {
                supervisor = nil
                reason.recovery = String(localized: "Try again, or send feedback with diagnostics.")
                state = .failed(reason)
                return
            }
            state = .restarting(attempt: attempt)
            let delay = min(configuration.firstRestartDelay * (1 << min(attempt - 1, 10)), .seconds(30))
            try? await Task.sleep(for: delay)
        }
    }

    /// One life of the engine: launch, connect, check, then watch until it ends.
    private func runOnce() async throws {
        let child = try launch()
        self.child = child
        do {
            let link = try await connect(to: child)
            defer { link.close(); self.link = nil }
            let hello = try await link.call("hello", ["token": .string(child.token)], timeout: configuration.startTimeout)
            let version = hello["version"]?.stringValue ?? ""
            if let expected = configuration.expectedVersion, version != expected {
                throw Unfixable(error: ShellError(.invalid, String(localized: "The background engine has a different version than the app."),
                                                  recovery: String(localized: "Install the app again.")))
            }
            try Task.checkCancellation()
            self.link = link
            state = .running(version: version)
            try await watch(link)
        } catch {
            await child.end(within: patience)
            throw error
        }
        await child.end(within: patience)
    }

    private func launch() throws -> EngineProcess {
        let path = configuration.socket.path(percentEncoded: false)
        guard path.utf8.count <= EngineLink.longestPath else {
            throw Unfixable(error: ShellError(.invalid, String(localized: "The data folder’s path is too long for the background engine.")))
        }
        guard FileManager.default.isExecutableFile(atPath: configuration.executable.path(percentEncoded: false)) else {
            throw Unfixable(error: ShellError(.notFound, String(localized: "The background engine is missing."), recovery: String(localized: "Install the app again.")))
        }
        // An engine from an earlier launch may have left its socket, or still hold it.
        unlink(path)
        return try EngineProcess(configuration)
    }

    private func connect(to child: EngineProcess) async throws -> EngineLink {
        let deadline = ContinuousClock.now + configuration.startTimeout
        while child.isRunning, ContinuousClock.now < deadline {
            let link = EngineLink(path: configuration.socket.path(percentEncoded: false)) { [weak self] method, params in
                Task { @MainActor in self?.onNotification?(method, params) }
            }
            if let link { return link }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw ShellError(.unavailable, child.isRunning ? String(localized: "The background engine did not answer.")
                                                       : String(localized: "The background engine stopped while starting."))
    }

    /// Returns when the connection ends; throws when a health check fails.
    private func watch(_ link: EngineLink) async throws {
        let (interval, timeout) = (configuration.healthInterval, configuration.healthTimeout)
        let checks = Task {
            while true {
                try await Task.sleep(for: interval)
                do { _ = try await link.call("health", [:], timeout: timeout) } catch { link.close(); throw error }
            }
        }
        await withTaskCancellationHandler { await link.waitUntilClosed() } onCancel: { link.close() }
        checks.cancel()
        try Task.checkCancellation()
        if case .failure(let error) = await checks.result, !(error is CancellationError) { throw error }
    }
}

/// The child process and its pipes.
@MainActor private final class EngineProcess {
    /// Proves to the engine that a caller is the app that launched it. New each launch, and only ever sent over the pipe.
    let token = (0..<32).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
    private let process = Process()
    private let input = Pipe()

    var isRunning: Bool { process.isRunning }

    init(_ configuration: EngineConfiguration) throws {
        process.executableURL = configuration.executable
        process.arguments = configuration.arguments
        let inherited = ProcessInfo.processInfo.environment.filter { ["PATH", "HOME", "TMPDIR", "USER", "LANG"].contains($0.key) }
        process.environment = inherited.merging(configuration.environment) { $1 }
            .merging(["SHELL_ENGINE_SOCKET": configuration.socket.path(percentEncoded: false)]) { $1 }
        process.standardInput = input
        let output = Pipe()
        process.standardOutput = output; process.standardError = output
        let log = ShellLog.logger("engine")
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            log.info("\(String(decoding: data, as: UTF8.self), privacy: .private)")
        }
        // Writing to an engine that ended at once must not end the app.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        try? input.fileHandleForWriting.write(contentsOf: Data((token + "\n").utf8))
    }

    /// Closing standard input asks nicely; the signals make sure. Not cancellable, so it always finishes the job.
    func end(within limit: Duration) async {
        try? input.fileHandleForWriting.close()
        if await exits(within: limit * 3 / 8) { return }
        process.terminate()
        if await exits(within: limit / 4) { return }
        kill(process.processIdentifier, SIGKILL)
        process.waitUntilExit()
    }

    private func exits(within limit: Duration) async -> Bool {
        let end = ContinuousClock.now + limit
        while process.isRunning, ContinuousClock.now < end {
            await Task.detached { try? await Task.sleep(for: .milliseconds(50)) }.value
        }
        return !process.isRunning
    }
}
