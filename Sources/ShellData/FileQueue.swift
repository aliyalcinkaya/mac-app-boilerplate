import CDuckDB
import Foundation
import Synchronization

/// Runs work on one file in order, off the main thread.
///
/// The file lock belongs to the process, not to the open database: closing one of two databases on the same file
/// would drop the lock for both. So a process never has a file open twice.
final class FileQueue: Sendable {
    private static let all = Mutex<[String: FileQueue]>([:])
    static func shared(for path: String) -> FileQueue {
        all.withLock { queues in
            if let queue = queues[path] { return queue }
            let queue = FileQueue()
            queues[path] = queue
            return queue
        }
    }

    private let queue = DispatchQueue(label: "warehouse", qos: .userInitiated)

    func run<T: Sendable>(_ work: @escaping @Sendable (Cancellation) throws -> T) async throws -> T {
        let cancellation = Cancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, any Error>) in
                cancellation.wait { continuation.resume(throwing: CancellationError()) }
                queue.async {
                    guard cancellation.start() else { return }
                    continuation.resume(with: Result { try work(cancellation) })
                }
            }
        } onCancel: { cancellation.cancel() }
    }
}

/// Stops one operation: at once while it waits its turn, by interrupting DuckDB once it runs.
final class Cancellation: Sendable {
    private struct State: @unchecked Sendable { // The connection is only used under the lock.
        var isCancelled = false
        var whileWaiting: (@Sendable () -> Void)?
        var connection: duckdb_connection?
    }
    private let state = Mutex(State())

    func wait(_ onCancel: @escaping @Sendable () -> Void) {
        let already = state.withLock { state in
            if !state.isCancelled { state.whileWaiting = onCancel }
            return state.isCancelled
        }
        if already { onCancel() }
    }

    /// False when the operation was cancelled first.
    func start() -> Bool { state.withLock { $0.whileWaiting = nil; return !$0.isCancelled } }

    func cancel() {
        let waiting = state.withLock { state in
            state.isCancelled = true
            if let connection = state.connection { duckdb_interrupt(connection) }
            defer { state.whileWaiting = nil }
            return state.whileWaiting
        }
        waiting?()
    }

    func check() throws { if state.withLock({ $0.isCancelled }) { throw CancellationError() } }
    func watch(_ connection: duckdb_connection) { nonisolated(unsafe) let connection = connection; state.withLock { $0.connection = connection } }
    func unwatch() { state.withLock { $0.connection = nil } }
}
