import Darwin
import Foundation
import ShellCore
import Testing
@testable import ShellAgent

/// Lines as Claude Code 2.1 and Codex 0.157 print them, shortened.
private let claudeReply = #"""
    {"type":"system","subtype":"init","session_id":"s-1","tools":["mcp__starter__list_projects"]}
    a notice for a terminal
    {"type":"stream_event","event":{"type":"message_start","message":{"id":"msg_0"}},"parent_tool_use_id":null}
    {"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}}
    {"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"Let me "}}}
    {"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"look."}}}
    {"type":"assistant","message":{"id":"msg_0","content":[{"type":"text","text":"Let me look."}]},"parent_tool_use_id":null}
    {"type":"assistant","message":{"id":"msg_0","content":[{"type":"tool_use","id":"toolu_1","name":"mcp__starter__list_projects","input":{}}]}}
    {"type":"user","message":{"role":"user","content":[{"tool_use_id":"toolu_1","type":"tool_result","is_error":true,"content":[]}]}}
    {"type":"stream_event","event":{"type":"message_start","message":{"id":"msg_1"}}}
    {"type":"stream_event","event":{"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}}
    {"type":"stream_event","event":{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"One\#u{2028}project."}}}
    {"duration_api_ms":31,"is_error":false,"subtype":"success","result":"One project.","type":"result"}
    """#

private let codexReply = #"""
    {"type":"thread.started","thread_id":"t-1"}
    {"type":"turn.started"}
    {"type":"item.completed","item":{"id":"w","type":"error","message":"Codex is ignoring 1 unrecognized configuration setting"}}
    {"type":"error","message":"Reconnecting... 2/5"}
    {"type":"item.started","item":{"id":"item_0","type":"mcp_tool_call","server":"starter","tool":"list_projects","status":"in_progress"}}
    {"type":"item.completed","item":{"id":"item_0","type":"mcp_tool_call","server":"starter","tool":"list_projects","status":"completed"}}
    {"type":"item.completed","item":{"id":"item_1","type":"agent_message","text":"You have"}}
    {"type":"item.completed","item":{"id":"item_2","type":"agent_message","text":"one project."}}
    {"type":"turn.completed","usage":{}}
    """#

struct ClaudeCodeRuntimeTests {
    @Test func streamsTextToolsAndSession() async throws {
        let tool = try FakeTool("claude", "cp \"$(sed -n '/--system-prompt-file/{n;p;}' \"$FAKE/args$n\")\" \"$FAKE/system\"; cat \"$FAKE/reply\"")
        try tool.write("reply", claudeReply)
        let runtime = ClaudeCodeRuntime(server: testServer, directory: tool.work, shell: tool.shell)
        let events = try await collect(runtime.send(AgentRequest(prompt: "secret prompt", systemPrompt: "secret rules", threadID: "thread-1")))
        #expect(events == [.session("s-1"), .text("Let me "), .text("look."), .toolStarted(name: "list_projects"),
                           .toolFinished(name: "list_projects", failed: true), .text("\n\nOne\u{2028}project."), .finished])

        let arguments = tool.arguments()
        #expect(!arguments.joined().contains("secret"), "other users of the Mac can read arguments")
        #expect(tool.read("input1") == "secret prompt" && tool.read("system") == "secret rules")
        #expect(arguments[try #require(arguments.firstIndex(of: "--tools")) + 1] == "", "no tools of its own")
        #expect(arguments.contains("--strict-mcp-config") && !arguments.contains("--resume"))
        let config = try JSONValue(parsing: arguments[try #require(arguments.firstIndex(of: "--mcp-config")) + 1])
        #expect(config["mcpServers"]?["starter"]?["command"]?.stringValue == testServer.command)
        let variables = config["mcpServers"]?["starter"]?["env"]
        #expect(variables?[MCPServerInfo.callerVariable] == "Chat" && variables?[MCPServerInfo.threadVariable] == "thread-1")
        #expect(try FileManager.default.contentsOfDirectory(atPath: tool.work.path).isEmpty, "the instructions file is gone")
    }

    @Test func offersNoToolsWhenNoneAreWanted() async throws {
        let claude = try FakeTool("claude", "cat \"$FAKE/reply\""), codex = try FakeTool("codex", "cat \"$FAKE/reply\"")
        try claude.write("reply", claudeReply); try codex.write("reply", codexReply)
        let request = AgentRequest(prompt: "Write a query", usesTools: false)
        _ = try await collect(ClaudeCodeRuntime(server: testServer, directory: claude.work, shell: claude.shell).send(request))
        _ = try await collect(CodexRuntime(server: testServer, directory: codex.work, shell: codex.shell).send(request))
        let arguments = claude.arguments(), servers = try #require(arguments.firstIndex(of: "--mcp-config")) + 1, tools = try #require(arguments.firstIndex(of: "--tools")) + 1
        #expect(arguments[servers] == #"{"mcpServers":{}}"# && !arguments.contains("--allowedTools"))
        #expect(arguments.contains("--strict-mcp-config") && arguments[tools].isEmpty)
        #expect(!codex.arguments().contains { $0.contains("mcp_servers") } && codex.arguments().contains("features.shell_tool=false"))
    }

    @Test func resumesAndStartsOverWhenTheSessionIsGone() async throws {
        let tool = try FakeTool("claude", """
            if [ $n = 1 ]; then echo '{"type":"result","subtype":"error_during_execution","is_error":true,"errors":["No conversation found with session ID: old"]}'; exit 1; fi
            cat "$FAKE/reply"
            """)
        try tool.write("reply", claudeReply)
        let thread = "t"
        let history = [ChatMessage(threadID: thread, role: .user, text: "Hello"), ChatMessage(threadID: thread, role: .assistant, text: "Hi there"),
                       ChatMessage(threadID: thread, role: .user, text: "And now?")]
        let runtime = ClaudeCodeRuntime(server: testServer, directory: tool.work, shell: tool.shell)
        let events = try await collect(runtime.send(AgentRequest(prompt: "And now?", history: history, session: "old")))
        #expect(events.last == .finished && events.first == .session("s-1"))
        #expect(tool.arguments(1).suffix(2) == ["--resume", "old"] && tool.read("input1") == "And now?")
        #expect(!tool.arguments(2).contains("--resume"))
        #expect(tool.read("input2").contains("Assistant: Hi there") && tool.read("input2").components(separatedBy: "And now?").count == 2)
    }

    @Test func saysWhenSignInIsNeeded() async throws {
        let tool = try FakeTool("claude", """
            if [ "$1" = auth ]; then echo '{"loggedIn":false,"authMethod":"none"}'; exit 1; fi
            echo '{"type":"assistant","error":"authentication_failed","message":{"id":"x","content":[{"type":"text","text":"Not logged in"}]}}'
            echo '{"type":"result","subtype":"success","is_error":true,"result":"Not logged in"}'; exit 1
            """)
        let runtime = ClaudeCodeRuntime(server: testServer, directory: tool.work, shell: tool.shell)
        guard case .needsSetup = await runtime.status() else { Issue.record("should need setup"); return }
        let error = await #expect(throws: ShellError.self) { try await collect(runtime.send(AgentRequest(prompt: "x"))) }
        #expect(error?.kind == .signInExpired)
    }

    @Test func aCrashIsAnErrorWithItsReason() async throws {
        let tool = try FakeTool("claude", "echo 'Error: out of cheese' >&2; exit 3")
        let runtime = ClaudeCodeRuntime(server: testServer, directory: tool.work, shell: tool.shell)
        let error = await #expect(throws: ShellError.self) { try await collect(runtime.send(AgentRequest(prompt: "x"))) }
        #expect(error?.message.contains("out of cheese") == true)
    }

    @Test func notInstalled() async throws {
        let runtime = ClaudeCodeRuntime(server: testServer, directory: .temporaryDirectory, shell: ShellEnvironment(["PATH": "/nowhere"]))
        #expect(await runtime.status() == .notInstalled)
        let error = await #expect(throws: ShellError.self) { try await collect(runtime.send(AgentRequest(prompt: "x"))) }
        #expect(error?.kind == .unavailable)
    }

    /// The grandchild ignores a polite request and sits in a process group of its own, as the tools' own children do.
    @Test(.timeLimit(.minutes(1))) func cancellingEndsTheWholeTree() async throws {
        let tool = try FakeTool("claude", """
            /usr/bin/perl -e 'setpgrp(0,0); $SIG{TERM}="IGNORE"; open(F,">","$ENV{FAKE}/grandchild"); print F $$; close F; sleep 120' &
            echo $$ > "$FAKE/child"; echo '{"type":"system","subtype":"init","session_id":"s"}'; wait; sleep 120
            """)
        let runtime = ClaudeCodeRuntime(server: testServer, directory: tool.work, shell: tool.shell)
        let task = Task { try await collect(runtime.send(AgentRequest(prompt: "x"))) }
        while tool.read("grandchild").isEmpty || tool.read("child").isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        let pids = [tool.read("child"), tool.read("grandchild")].compactMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        #expect(pids.count == 2 && pids.allSatisfy { kill($0, 0) == 0 })
        task.cancel()
        while pids.contains(where: { kill($0, 0) == 0 }) { try await Task.sleep(for: .milliseconds(50)) }
    }
}

struct CodexRuntimeTests {
    @Test func streamsAndStaysInItsBox() async throws {
        let tool = try FakeTool("codex", "cat \"$FAKE/reply\"")
        try tool.write("reply", codexReply)
        let runtime = CodexRuntime(server: testServer, directory: tool.work, shell: tool.shell)
        let events = try await collect(runtime.send(AgentRequest(prompt: "secret prompt", session: "t-0", systemPrompt: "secret rules", threadID: "thread-1")))
        #expect(events == [.session("t-1"), .toolStarted(name: "list_projects"), .toolFinished(name: "list_projects", failed: false),
                           .text("You have"), .text("\n\none project."), .finished])
        let arguments = tool.arguments()
        #expect(arguments.prefix(2) == ["exec", "resume"] && arguments.suffix(2) == ["t-0", "-"])
        #expect(arguments.contains("sandbox_mode=\"read-only\"") && arguments.contains("features.shell_tool=false"))
        #expect(arguments.contains("skills.include_instructions=false"), "the person's own skills stay out")
        #expect(arguments.contains { $0.hasPrefix("mcp_servers.starter={command=\"/Applications/Star ter.app/helper\",args=[\"--mcp\"]") && $0.contains("SHELL_MCP_THREAD=\"thread-1\"") })
        #expect(!arguments.joined().contains("secret"))
        #expect(tool.read("input1").contains("secret rules") && tool.read("input1").hasSuffix("secret prompt"))
    }

    @Test func startsOverWhenTheThreadIsGoneAndReportsFailure() async throws {
        let tool = try FakeTool("codex", """
            if [ $n = 1 ]; then echo 'Error: thread/resume: no rollout found for thread id old' >&2; exit 1; fi
            echo '{"type":"turn.failed","error":{"message":"usage limit reached"}}'; exit 1
            """)
        let runtime = CodexRuntime(server: testServer, directory: tool.work, shell: tool.shell)
        let error = await #expect(throws: ShellError.self) { try await collect(runtime.send(AgentRequest(prompt: "x", session: "old"))) }
        #expect(error?.message.contains("usage limit reached") == true)
        #expect(!tool.arguments(2).contains("resume"))
    }

    @Test func statusFollowsTheSignIn() async throws {
        let yes = try FakeTool("codex", "exit 0"), no = try FakeTool("codex", "echo 'Not logged in' >&2; exit 1")
        guard case .ready = await CodexRuntime(server: testServer, directory: yes.work, shell: yes.shell).status() else { Issue.record("ready"); return }
        guard case .needsSetup = await CodexRuntime(server: testServer, directory: no.work, shell: no.shell).status() else { Issue.record("setup"); return }
    }
}

@Test func linesSplitOnlyOnNewlines() {
    let buffer = LineBuffer()
    #expect(buffer.add(Data("a\u{2028}b".utf8)) == [])
    #expect(buffer.add(Data("c\n\nd".utf8)) == ["a\u{2028}bc", ""])
    #expect(buffer.rest() == ["d"] && buffer.rest() == [])
}
