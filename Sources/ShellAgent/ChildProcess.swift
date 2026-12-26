import Darwin
import Foundation
import Synchronization

/// A command-line tool the app started: its output line by line, and a stop that also ends whatever it started itself.
final class ChildProcess: @unchecked Sendable { // Set up in init and not changed after; Process takes calls from any thread.
    let lines: AsyncStream<String>
    private let process = Process()
    private let exit: AsyncStream<Int32>
    private let errors = ErrorTail()

    /// `input` goes to standard input, never to the arguments, which every user of the Mac can read.
    init(_ executable: URL, _ arguments: [String], environment: [String: String], directory: URL, input: String = "") throws {
        let (lines, lineSink) = AsyncStream<String>.makeStream()
        let (exit, exitSink) = AsyncStream<Int32>.makeStream()
        self.lines = lines; self.exit = exit
        let stdin = Pipe(), stdout = Pipe(), stderr = Pipe()
        process.executableURL = executable; process.arguments = arguments
        process.environment = environment; process.currentDirectoryURL = directory
        process.standardInput = stdin; process.standardOutput = stdout; process.standardError = stderr

        let buffer = LineBuffer()
        let errorsEnded = DispatchSemaphore(value: 0)
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            for line in data.isEmpty ? buffer.rest() : buffer.add(data) { lineSink.yield(line) }
            if data.isEmpty { handle.readabilityHandler = nil; lineSink.finish() }
        }
        stderr.fileHandleForReading.readabilityHandler = { [errors] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; errorsEnded.signal() } else { errors.add(data) }
        }
        process.terminationHandler = { ended in
            // Something the tool left behind can keep its output open, so the wait for the last of it is short.
            DispatchQueue.global().async {
                _ = errorsEnded.wait(timeout: .now() + 1)
                exitSink.yield(ended.terminationStatus); exitSink.finish()
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { lineSink.finish() }
        }
        do { try process.run() } catch {
            stdout.fileHandleForReading.readabilityHandler = nil; stderr.fileHandleForReading.readabilityHandler = nil
            throw error
        }
        let writer = stdin.fileHandleForWriting
        // A tool that ends early must give an error here, not a SIGPIPE that ends the app.
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        DispatchQueue.global().async { try? writer.write(contentsOf: Data(input.utf8)); try? writer.close() }
    }

    /// Waits for the end. -1 when the waiting task was cancelled.
    var status: Int32 { get async { for await status in exit { return status }; return -1 } }

    /// The last of what the tool wrote to standard error.
    var errorText: String { errors.text }

    func stop() {
        guard process.isRunning else { return }
        let family = Self.family(of: process.processIdentifier)
        for member in family { kill(member.pid, SIGTERM) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            // The start time tells a process that ignored the request from a new one with the same number.
            for member in family where Self.startTime(member.pid) == member.started { kill(member.pid, SIGKILL) }
        }
    }

    struct Output { var status: Int32; var text: String; var errors: String }

    /// Runs a short command to its end.
    static func output(of executable: URL, _ arguments: [String], environment: [String: String],
                       directory: URL = FileManager.default.temporaryDirectory, timeout: Duration = .seconds(30)) async throws -> Output {
        let child = try ChildProcess(executable, arguments, environment: environment, directory: directory)
        let timer = Task { try await Task.sleep(for: timeout); child.stop() }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            var lines: [String] = []
            for await line in child.lines { lines.append(line) }
            let status = await child.status
            try Task.checkCancellation()
            return Output(status: status, text: lines.joined(separator: "\n"), errors: child.errorText)
        } onCancel: { child.stop() }
    }

    // MARK: Process tree

    /// The process and everything below it. Tools give their own children new process groups, so killing one group is not enough.
    private static func family(of pid: pid_t) -> [(pid: pid_t, started: UInt64)] {
        var found = [pid], next = 0
        while next < found.count {
            var children = [pid_t](repeating: 0, count: 512)
            let bytes = proc_listpids(UInt32(PROC_PPID_ONLY), UInt32(found[next]), &children, Int32(children.count * MemoryLayout<pid_t>.size))
            found += children.prefix(max(0, Int(bytes)) / MemoryLayout<pid_t>.size).filter { $0 > 0 && !found.contains($0) }
            next += 1
        }
        return found.compactMap { pid in startTime(pid).map { (pid, $0) } }
    }

    private static func startTime(_ pid: pid_t) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }
}

/// Splits on newlines only. `AsyncLineSequence` also splits on U+2028, which JSON strings may contain.
final class LineBuffer: Sendable {
    private let pending = Mutex(Data())

    func add(_ data: Data) -> [String] {
        pending.withLock { pending in
            pending.append(data)
            var lines: [String] = [], start = pending.startIndex
            while let end = pending[start...].firstIndex(of: 10) {
                lines.append(String(decoding: pending[start..<end], as: UTF8.self))
                start = pending.index(after: end)
            }
            pending = Data(pending[start...])
            return lines
        }
    }

    func rest() -> [String] {
        pending.withLock { pending in
            defer { pending = Data() }
            return pending.isEmpty ? [] : [String(decoding: pending, as: UTF8.self)]
        }
    }
}

private final class ErrorTail: Sendable {
    private let data = Mutex(Data())
    func add(_ new: Data) { data.withLock { $0 = Data(($0 + new).suffix(8192)) } }
    var text: String { data.withLock { String(decoding: $0, as: UTF8.self) } }
}
