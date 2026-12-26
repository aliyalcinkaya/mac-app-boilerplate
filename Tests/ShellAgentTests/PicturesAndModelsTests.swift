import Foundation
import ShellCore
import ShellTesting
import Testing
@testable import ShellAgent

private func picture(_ name: String, _ type: String = "image/png") -> ChatFile { ChatFile(ChatAttachment(name: name, kind: .image, type: type), data: Data(name.utf8)) }

struct PicturesAndModelsTests {
    /// A question about a picture, after an earlier one about another picture.
    private var request: AgentRequest {
        var request = AgentRequest(prompt: "And this one?", history: [ChatMessage(id: "old", threadID: "t", role: .user, text: "What is this?"),
                                                                       ChatMessage(threadID: "t", role: .assistant, text: "A chart.")])
        request.images = [picture("new")]
        request.earlierImages = ["old": [picture("old", "image/jpeg")]]
        return request
    }

    @Test func claudeCodeGetsPicturesAsBlocks() async throws {
        let tool = try FakeTool("claude", #"echo '{"type":"system","subtype":"init","session_id":"s"}'; echo '{"type":"result","subtype":"success","result":"ok"}'"#)
        let runtime = ClaudeCodeRuntime(server: testServer, directory: tool.work, shell: tool.shell)
        var asked = request
        asked.model = "opus"
        _ = try await collect(runtime.send(asked))
        #expect(tool.arguments().joined(separator: " ").contains("--model opus --input-format stream-json"))
        let sent = try JSONValue(parsing: tool.read("input1")), content = try #require(sent["message"]?["content"]?.arrayValue)
        #expect(sent["type"]?.stringValue == "user" && content.map { $0["type"]?.stringValue } == ["image", "image", "text"])
        #expect(content[0]["source"]?["media_type"]?.stringValue == "image/jpeg" && content[1]["source"]?["data"]?.stringValue == Data("new".utf8).base64EncodedString())
        #expect(content[2]["text"]?.stringValue?.hasSuffix("And this one?") == true)

        // The session already has the earlier picture. Without a new one the words go as they always did.
        asked.session = "s"
        _ = try await collect(runtime.send(asked))
        #expect(try JSONValue(parsing: tool.read("input2"))["message"]?["content"]?.arrayValue?.count == 2)
        asked.images = []; asked.model = nil
        _ = try await collect(runtime.send(asked))
        #expect(tool.read("input3") == "And this one?" && !tool.arguments(3).contains("--input-format") && !tool.arguments(3).contains("--model"))
    }

    @Test func codexGetsPicturesAsFilesThatDoNotStay() async throws {
        let tool = try FakeTool("codex", #"""
            i=0; for a in "$@"; do [ "$last" = --image ] && { i=$((i + 1)); cp "$a" "$FAKE/seen$n-$i"; }; last="$a"; done
            echo '{"type":"thread.started","thread_id":"t-1"}'; echo '{"type":"turn.completed","usage":{}}'
            """#)
        let runtime = CodexRuntime(server: testServer, directory: tool.work, shell: tool.shell)
        var asked = request
        asked.model = "some-model"
        _ = try await collect(runtime.send(asked))
        #expect(tool.read("seen1-1") == "old" && tool.read("seen1-2") == "new")
        #expect(tool.arguments().first == "exec" && tool.arguments().last == "-", "the prompt still comes from the input")
        #expect(tool.arguments().joined(separator: " ").contains("--model some-model"))
        #expect(try FileManager.default.contentsOfDirectory(atPath: tool.work.path).isEmpty)

        asked.session = "t-1"
        _ = try await collect(runtime.send(asked))
        #expect(tool.arguments(2).prefix(3) == ["exec", "resume", "--image"] && tool.read("seen2-1") == "new" && tool.read("seen2-2").isEmpty)
    }

    @Test func codexSaysWhichModelsItHas() async throws {
        let tool = try FakeTool("codex", #"""
            echo '{"models":[{"slug":"m-2","display_name":"M 2","visibility":"list"},{"slug":"m-review","display_name":"R","visibility":"hide"},{"slug":"m-1","visibility":"list"}]}'
            """#)
        let models = await CodexRuntime(server: testServer, directory: tool.work, shell: tool.shell).models()
        #expect(models == [AgentModel(id: "m-2", name: "M 2"), AgentModel(id: "m-1", name: "m-1")])
        let old = try FakeTool("codex", "echo 'error: unrecognized subcommand' >&2; exit 2")
        let none = await CodexRuntime(server: testServer, directory: old.work, shell: old.shell).models()
        #expect(none.isEmpty)
    }

    @Test func theAPIGetsPicturesAndTheChosenModel() async throws {
        let key = "key-\(UUID().uuidString)", secrets = InMemorySecrets()
        try secrets.set(key, for: SecretKey.agentAPIKey)
        let done = "data: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"end_turn\"}}\n\ndata: {\"type\":\"message_stop\"}\n\n"
        FakeAPI.logs.withLock { $0[key] = .init(answers: [.init(body: #"{"data":[{"type":"model","id":"claude-a","display_name":"Claude A","max_tokens":8192}]}"#), .init(body: done)]) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeAPI.self]
        let runtime = APIKeyRuntime(tools: ToolRunner(tools: [], store: InMemoryStore()), secrets: secrets, session: URLSession(configuration: configuration))
        let models = await runtime.models()
        #expect(models == [AgentModel(id: "claude-a", name: "Claude A")])
        var asked = request
        asked.model = "claude-a"
        _ = try? await collect(runtime.send(asked))
        let body = try #require(FakeAPI.logs.withLock { $0[key]?.requests.last })
        #expect(body["model"]?.stringValue == "claude-a")
        #expect(body["max_tokens"]?.numberValue == 8192, "no more than the model allows")
        let messages = try #require(body["messages"]?.arrayValue)
        #expect(messages.count == 3)
        for (message, name) in [(messages[0], "old"), (messages[2], "new")] {
            #expect(message["content"]?.arrayValue?.first?["source"]?["data"]?.stringValue == Data(name.utf8).base64EncodedString())
        }
        #expect(messages[1]["content"]?.stringValue == "A chart.")
    }
}
