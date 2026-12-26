import Foundation
import ShellCore

/// The shared part of the runtimes that run an installed tool: one process per turn, one JSON object per line.
struct CommandLineAgent: Sendable {
    var name: String
    var tool: String
    var directory: URL
    var shell: ShellEnvironment

    /// The earlier session is gone, so the turn has to start a new one.
    struct SessionMissing: Error {}

    protocol Reader {
        /// True once the tool said the turn is complete.
        var isFinished: Bool { get }
        mutating func read(_ line: JSONValue) throws -> [AgentEvent]
    }

    func executable() async throws -> URL {
        guard let url = await shell.find(tool) else {
            throw ShellError(.unavailable, String(localized: "\(name) is not installed on this Mac."))
        }
        return url
    }

    func send(_ request: AgentRequest, reader: @escaping @Sendable () -> any Reader,
              arguments: @escaping @Sendable (_ session: String?) throws -> [String],
              input: @escaping @Sendable (_ isNew: Bool) -> String,
              cleanUp: @escaping @Sendable () -> Void = {}) -> AsyncThrowingStream<AgentEvent, any Error> {
        agentStream { out in
            defer { cleanUp() }
            let executable = try await executable()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            func turn(_ session: String?) async throws {
                try await run(executable, arguments(session), input: input(session == nil), reader: reader(), out: out)
            }
            do { try await turn(request.session) } catch is SessionMissing {
                // The tools delete old sessions. The app still has the messages, so carry on in a new one.
                try await turn(nil)
            }
        }
    }

    private func run(_ executable: URL, _ arguments: [String], input: String, reader: any Reader,
                     out: AsyncThrowingStream<AgentEvent, any Error>.Continuation) async throws {
        var reader = reader
        let child = try ChildProcess(executable, arguments, environment: await shell.variables(), directory: directory, input: input)
        defer { child.stop() }
        try await withTaskCancellationHandler {
            for await line in child.lines {
                // Anything that is not JSON is a notice meant for a terminal.
                guard line.hasPrefix("{"), let json = try? JSONValue(parsing: line) else { continue }
                do { for event in try reader.read(json) { out.yield(event) } }
                catch let error as ReaderFailure { throw failure(error.text) }
            }
            try Task.checkCancellation()
            guard !reader.isFinished else { return }
            _ = await child.status
            throw failure(child.errorText)
        } onCancel: { child.stop() }
    }

    /// Turns the tool's own words into an error a person can act on.
    func failure(_ text: String) -> any Error {
        let lines = text.split(separator: "\n").map(String.init)
        let line = (lines.last { $0.hasPrefix("Error:") }.map { String($0.dropFirst(6)) } ?? lines.last ?? "").trimmingCharacters(in: .whitespaces)
        if line.contains("No conversation found") || line.contains("no rollout found") { return SessionMissing() }
        if line.contains("Not logged in") || line.contains("401 Unauthorized") || line.contains("authentication_failed") {
            return ShellError(.signInExpired, String(localized: "\(name) is not signed in."), recovery: signIn)
        }
        return ShellError(.failed, line.isEmpty ? String(localized: "\(name) stopped before it finished.")
                                                : String(localized: "\(name) stopped: \(line)"))
    }

    var signIn: String { String(localized: "Open Terminal, run “\(tool)” and sign in.") }
}

func agentStream(_ body: @escaping @Sendable (AsyncThrowingStream<AgentEvent, any Error>.Continuation) async throws -> Void)
    -> AsyncThrowingStream<AgentEvent, any Error> {
    AsyncThrowingStream { out in
        let task = Task { do { try await body(out); out.finish() } catch { out.finish(throwing: error) } }
        out.onTermination = { _ in task.cancel() }
    }
}

extension AgentRequest {
    /// What was said before, without tool lines, errors or the new prompt itself.
    var earlierTurns: [ChatMessage] {
        var turns = history.filter { ($0.role == .user || $0.role == .assistant) && !$0.text.isEmpty }
        if turns.last?.role == .user, turns.last?.text == prompt { turns.removeLast() }
        return turns
    }

    /// The prompt for a new session: it starts with the conversation so far, if there was one in another session or runtime.
    var promptWithHistory: String {
        let turns = earlierTurns
        guard !turns.isEmpty else { return prompt }
        let text = turns.map { ($0.role == .user ? "Person: " : "Assistant: ") + $0.text }.joined(separator: "\n\n")
        return "<earlier_conversation>\n\(text)\n</earlier_conversation>\n\n\(prompt)"
    }
}

extension AgentRequest {
    /// The pictures a session has to be sent: those of this prompt, and in a new one also those of the conversation so far.
    func pictures(isNew: Bool) -> [ChatFile] { (isNew ? earlierTurns.flatMap { earlierImages[$0.id] ?? [] } : []) + images }
}

extension ChatFile {
    /// As the Anthropic API takes a picture. Claude Code reads the same format.
    var imageBlock: JSONValue {
        ["type": "image", "source": ["type": "base64", "media_type": .string(attachment.type), "data": .string(data.base64EncodedString())]]
    }
}

/// Keeps separate pieces of one reply apart as paragraphs.
struct ReplyText {
    private var hasText = false, needsBreak = false
    mutating func startBlock() { needsBreak = hasText }
    mutating func add(_ text: String) -> [AgentEvent] {
        guard !text.isEmpty else { return [] }
        defer { hasText = true; needsBreak = false }
        return [.text(needsBreak ? "\n\n" + text : text)]
    }
}

extension MCPServerInfo {
    /// What the helper needs in its environment. Codex passes nothing on by itself, so an isolated build's data folder has to be named.
    static func environment(from own: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var variables: [String: String] = [:]
        variables[AppPaths.overrideVariable] = own[AppPaths.overrideVariable]
        return variables
    }

    /// The same for a turn of the app's own chat, so the helper knows who asks and from which chat.
    static func environment(for request: AgentRequest) -> [String: String] {
        var variables = environment()
        variables[callerVariable] = "Chat"
        variables[threadVariable] = request.threadID
        return variables
    }

    func json(environment: [String: String]) -> [String: JSONValue] {
        var fields: [String: JSONValue] = ["command": .string(command), "args": .array(arguments.map { .string($0) })]
        if !environment.isEmpty { fields["env"] = .object(environment.mapValues { .string($0) }) }
        return fields
    }
}
