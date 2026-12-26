import Foundation
import ShellCore
@testable import ShellEngine
import Testing

/// Runs a real child process: a small Python engine that follows the contract on `EngineClient`.
@MainActor @Suite(.serialized) struct ShellEngineTests {
    static let script = #"""
    #!/usr/bin/env python3
    import json, os, signal, socket, sys, threading, time
    mode = sys.argv[1]
    folder = os.path.dirname(os.environ["SHELL_ENGINE_SOCKET"])
    with open(os.path.join(folder, "launches"), "a") as f: f.write(f"{os.getpid()}\n")
    token = sys.stdin.readline().strip()
    if mode == "dies": sys.exit(3)
    def watch_parent():
        sys.stdin.read()
        if mode != "stubborn": os._exit(0)
    threading.Thread(target=watch_parent, daemon=True).start()
    if mode == "stubborn": signal.signal(signal.SIGTERM, signal.SIG_IGN)
    listener = socket.socket(socket.AF_UNIX)
    listener.bind(os.environ["SHELL_ENGINE_SOCKET"]); listener.listen()
    connection, _ = listener.accept()
    # Two files: one for both ways drops lines it has read ahead when it writes.
    lines = connection.makefile("r")
    def send(message): connection.sendall((json.dumps(message) + "\n").encode())
    for line in lines:
        request = json.loads(line); method = request["method"]; params = request.get("params") or {}; result = True; error = None
        if method == "hello":
            if params["token"] != token or len(token) != 64: sys.exit(1)
            result = {"version": "1.2.3"}
        elif method == "health" and mode == "hangs": continue
        elif method == "add": result = params["a"] + params["b"]
        elif method == "environment": result = sorted(os.environ)
        elif method == "slow": continue
        elif method == "crash": os._exit(9)
        elif method == "announce": send({"jsonrpc": "2.0", "method": "progress", "params": {"done": 3}})
        elif method not in ("health", "shutdown"): error = {"code": -32601, "message": "No such method"}
        if mode == "stubborn" and method == "shutdown": continue
        send({"jsonrpc": "2.0", "id": request["id"], **({"error": error} if error else {"result": result})})
        if method == "shutdown": break
    if mode == "stubborn": time.sleep(60)
    """#

    let folder: URL

    init() throws {
        // Short, because a socket path has a limit of 103 bytes.
        folder = URL(filePath: "/tmp/se-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(Self.script.utf8).write(to: folder.appending(path: "engine.py"))
    }

    func client(_ mode: String = "good", _ change: (inout EngineConfiguration) -> Void = { _ in }) -> EngineClient {
        var configuration = EngineConfiguration(executable: URL(filePath: "/usr/bin/python3"),
                                                arguments: [folder.appending(path: "engine.py").path, mode],
                                                socket: folder.appending(path: "engine.sock"), expectedVersion: "1.2.3")
        configuration.firstRestartDelay = .milliseconds(20)
        change(&configuration)
        return EngineClient(configuration)
    }

    var launches: [pid_t] {
        ((try? String(contentsOf: folder.appending(path: "launches"), encoding: .utf8)) ?? "").split(separator: "\n").compactMap { pid_t($0) }
    }

    func wait(_ what: Comment, seconds: Double = 20, until condition: () -> Bool) async throws {
        let deadline = Date(timeIntervalSinceNow: seconds)
        while !condition() {
            guard Date.now < deadline else { Issue.record(what); return }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func finish(_ engine: EngineClient) async {
        await engine.stop()
        #expect(engine.state == .stopped)
        for pid in launches { #expect(kill(pid, 0) != 0, "process \(pid) is still running") }
        try? FileManager.default.removeItem(at: folder)
    }

    @Test func callsNotificationsAndErrors() async throws {
        let engine = client { $0.environment = ["ENGINE_EXTRA": "yes"] }
        var progress: JSONValue?
        engine.onNotification = { if $0 == "progress" { progress = $1 } }
        await #expect(throws: ShellError.self) { try await engine.call("add", ["a": 1, "b": 2]) }
        engine.start()
        try await wait("starts") { engine.state == .running(version: "1.2.3") }

        #expect(try await engine.call("add", ["a": 2, "b": 3]) == 5)
        #expect(try await engine.call("add", ["a": 2, "b": 3], as: Int.self) == 5)
        // Many at once: each answer has to reach its own caller.
        try await withThrowingTaskGroup(of: Bool.self) { group in
            for i in 0..<50 { group.addTask { try await engine.call("add", ["a": i, "b": 1], as: Int.self) == i + 1 } }
            for try await right in group { #expect(right) }
        }
        _ = try await engine.call("announce")
        try await wait("notification") { progress == ["done": 3] }
        await #expect(throws: ShellError(.failed, "No such method")) { try await engine.call("nonsense") }
        await #expect(throws: ShellError.self) { try await engine.call("slow", timeout: .milliseconds(100)) }
        let environment = try await engine.call("environment", [:] as [String: String], as: [String].self)
        #expect(environment.contains("ENGINE_EXTRA") && !environment.contains { $0.localizedCaseInsensitiveContains("token") })
        await finish(engine)
    }

    @Test func restartsAfterACrash() async throws {
        let engine = client()
        engine.start()
        try await wait("starts") { engine.state.isRunning }
        await #expect(throws: ShellError.self) { try await engine.call("crash") }
        try await wait("restarts") { launches.count == 2 && engine.state.isRunning }
        #expect(try await engine.call("add", ["a": 1, "b": 1]) == 2)
        await finish(engine)
    }

    @Test func restartsWhenHealthChecksGoUnanswered() async throws {
        let engine = client("hangs") { $0.healthInterval = .milliseconds(50); $0.healthTimeout = .milliseconds(100) }
        engine.start()
        try await wait("restarts") { launches.count >= 2 }
        await finish(engine)
    }

    @Test func givesUpAfterTheLimitAndCanTryAgain() async throws {
        let engine = client("dies") { $0.restartLimit = 2 }
        engine.start()
        try await wait("gives up") { if case .failed = engine.state { true } else { false } }
        #expect(launches.count == 3)
        engine.start()
        #expect(engine.state == .starting)
        try await wait("tries again") { launches.count > 3 }
        await finish(engine)
    }

    @Test func refusesAnotherVersionAndAMissingFile() async throws {
        let other = client { $0.expectedVersion = "2.0.0" }
        other.start()
        try await wait("refuses") { if case .failed(let error) = other.state { error.kind == .invalid } else { false } }
        #expect(launches.count == 1)
        let missing = client { $0.executable = folder.appending(path: "nothing") }
        missing.start()
        try await wait("missing") { if case .failed(let error) = missing.state { error.kind == .notFound } else { false } }
        await finish(other)
    }

    @Test(.timeLimit(.minutes(1))) func endsAnEngineThatIgnoresEverything() async throws {
        let engine = client("stubborn")
        engine.start()
        try await wait("starts") { engine.state.isRunning }
        await finish(engine)
    }

    @Test(.timeLimit(.minutes(1))) func stoppingKeepsToTheTimeAQuitAllows() async throws {
        let engine = client("stubborn")
        await engine.stop(within: .seconds(1)) // before it ever ran
        engine.start()
        try await wait("starts") { engine.state.isRunning }
        let began = ContinuousClock.now
        async let other: Void = engine.stop(within: .seconds(2))
        await engine.stop(within: .seconds(2))
        await other
        #expect(ContinuousClock.now - began < .seconds(3.5))
        await finish(engine)
    }

    @Test(.timeLimit(.minutes(1))) func closingLateLeavesOtherSocketsAlone() async throws {
        let path = folder.appending(path: "link.sock").path
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(listener); try? FileManager.default.removeItem(at: folder) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        #expect(bound == 0 && listen(listener, 1) == 0)
        let link = try #require(EngineLink(path: path) { _, _ in })
        close(accept(listener, nil, nil)) // the engine crashes
        await link.waitUntilClosed()
        try await Task.sleep(for: .milliseconds(200))
        // One of these gets the number the link had.
        let pairs = (0..<50).map { _ in var pair: [Int32] = [0, 0]; socketpair(AF_UNIX, SOCK_STREAM, 0, &pair); return pair }
        defer { pairs.joined().forEach { close($0) } }
        link.close()
        for pair in pairs { #expect(pair[0] > 0 && send(pair[0], "x", 1, 0) == 1 && send(pair[1], "x", 1, 0) == 1) }
    }
}
