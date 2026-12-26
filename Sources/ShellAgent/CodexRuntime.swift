import Foundation
import ShellCore

/// Chat through the installed Codex, with the person's own sign-in. It runs in a read-only sandbox with the app's tools.
/// Codex's own shell, browser and web tools are off, and the person's config.toml is not loaded. Codex still reads their personal
/// AGENTS.md, and nothing turns that off.
public struct CodexRuntime: AgentRuntime {
    public let id = "codex"
    public let name = "Codex"
    private let agent: CommandLineAgent
    private let server: MCPServerInfo

    /// `directory` is an empty folder of the app's own.
    public init(server: MCPServerInfo, directory: URL, shell: ShellEnvironment = .user) {
        self.server = server
        agent = CommandLineAgent(name: name, tool: "codex", directory: directory, shell: shell)
    }

    public func status() async -> RuntimeStatus {
        guard let executable = try? await agent.executable() else { return .notInstalled }
        let answer = try? await ChildProcess.output(of: executable, ["login", "status"], environment: agent.shell.variables())
        return answer?.status == 0 ? .ready(detail: String(localized: "Signed in")) : .needsSetup(agent.signIn)
    }

    /// The list that came with this Codex; reading it needs no network.
    public func models() async -> [AgentModel] {
        guard let executable = try? await agent.executable(),
              let answer = try? await ChildProcess.output(of: executable, ["debug", "models", "--bundled"], environment: agent.shell.variables()),
              answer.status == 0, let list = try? JSONValue(parsing: answer.text)["models"]?.arrayValue else { return [] }
        return list.filter { $0["visibility"]?.stringValue == "list" }.compactMap { model in
            model["slug"]?.stringValue.map { AgentModel(id: $0, name: model["display_name"]?.stringValue ?? $0) }
        }
    }
    public var takesImages: Bool { true }

    public func send(_ request: AgentRequest) -> AsyncThrowingStream<AgentEvent, any Error> {
        // Codex reads pictures from files. They are gone when the turn ends.
        let folder = agent.directory.appending(path: "pictures-\(UUID().uuidString)", directoryHint: .isDirectory)
        return agent.send(request, reader: { CodexReader() }, arguments: { session in
            var pictures: [String] = []
            for (i, picture) in request.pictures(isNew: session == nil).enumerated() {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let file = folder.appending(path: "\(i + 1).\(picture.attachment.type == "image/png" ? "png" : "jpg")")
                try picture.data.write(to: file)
                pictures += ["--image", file.path]
            }
            return ["exec"] + (session == nil ? [] : ["resume"]) + pictures + (request.model.map { ["--model", $0] } ?? [])
                + ["--json", "--skip-git-repo-check", "--ignore-user-config", "--ignore-rules"]
                + settings(for: request).flatMap { ["-c", $0] } + (session.map { [$0] } ?? []) + ["-"]
        }, input: { isNew in
            // Codex takes instructions only as an argument, so they go in front of the prompt instead.
            (request.systemPrompt.isEmpty ? "" : "<app_instructions>\n\(request.systemPrompt)\n</app_instructions>\n\n")
                + (isNew ? request.promptWithHistory : request.prompt)
        }, cleanUp: { try? FileManager.default.removeItem(at: folder) })
    }

    /// Features a chat never needs. An older or newer Codex that does not know one ignores it.
    private static let off = ["shell_tool", "unified_exec", "browser_use", "browser_use_external", "browser_use_full_cdp_access", "computer_use",
                              "in_app_browser", "in_app_local_automation", "apps", "plugins", "remote_plugin", "skill_search",
                              "skill_mcp_dependency_install", "tool_suggest", "hooks", "memories", "goals", "multi_agent", "multi_agent_v2", "image_generation",
                              "view_image", "sleep_tool", "realtime_conversation", "worktrees", "workspace_dependencies"]

    private func settings(for request: AgentRequest) -> [String] {
        // A JSON string is also a valid TOML string.
        func quoted(_ text: String) -> String { JSONValue.string(text).canonicalText }
        let variables = MCPServerInfo.environment(for: request).map { "\($0)=\(quoted($1))" }.sorted().joined(separator: ",")
        let arguments = server.arguments.map(quoted).joined(separator: ",")
        // "approve": with no one to ask, Codex refuses tools that change data. The app asks the person itself.
        // The timeout leaves room for that wait.
        let tools = "mcp_servers.\(server.name)={command=\(quoted(server.command)),args=[\(arguments)],env={\(variables)},"
            + "default_tools_approval_mode=\"approve\",tool_timeout_sec=120}"
        return ["sandbox_mode=\"read-only\"", "approval_policy=\"never\"", "web_search=\"disabled\"", "skills.include_instructions=false"] + (request.usesTools ? [tools] : [])
            + Self.off.map { "features.\($0)=false" }
    }
}

/// Reads `codex exec --json`. Codex sends each message whole, not word by word.
struct CodexReader: CommandLineAgent.Reader {
    private(set) var isFinished = false
    private var text = ReplyText()

    mutating func read(_ line: JSONValue) throws -> [AgentEvent] {
        let item = line["item"]
        switch line["type"]?.stringValue {
        case "thread.started": return line["thread_id"]?.stringValue.map { [.session($0)] } ?? []
        case "item.started" where item?["type"]?.stringValue == "mcp_tool_call":
            return [.toolStarted(name: item?["tool"]?.stringValue ?? "")]
        case "item.completed":
            switch item?["type"]?.stringValue {
            case "agent_message":
                text.startBlock()
                return text.add(item?["text"]?.stringValue ?? "")
            case "mcp_tool_call":
                return [.toolFinished(name: item?["tool"]?.stringValue ?? "", failed: item?["status"]?.stringValue == "failed")]
            default: return []  // Includes "error" items, which are warnings.
            }
        case "turn.completed": isFinished = true; return [.finished]
        case "turn.failed": throw ReaderFailure(text: line["error"]?["message"]?.stringValue ?? "")
        default: return []  // Includes "error" lines: Codex sends one per reconnect and ends with turn.failed when it gives up.
        }
    }
}
