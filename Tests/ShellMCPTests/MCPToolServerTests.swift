import Foundation
import MCP
import ShellCore
import ShellTesting
import Synchronization
import System
import Testing
@testable import ShellMCP

final class MCPToolServerTests: Sendable {
    let store = InMemoryStore()
    let paths = AppPaths(root: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory))
    let calls = Mutex<[String]>([])

    init() throws { try paths.createDirectories() }
    deinit { try? FileManager.default.removeItem(at: paths.root) }

    private func server(wait: Duration = .milliseconds(400), chat: String? = nil, startedByOwnApp: Bool = true) -> MCPToolServer {
        let identity = AppIdentity(name: "Starter", bundleID: "com.example.starter", urlScheme: "starter", version: "1.0", build: "1")
        let schema: JSONValue = ["type": "object", "properties": ["id": ["type": "string"]], "required": ["id"]]
        let tools = [
            AgentTool(name: "list_projects", description: "Lists projects.", inputSchema: ["type": "object"], changesData: false) { [self] _, caller in
                calls.withLock { $0.append("list by \(caller.name)") }; return ["Website"]
            },
            AgentTool(name: "delete_project", description: "Deletes a project.", inputSchema: schema, changesData: true,
                      summary: { "Delete project \($0["id"]?.stringValue ?? "")" }) { [self] arguments, caller in
                calls.withLock { $0.append("\(arguments.canonicalText) by \(caller.name)") }; return "Deleted."
            },
        ]
        var server = MCPToolServer(identity: identity, paths: paths, tools: tools, store: store, instructions: "Projects.")
        server.approvalWait = wait
        server.environment = chat.map { [MCPServerInfo.callerVariable: "Chat", MCPServerInfo.threadVariable: $0] } ?? [:]
        server.isStartedByOwnApp = startedByOwnApp
        return server
    }

    private func connected(_ server: MCPToolServer, as name: String = "claude-code", _ body: (Client) async throws -> Void) async throws {
        let (clientSide, serverSide) = InMemoryTransport.makePair()
        let running = try await server.start(on: serverSide)
        let client = Client(name: name, version: "1")
        _ = try await client.connect(transport: clientSide)
        do { try await body(client) } catch { await client.disconnect(); await running.stop(); throw error }
        await client.disconnect()
        await running.stop()
    }

    private func call(_ client: Client, _ name: String, _ arguments: [String: Value] = [:]) async throws -> (text: String, failed: Bool) {
        let result = try await client.callTool(name: name, arguments: arguments)
        let text = result.content.compactMap { if case .text(let text, _, _) = $0 { text } else { nil } }.joined()
        return (text, result.isError)
    }

    @Test func describesToolsHonestly() async throws {
        try await connected(server()) { client in
            let tools = try await client.listTools().tools
            let list = try #require(tools.first { $0.name == "list_projects" }), delete = try #require(tools.first { $0.name == "delete_project" })
            #expect(list.annotations.readOnlyHint == true && delete.annotations.readOnlyHint == false && delete.annotations.destructiveHint == true)
            #expect(delete.inputSchema.objectValue?["properties"]?.objectValue?.keys.sorted() == ["decision_id", "id"])
            #expect(delete.inputSchema.objectValue?["required"] == ["id"])
            #expect(list.inputSchema.objectValue?["properties"]?.objectValue?["decision_id"] == nil)
        }
    }

    @Test func theSettingCountsOnEveryCall() async throws {
        try await connected(server()) { client in
            #expect(try await call(client, "list_projects") == (#"["Website"]"#, false))
            try store.setValue(MCPAccess.never, forKey: SettingKey.mcpAccess)
            let refused = try await call(client, "list_projects")
            #expect(refused.failed && refused.text.contains("under Settings, AI."))
            try store.setValue(MCPAccess.whileOpen, forKey: SettingKey.mcpAccess)
            let closed = try await call(client, "list_projects")
            #expect(closed.failed && closed.text.contains("open"))
            let app = try #require(AppPresence(paths: paths))
            #expect(try await call(client, "list_projects").failed == false)
            withExtendedLifetime(app) {}
        }
        #expect(calls.withLock { $0 } == ["list by Claude Code", "list by Claude Code"])
    }

    /// No app holds the lock here, so "while open" must not matter to its own chat either.
    @Test(arguments: [MCPAccess.never, .whileOpen]) func theAppsOwnChatIsNotAnOutsideTool(access: MCPAccess) async throws {
        try store.setValue(access, forKey: SettingKey.mcpAccess)
        try await connected(server(chat: "thread-1")) { try await #expect(call($0, "list_projects").failed == false) }
        try await connected(server()) { try await #expect(call($0, "list_projects").failed) }
        #expect(calls.withLock { $0 } == ["list by Chat"])
    }

    /// The variables alone must not make an outside tool look like the app's chat.
    @Test func anOutsideToolCannotPassForTheChat() async throws {
        try await connected(server(chat: "thread-1", startedByOwnApp: false)) { client in
            _ = try await call(client, "delete_project", ["id": "7"])
            let approval = try #require(try store.approvals(state: .pending).first)
            #expect(approval.requestedBy == "Claude Code" && approval.threadID == nil)
            try store.setValue(MCPAccess.never, forKey: SettingKey.mcpAccess)
            #expect(try await call(client, "list_projects").failed)
        }
        #expect(calls.withLock { $0.isEmpty })
    }

    @Test func findsTheProgramThatStartedAnother() async throws {
        let me = try #require(Bundle.main.executableURL)
        // A shell with a child of its own, as an AI tool and the helper are.
        let shell = Process(), output = Pipe()
        shell.executableURL = URL(filePath: "/bin/sh")
        shell.arguments = ["-c", "/bin/sleep 60 & echo $!; wait"]
        shell.standardOutput = output
        try shell.run()
        let child = try #require(pid_t(String(decoding: output.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
        defer { kill(child, SIGTERM); shell.terminate() }
        #expect(ProcessTree.isBelow(me, pid: shell.processIdentifier) && ProcessTree.isBelow(me, pid: child))
        #expect(!ProcessTree.isBelow(URL(filePath: "/bin/sleep"), pid: child), "itself")
        #expect(!ProcessTree.isBelow(URL(filePath: "/usr/bin/true"), pid: child) && !ProcessTree.isBelow(URL(filePath: "/missing"), pid: child))
        #expect(!ProcessTree.isStartedByOwnApp(), "the tests are not in the app")
    }

    @Test(.timeLimit(.minutes(1))) func anApprovedChangeRunsByItself() async throws {
        try await connected(server(wait: .seconds(30)), as: "Some Tool") { client in
            async let answer = call(client, "delete_project", ["id": "7"])
            while try store.approvals(state: .pending).isEmpty { try await Task.sleep(for: .milliseconds(10)) }
            let approval = try store.approvals(state: .pending)[0]
            #expect(approval.requestedBy == "Some Tool" && approval.summary == "Delete project 7" && calls.withLock { $0.isEmpty })
            _ = try store.decide(approvalID: approval.id, approve: true)
            #expect(try await answer == ("Deleted.", false))
        }
        #expect(calls.withLock { $0 } == [#"{"id":"7"} by Some Tool"#])
    }

    @Test func anUndecidedChangeCanBeFinishedLater() async throws {
        try await connected(server(chat: "thread-1")) { client in
            let waiting = try await call(client, "delete_project", ["id": "7"])
            let approval = try #require(try store.approvals(state: .pending).first)
            #expect(waiting.text.contains(approval.id) && waiting.text.contains("decision_id") && approval.requestedBy == "Chat" && approval.threadID == "thread-1")
            _ = try store.decide(approvalID: approval.id, approve: true)
            #expect(try await call(client, "delete_project", ["id": "8", "decision_id": .string(approval.id)]).failed, "other arguments")
            #expect(try await call(client, "delete_project", ["id": "7", "decision_id": .string(approval.id)]) == ("Deleted.", false))
            #expect(try await call(client, "delete_project", ["id": "7", "decision_id": .string(approval.id)]).failed, "only once")
        }
        #expect(calls.withLock { $0.count } == 1)
    }

    @Test(.timeLimit(.minutes(1))) func speaksOverARealPipeAndEndsWithIt() async throws {
        let toServer = Pipe(), fromServer = Pipe()
        let transport = StdioTransport(input: FileDescriptor(rawValue: toServer.fileHandleForReading.fileDescriptor),
                                       output: FileDescriptor(rawValue: fromServer.fileHandleForWriting.fileDescriptor))
        let running = try await server().start(on: transport)
        func send(_ line: String) throws { try toServer.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8)) }
        var lines = fromServer.fileHandleForReading.bytes.lines.makeAsyncIterator()
        try send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"codex-mcp-client","version":"1"}}}"#)
        #expect(try JSONValue(parsing: #require(await lines.next()))["result"]?["serverInfo"]?["name"]?.stringValue == "Starter")
        try send(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        try send(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"list_projects","arguments":{}}}"#)
        #expect(try JSONValue(parsing: #require(await lines.next()))["id"]?.numberValue == 2)
        #expect(calls.withLock { $0 } == ["list by Codex"])
        try toServer.fileHandleForWriting.close()
        try await running.waitUntilFinished()
    }
}
