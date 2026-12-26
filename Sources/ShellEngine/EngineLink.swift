import Foundation
import ShellCore
import Synchronization

/// One open connection to the engine: JSON-RPC 2.0, one message per line, over a Unix socket.
final class EngineLink: Sendable {
    private struct State {
        var pending: [Int: CheckedContinuation<JSONValue, any Error>] = [:]
        var nextID = 1
        var isClosed = false
        var closeWaiters: [CheckedContinuation<Void, Never>] = []
    }
    private let state = Mutex(State())
    private let descriptor: Int32
    private let writing = DispatchQueue(label: "engine-link.write")
    private let onNotification: @Sendable (String, JSONValue) -> Void

    static let longestPath = MemoryLayout.size(ofValue: sockaddr_un().sun_path) - 1

    /// Nil when nothing listens at `path` yet.
    init?(path: String, onNotification: @escaping @Sendable (String, JSONValue) -> Void) {
        var address = sockaddr_un()
        guard path.utf8.count <= Self.longestPath else { return nil }
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else { Darwin.close(fd); return nil }
        descriptor = fd
        self.onNotification = onNotification
        // Holds the link until the socket ends; `close()` ends it.
        Thread.detachNewThread { self.readUntilClosed() }
    }

    func call(_ method: String, _ params: JSONValue, timeout: Duration) async throws -> JSONValue {
        let id = state.withLock { state in defer { state.nextID += 1 }; return state.nextID }
        let line = Data((JSONValue.object(["jsonrpc": "2.0", "id": .number(Double(id)), "method": .string(method), "params": params])
            .canonicalText + "\n").utf8)
        let timer = Task {
            try await Task.sleep(for: timeout)
            finish(id, .failure(ShellError(.failed, String(localized: "The background engine took too long to answer."))))
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let refused: (any Error)? = state.withLock { state in
                    if state.isClosed { return Self.lost }
                    if Task.isCancelled { return CancellationError() }
                    state.pending[id] = continuation
                    return nil
                }
                if let refused { continuation.resume(throwing: refused) } else { send(line) }
            }
        } onCancel: { finish(id, .failure(CancellationError())) }
    }

    /// Returns when the connection has ended, from either side.
    func waitUntilClosed() async {
        await withCheckedContinuation { continuation in
            let closed = state.withLock { state in
                if !state.isClosed { state.closeWaiters.append(continuation) }
                return state.isClosed
            }
            if closed { continuation.resume() }
        }
    }

    /// Wakes the reader, which then frees the socket. From then on the number may be another socket's, so it is left alone.
    func close() { state.withLock { if !$0.isClosed { shutdown(descriptor, SHUT_RDWR) } } }

    private static let lost = ShellError(.unavailable, String(localized: "The background engine stopped."),
                                         recovery: String(localized: "It restarts by itself. Try again in a moment."))

    private func finish(_ id: Int, _ result: Result<JSONValue, any Error>) {
        state.withLock { $0.pending.removeValue(forKey: id) }?.resume(with: result)
    }

    private func send(_ data: Data) {
        writing.async { [self] in
            // The reader frees the socket on this same queue, so the number is never someone else's.
            guard !state.withLock({ $0.isClosed }) else { return }
            data.withUnsafeBytes { bytes in
                var sent = 0
                while sent < bytes.count {
                    let n = write(descriptor, bytes.baseAddress! + sent, bytes.count - sent)
                    if n < 0, errno == EINTR { continue }
                    guard n > 0 else { close(); return }
                    sent += n
                }
            }
        }
    }

    private func readUntilClosed() {
        var buffer = Data(), chunk = [UInt8](repeating: 0, count: 65_536)
        while true {
            let n = read(descriptor, &chunk, chunk.count)
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { break }
            var rest = chunk[..<n]
            while let end = rest.firstIndex(of: 10) {
                buffer.append(contentsOf: rest[..<end]); receive(buffer)
                buffer.removeAll(keepingCapacity: true); rest = rest[(end + 1)...]
            }
            buffer.append(contentsOf: rest)
        }
        let (pending, waiters) = state.withLock { state in
            defer { state.pending = [:]; state.closeWaiters = []; state.isClosed = true }
            return (state.pending.values, state.closeWaiters)
        }
        pending.forEach { $0.resume(throwing: Self.lost) }
        waiters.forEach { $0.resume() }
        writing.async { [descriptor] in Darwin.close(descriptor) }
    }

    private func receive(_ line: Data) {
        guard !line.isEmpty else { return }
        guard let message = try? JSONDecoder().decode(JSONValue.self, from: line) else {
            ShellLog.logger("engine").error("The engine sent a line that is not JSON"); return
        }
        if let method = message["method"]?.stringValue {
            guard let id = message["id"] else { onNotification(method, message["params"] ?? .null); return }
            send(Data((JSONValue.object(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "The app takes no requests"]]).canonicalText + "\n").utf8))
        } else if let id = message["id"]?.numberValue.flatMap(Int.init(exactly:)) {
            if let error = message["error"], error != .null {
                finish(id, .failure(ShellError(.failed, error["message"]?.stringValue ?? String(localized: "The background engine reported a problem."))))
            } else { finish(id, .success(message["result"] ?? .null)) }
        }
    }
}
