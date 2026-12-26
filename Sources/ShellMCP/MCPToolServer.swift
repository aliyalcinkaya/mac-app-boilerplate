import Foundation
import MCP
import ShellCore
import System

/// Serves the app's tools to outside AI tools, over standard input and output. It runs in a small program inside the app
/// that those tools start themselves, so it works with the app closed too.
public struct MCPToolServer: Sendable {
    private let identity: AppIdentity
    private let paths: AppPaths
    private let runner: ToolRunner
    private let store: any RecordStore
    private let instructions: String
    var approvalWait: Duration = .seconds(45)
    var environment = ProcessInfo.processInfo.environment
    /// Looked up once, at the start, because the programs above this one can end before it does.
    var isStartedByOwnApp = ProcessTree.isStartedByOwnApp()

    /// `instructions` tells the AI tool in a few sentences what the app is for.
    public init(identity: AppIdentity, paths: AppPaths, tools: [AgentTool], store: any RecordStore, instructions: String = "") {
        self.identity = identity; self.paths = paths; self.store = store; self.instructions = instructions
        runner = ToolRunner(tools: tools, store: store)
    }

    /// Returns when the AI tool closes its end.
    public func run() async throws {
        // Only the protocol may reach standard output: keep it for ourselves and send everything else that prints to standard error.
        fflush(nil)
        let output = dup(STDOUT_FILENO)
        guard output >= 0, dup2(STDERR_FILENO, STDOUT_FILENO) >= 0 else { throw ShellError(.failed, "Standard output is not available.") }
        defer { close(output) }
        try await start(on: StdioTransport(output: FileDescriptor(rawValue: output))).waitUntilFinished()
    }

    func start(on transport: any Transport) async throws -> Server {
        let server = Server(name: identity.name, version: identity.version, instructions: instructions.isEmpty ? nil : instructions)
        for tool in runner.tools {
            await server.addTool(try describe(tool)) { arguments, context in
                let caller = ToolCaller(name: chat ?? Self.toolName(context.clientInfo?.name), threadID: chat == nil ? nil : environment[MCPServerInfo.threadVariable])
                return try await call(tool.name, arguments: Self.json(.object(arguments)), caller: caller)
            }
        }
        try await server.start(transport: transport)
        return server
    }

    private func call(_ name: String, arguments: JSONValue, caller: ToolCaller) async throws -> CallTool.Result {
        do {
            // The setting is about other AI tools, not about the app's own chat.
            if chat == nil { try checkAccess() }
            switch try await runner.callAndWait(name, arguments: arguments, caller: caller, limit: approvalWait) {
            case .result(let value): return .text(value.stringValue ?? value.canonicalText)
            case .needsApproval(let approval):
                return .text("""
                    Nothing has changed yet: this needs the person's approval. Tell them to approve “\(approval.summary)” in \(identity.name). \
                    When they say it is approved, call \(name) again with the same arguments and \(ToolRunner.decisionKey) set to "\(approval.id)".
                    """)
            }
        } catch let error as CancellationError { throw error } catch {
            let problem = ShellError.wrap(error)
            return .error([problem.message, problem.recovery].compactMap(\.self).joined(separator: " "))
        }
    }

    /// Read for every call, so a change in Settings counts at once.
    private func checkAccess() throws {
        switch try store.value(MCPAccess.self, forKey: SettingKey.mcpAccess) ?? .always {
        case .always: break
        case .never:
            throw ShellError(.notAllowed, "AI tool access to \(identity.name) is turned off. Only the person can turn it on, in \(identity.name) under Settings, AI.")
        case .whileOpen:
            guard AppPresence.isAppOpen(paths: paths) else {
                throw ShellError(.notAllowed, "\(identity.name) allows AI tools only while it is open. Ask the person to open \(identity.name), then try again.")
            }
        }
    }

    private func describe(_ tool: AgentTool) throws -> Tool {
        var schema = tool.inputSchema.objectValue ?? [:]
        schema["type"] = "object"
        var description = tool.description
        if tool.changesData {
            var properties = schema["properties"]?.objectValue ?? [:]
            properties[ToolRunner.decisionKey] = [
                "type": "string",
                "description": "Leave out on the first call. Set only when an earlier call returned a decision id that the person has since approved.",
            ]
            schema["properties"] = .object(properties)
            description += " The person approves each change in \(identity.name) first."
        }
        return Tool(name: tool.name, description: description, inputSchema: try Value(encoding: JSONValue.object(schema)),
                    annotations: tool.changesData ? [.readOnly(false), .destructive] : [.readOnly])
    }

    /// Set by the app's own chat, which reaches this server through Claude Code or Codex. From any other program it counts for nothing.
    private var chat: String? { isStartedByOwnApp ? environment[MCPServerInfo.callerVariable].flatMap { $0.isEmpty ? nil : $0 } : nil }

    /// An outside tool's name, as the approval card shows it.
    private static func toolName(_ client: String?) -> String {
        switch client {
        case "claude-code": "Claude Code"
        case "codex-mcp-client": "Codex"
        case "claude-ai": "Claude Desktop"
        case let name?: name
        case nil: "An AI tool"
        }
    }

    private static func json(_ value: Value) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
    }
}
