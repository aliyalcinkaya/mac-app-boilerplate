import Foundation
import ShellCore

/// Chat through the installed Claude Code, with the person's own sign-in. It gets the app's tools and nothing else:
/// no files, no shell, no web, and none of the person's own Claude Code setup.
public struct ClaudeCodeRuntime: AgentRuntime {
    public let id = "claude"
    public let name = "Claude Code"
    private let agent: CommandLineAgent
    private let server: MCPServerInfo

    /// `directory` is an empty folder of the app's own; Claude Code files its sessions by folder, so it must not change.
    public init(server: MCPServerInfo, directory: URL, shell: ShellEnvironment = .user) {
        self.server = server
        agent = CommandLineAgent(name: name, tool: "claude", directory: directory, shell: shell)
    }

    public func status() async -> RuntimeStatus {
        guard let executable = try? await agent.executable() else { return .notInstalled }
        let answer = try? await ChildProcess.output(of: executable, ["auth", "status"], environment: agent.shell.variables())
        guard let answer, let json = try? JSONValue(parsing: answer.text), let signedIn = json["loggedIn"]?.boolValue else {
            return .needsSetup(String(localized: "Claude Code did not answer. Open Terminal and run “claude” to check it."))
        }
        return signedIn ? .ready(detail: String(localized: "Signed in")) : .needsSetup(agent.signIn)
    }

    /// Claude Code has no list to ask for. These names always stand for the newest model of their kind.
    public func models() async -> [AgentModel] {
        [AgentModel(id: "opus", name: "Opus"), AgentModel(id: "sonnet", name: "Sonnet"), AgentModel(id: "haiku", name: "Haiku")]
    }
    public var takesImages: Bool { true }

    public func send(_ request: AgentRequest) -> AsyncThrowingStream<AgentEvent, any Error> {
        let prefix = "mcp__\(server.name)__"
        let instructions = agent.directory.appending(path: "instructions-\(UUID().uuidString).txt")
        return agent.send(request, reader: { ClaudeReader(toolPrefix: prefix) }, arguments: { session in
            let own = request.usesTools ? [server.name: JSONValue.object(server.json(environment: MCPServerInfo.environment(for: request)))] : [:]
            let servers = JSONValue.object(["mcpServers": .object(own)])
            var arguments = ["-p", "--output-format", "stream-json", "--include-partial-messages", "--verbose",
                             "--tools", "", "--strict-mcp-config", "--mcp-config", servers.canonicalText,
                             "--permission-mode", "dontAsk", "--setting-sources", "", "--disable-slash-commands", "--no-chrome"]
            if request.usesTools { arguments += ["--allowedTools", "mcp__\(server.name)"] }
            if !request.systemPrompt.isEmpty {
                try Data(request.systemPrompt.utf8).write(to: instructions)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: instructions.path)
                arguments += ["--system-prompt-file", instructions.path]
            }
            if let model = request.model { arguments += ["--model", model] }
            if !request.pictures(isNew: session == nil).isEmpty { arguments += ["--input-format", "stream-json"] }
            if let session { arguments += ["--resume", session] }
            return arguments
        }, input: { isNew in
            let prompt = isNew ? request.promptWithHistory : request.prompt, pictures = request.pictures(isNew: isNew)
            guard !pictures.isEmpty else { return prompt }
            let content = pictures.map(\.imageBlock) + [["type": "text", "text": .string(prompt)]]
            return JSONValue.object(["type": "user", "message": ["role": "user", "content": .array(content)]]).canonicalText + "\n"
        },
           cleanUp: { try? FileManager.default.removeItem(at: instructions) })
    }
}

/// Reads `claude -p --output-format stream-json --include-partial-messages`.
struct ClaudeReader: CommandLineAgent.Reader {
    let toolPrefix: String
    private(set) var isFinished = false
    private var text = ReplyText()
    /// Messages whose text already came in pieces; the whole message follows and would repeat it.
    private var streamed: Set<String> = []
    private var tools: [String: String] = [:]
    private var errorCode: String?

    init(toolPrefix: String) { self.toolPrefix = toolPrefix }

    mutating func read(_ line: JSONValue) throws -> [AgentEvent] {
        if line["parent_tool_use_id"]?.stringValue != nil { return [] }
        switch line["type"]?.stringValue {
        case "system" where line["subtype"]?.stringValue == "init":
            return line["session_id"]?.stringValue.map { [.session($0)] } ?? []
        case "stream_event":
            guard let event = line["event"] else { return [] }
            switch event["type"]?.stringValue {
            case "message_start": if let id = event["message"]?["id"]?.stringValue { streamed.insert(id) }
            case "content_block_start" where event["content_block"]?["type"]?.stringValue == "text": text.startBlock()
            case "content_block_delta" where event["delta"]?["type"]?.stringValue == "text_delta":
                return text.add(event["delta"]?["text"]?.stringValue ?? "")
            default: break
            }
            return []
        case "assistant":
            if let code = line["error"]?.stringValue { errorCode = code; return [] }
            let isStreamed = streamed.contains(line["message"]?["id"]?.stringValue ?? "")
            var events: [AgentEvent] = []
            for block in line["message"]?["content"]?.arrayValue ?? [] {
                if block["type"]?.stringValue == "tool_use", let id = block["id"]?.stringValue, let full = block["name"]?.stringValue {
                    let name = full.hasPrefix(toolPrefix) ? String(full.dropFirst(toolPrefix.count)) : full
                    tools[id] = name
                    events.append(.toolStarted(name: name))
                } else if block["type"]?.stringValue == "text", !isStreamed {
                    text.startBlock()
                    events += text.add(block["text"]?.stringValue ?? "")
                }
            }
            return events
        case "user":
            return (line["message"]?["content"]?.arrayValue ?? []).compactMap { block in
                guard let id = block["tool_use_id"]?.stringValue, let name = tools.removeValue(forKey: id) else { return nil }
                return .toolFinished(name: name, failed: block["is_error"]?.boolValue ?? false)
            }
        case "result":
            guard line["is_error"]?.boolValue == true || (line["subtype"]?.stringValue ?? "success") != "success" else {
                isFinished = true
                return [.finished]
            }
            let said = line["errors"]?.arrayValue?.compactMap(\.stringValue).joined(separator: " ") ?? line["result"]?.stringValue ?? ""
            throw ReaderFailure(text: errorCode == "authentication_failed" ? "authentication_failed" : said)
        default: return []
        }
    }
}

/// The tool ended the turn with an error of its own.
struct ReaderFailure: Error { var text: String }
