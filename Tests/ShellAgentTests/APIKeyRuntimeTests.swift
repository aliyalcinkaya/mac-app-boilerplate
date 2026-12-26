import Foundation
import ShellCore
import ShellTesting
import Synchronization
import Testing
@testable import ShellAgent

/// Answers instead of the network. Each test has its own key, so tests can run side by side.
final class FakeAPI: URLProtocol, @unchecked Sendable {
    struct Answer { var status = 200; var body: String }
    struct Log { var answers: [Answer]; var requests: [JSONValue] = [] ; var headers: [String: String] = [:] }
    static let logs = Mutex<[String: Log]>([:])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var data = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(contentsOf: buffer[..<count]) }
        }
        let headers = request.allHTTPHeaderFields ?? [:]
        let key = request.value(forHTTPHeaderField: "x-api-key") ?? ""
        let body = (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
        let answer = Self.logs.withLock { logs in
            logs[key]?.requests.append(body); logs[key]?.headers = headers
            return logs[key]?.answers.isEmpty == false ? logs[key]?.answers.removeFirst() : nil
        } ?? Answer(status: 400, body: #"{"error":{"message":"unexpected request"}}"#)
        let response = HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: nil, headerFields: ["retry-after": "0"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(answer.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private func reply(_ stop: String, _ blocks: String) -> String {
    #"""
    event: message_start
    data: {"type":"message_start","message":{"id":"m"}}

    data: {"type":"ping"}

    \#(blocks)
    data: {"type":"message_delta","delta":{"stop_reason":"\#(stop)"}}

    data: {"type":"message_stop"}


    """#
}
private func text(_ text: String) -> String {
    """
    data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}
    data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"\(text)"}}
    data: {"type":"content_block_stop","index":0}

    """
}
private func tool(_ name: String, id: String = "toolu_1") -> String {
    #"""
    data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"","signature":""}}
    data: {"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"sig"}}
    data: {"type":"content_block_stop","index":0}
    data: {"type":"content_block_start","index":1,"content_block":{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":{}}}
    data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"{\"id\":"}}
    data: {"type":"content_block_delta","index":1,"delta":{"type":"input_json_delta","partial_json":"\"7\"}"}}
    data: {"type":"content_block_stop","index":1}

    """#
}

struct APIKeyRuntimeTests {
    let key = UUID().uuidString
    let store = InMemoryStore()

    private func runtime(_ answers: [FakeAPI.Answer], ran: @escaping @Sendable (JSONValue, ToolCaller) -> Void = { _, _ in }) -> APIKeyRuntime {
        FakeAPI.logs.withLock { $0[key] = FakeAPI.Log(answers: answers) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeAPI.self]
        let tools = [false, true].map { changes in
            AgentTool(name: changes ? "delete_project" : "get_project", description: "A tool", inputSchema: ["type": "object"], changesData: changes) {
                ran($0, $1); return "done"
            }
        }
        return APIKeyRuntime(tools: ToolRunner(tools: tools, store: store), secrets: InMemorySecrets([SecretKey.agentAPIKey: key]),
                             session: URLSession(configuration: configuration))
    }
    private var requests: [JSONValue] { FakeAPI.logs.withLock { $0[key]?.requests ?? [] } }

    @Test func runsToolsAndSendsEverythingBack() async throws {
        let calls = Calls()
        let runtime = runtime([.init(body: reply("tool_use", text("Looking.") + tool("get_project"))), .init(body: reply("end_turn", text("Found it.")))]) { calls.add($0, $1) }
        let history = [ChatMessage(threadID: "t", role: .assistant, text: "Welcome"), ChatMessage(threadID: "t", role: .user, text: "Hi"),
                       ChatMessage(threadID: "t", role: .error, text: "Oops"), ChatMessage(threadID: "t", role: .assistant, text: "Hello")]
        let events = try await collect(runtime.send(AgentRequest(prompt: "Find 7", history: history, systemPrompt: "Be kind")))
        #expect(events == [.text("Looking."), .toolStarted(name: "get_project"), .toolFinished(name: "get_project", failed: false),
                           .text("\n\nFound it."), .finished])
        #expect(calls.all == ["Chat {\"id\":\"7\"}"])

        #expect(requests.count == 2)
        let first = requests[0]
        #expect(first["model"]?.stringValue == "claude-opus-5-6" && first["system"]?.stringValue == "Be kind" && first["stream"]?.boolValue == true)
        #expect(first["messages"]?.arrayValue?.compactMap { $0["content"]?.stringValue } == ["Hi", "Hello", "Find 7"])
        let second = try #require(requests[1]["messages"]?.arrayValue)
        #expect(second.count == 5)
        #expect(second[3]["content"]?.arrayValue?.compactMap { $0["type"]?.stringValue } == ["text", "thinking", "tool_use"])
        #expect(second[3]["content"]?.arrayValue?[1]["signature"]?.stringValue == "sig", "thinking goes back unchanged")
        let result = second[4]["content"]?.arrayValue?[0]
        #expect(result?["tool_use_id"]?.stringValue == "toolu_1" && result?["content"]?.stringValue == "done" && result?["is_error"]?.boolValue == false)
    }

    /// A safety check stopped the first model after it had asked for a tool, and another model went on.
    @Test func aModelThatTookOverLeavesTheFirstOnesToolCallsBehind() async throws {
        let calls = Calls(), handover = """
            data: {"type":"content_block_start","index":3,"content_block":{"type":"fallback","from":{"model":"a"},"to":{"model":"b"}}}
            data: {"type":"content_block_stop","index":3}

            """
        let blocks = text("Looking.") + tool("delete_project", id: "first") + handover + tool("get_project", id: "second")
        let runtime = runtime([.init(body: reply("tool_use", blocks)), .init(body: reply("end_turn", text("Found it.")))]) { calls.add($0, $1) }
        let events = try await collect(runtime.send(AgentRequest(prompt: "Find 7")))
        #expect(events.contains(.toolStarted(name: "get_project")) && !events.contains(.toolStarted(name: "delete_project")))
        #expect(try calls.all.count == 1 && store.approvals(state: .pending).isEmpty)
        let sent = try #require(requests.last?["messages"]?.arrayValue)
        #expect(sent[1]["content"]?.arrayValue?.compactMap { $0["type"]?.stringValue } == ["text", "fallback", "thinking", "tool_use"])
        #expect(sent[2]["content"]?.arrayValue?.map { $0["tool_use_id"]?.stringValue } == ["second"])
    }

    @Test func offersNoToolsWhenNoneAreWanted() async throws {
        let runtime = runtime([.init(body: reply("end_turn", text("Hi"))), .init(body: reply("end_turn", text("Hi")))]) { _, _ in }
        _ = try await collect(runtime.send(AgentRequest(prompt: "x")))
        _ = try await collect(runtime.send(AgentRequest(prompt: "x", usesTools: false)))
        #expect(requests.map { $0["tools"] != nil } == [true, false])
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false]) func aChangeWaitsForThePerson(approve: Bool) async throws {
        let calls = Calls()
        let runtime = runtime([.init(body: reply("tool_use", tool("delete_project"))), .init(body: reply("end_turn", text("Ok.")))]) { calls.add($0, $1) }
        async let events = collect(runtime.send(AgentRequest(prompt: "Delete 7", threadID: "thread-1")))
        while try store.approvals(state: .pending).isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        let request = try store.approvals(state: .pending)[0]
        #expect(calls.all.isEmpty && request.requestedBy == "Chat" && request.threadID == "thread-1")
        _ = try store.decide(approvalID: request.id, approve: approve)
        #expect(try await events.contains(.toolFinished(name: "delete_project", failed: !approve)))
        #expect(calls.all.count == (approve ? 1 : 0))
    }

    @Test(.timeLimit(.minutes(1))) func cancellingWithdrawsTheRequest() async throws {
        let runtime = runtime([.init(body: reply("tool_use", tool("delete_project")))])
        let task = Task { try await collect(runtime.send(AgentRequest(prompt: "Delete 7"))) }
        while try store.approvals(state: .pending).isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        task.cancel()
        while try store.approvals(state: .expired).isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(requests.count == 1)
    }

    @Test func triesAgainWhenBusyThenAnswers() async throws {
        let runtime = runtime([.init(status: 529, body: "{}"), .init(body: reply("end_turn", text("Hi")))])
        #expect(try await collect(runtime.send(AgentRequest(prompt: "x"))).text == "Hi")
    }

    @Test(arguments: [(401, "{}", ShellError.Kind.signInExpired), (400, #"{"error":{"message":"bad thing"}}"#, .failed),
                      (200, reply("refusal", ""), .notAllowed), (200, reply("max_tokens", text("cut")), .failed),
                      (200, text("no end"), .offline), (200, #"data: {"type":"error","error":{"type":"overloaded_error"}}"# + "\n", .unavailable)])
    func failuresAreNeverAFinishedReply(status: Int, body: String, kind: ShellError.Kind) async throws {
        let error = await #expect(throws: ShellError.self) { try await collect(runtime([.init(status: status, body: body)]).send(AgentRequest(prompt: "x"))) }
        #expect(error?.kind == kind)
        #expect(error?.message.contains(key) == false)
    }

    @Test func needsAKey() async throws {
        let runtime = APIKeyRuntime(tools: ToolRunner(tools: [], store: store), secrets: InMemorySecrets())
        guard case .needsSetup = await runtime.status() else { Issue.record("needs setup"); return }
        await #expect(throws: ShellError.self) { try await collect(runtime.send(AgentRequest(prompt: "x"))) }
    }
}

final class Calls: Sendable {
    private let calls = Mutex<[String]>([])
    func add(_ arguments: JSONValue, _ caller: ToolCaller) { calls.withLock { $0.append("\(caller.name) \(arguments.canonicalText)") } }
    var all: [String] { calls.withLock { $0 } }
}
