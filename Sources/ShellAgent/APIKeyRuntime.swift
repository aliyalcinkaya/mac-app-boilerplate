import Foundation
import ShellCore
import Synchronization

/// Chat on the person's own Anthropic API key. Tools run in this process, through the same approval rule as everywhere else.
public struct APIKeyRuntime: AgentRuntime {
    public static let defaultModel = "claude-opus-5-6"
    public let id = "api-key"
    public var name: String { String(localized: "My own API key") }
    private let tools: ToolRunner
    private let secrets: any SecretStore
    private let model: String
    private let session: URLSession
    /// The longest reply each model allows, as the list of models said. A model that is not in here yet is asked with the usual length, and
    /// looked up when Anthropic refuses that.
    private let limits = Limits()
    private final class Limits: Sendable { let all = Mutex<[String: Int]>([:]) }
    private static let longestReply = 64000

    /// The key is read from `SecretKey.agentAPIKey` for each message. `session` is for tests.
    public init(tools: ToolRunner, secrets: any SecretStore, model: String = defaultModel,
                session: URLSession = URLSession(configuration: .ephemeral)) {
        self.tools = tools; self.secrets = secrets; self.model = model; self.session = session
    }

    public func status() async -> RuntimeStatus {
        (try? key()) == nil ? .needsSetup(String(localized: "Add your Anthropic API key.")) : .ready(detail: model)
    }

    /// Asks Anthropic which models this key may use.
    public func models() async -> [AgentModel] {
        guard let key = try? key() else { return [] }
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/models?limit=100")!, timeoutInterval: 20)
        request.setValue(Self.version, forHTTPHeaderField: "anthropic-version")
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        guard let (data, response) = try? await session.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200,
              let list = try? JSONDecoder().decode(JSONValue.self, from: data)["data"]?.arrayValue else { return [] }
        limits.all.withLock { limits in
            for model in list { if let id = model["id"]?.stringValue, let most = model["max_tokens"]?.numberValue, most >= 1 { limits[id] = Int(most) } }
        }
        return list.compactMap { model in model["id"]?.stringValue.map { AgentModel(id: $0, name: model["display_name"]?.stringValue ?? $0) } }
    }
    public var takesImages: Bool { true }

    private static let version = "2026-10-21"

    private func key() throws -> String {
        guard let key = try secrets.secret(for: SecretKey.agentAPIKey), !key.isEmpty else {
            throw ShellError(.unavailable, String(localized: "Add your Anthropic API key first."), recovery: String(localized: "Open Settings, then AI."))
        }
        return key
    }

    /// Stops a model that keeps calling tools without end, on the person's bill.
    private static let maximumSteps = 50

    public func send(_ request: AgentRequest) -> AsyncThrowingStream<AgentEvent, any Error> {
        agentStream { out in
            let key = try key()
            var messages = request.earlierTurns.drop { $0.role != .user }.map { turn in
                message(turn.role == .user ? "user" : "assistant", content(turn.text, request.earlierImages[turn.id] ?? []))
            }
            messages.append(message("user", content(request.prompt, request.images)))
            var text = ReplyText()
            for _ in 0..<Self.maximumSteps {
                var reply = MessageReader()
                do {
                    let bytes = try await open(messages: messages, system: request.systemPrompt, tools: request.usesTools ? tools.tools : [], model: request.model ?? model, key: key)
                    let buffer = LineBuffer()
                    for try await chunk in chunks(bytes) {
                        for line in buffer.add(chunk) { for event in try reply.read(line, into: &text) { out.yield(event) } }
                    }
                } catch let error as URLError where error.code == .cancelled { throw CancellationError() }
                catch { throw ShellError.wrap(error) }
                try Task.checkCancellation()
                guard reply.isComplete else { throw ShellError(.offline, String(localized: "The connection ended before the reply was complete.")) }

                switch reply.stopReason {
                case "tool_use":
                    messages.append(message("assistant", .array(reply.content)))
                    // The API wants every result of one reply in a single message.
                    var results: [JSONValue] = []
                    for call in reply.content where call["type"]?.stringValue == "tool_use" { results.append(try await run(call, threadID: request.threadID, out: out)) }
                    messages.append(message("user", .array(results)))
                case "pause_turn": messages.append(message("assistant", .array(reply.content)))
                case "refusal": throw ShellError(.notAllowed, String(localized: "Claude declined to answer this."), recovery: String(localized: "Try asking in another way."))
                case "max_tokens": throw ShellError(.failed, String(localized: "The reply was too long and was cut off."))
                case "model_context_window_exceeded":
                    throw ShellError(.failed, String(localized: "This chat is too long."), recovery: String(localized: "Start a new chat."))
                default: out.yield(.finished); return
                }
            }
            throw ShellError(.failed, String(localized: "Stopped after \(Self.maximumSteps) steps without an answer."))
        }
    }

    private func message(_ role: String, _ content: JSONValue) -> JSONValue { ["role": .string(role), "content": content] }

    /// Pictures go before the words about them, as Anthropic advises.
    private func content(_ text: String, _ images: [ChatFile]) -> JSONValue {
        images.isEmpty ? .string(text) : .array(images.map(\.imageBlock) + [["type": "text", "text": .string(text)]])
    }

    private func run(_ call: JSONValue, threadID: String?, out: AsyncThrowingStream<AgentEvent, any Error>.Continuation) async throws -> JSONValue {
        let name = call["name"]?.stringValue ?? ""
        out.yield(.toolStarted(name: name))
        var text: String, failed = false
        do {
            // The chat stays open while the approval card waits, so there is no reason to give up before the request itself expires.
            switch try await tools.callAndWait(name, arguments: call["input"] ?? [:], caller: ToolCaller(name: "Chat", threadID: threadID),
                                               limit: .seconds(Approval.lifetime)) {
            case .result(let value): text = value.stringValue ?? value.canonicalText
            case .needsApproval: text = "The person did not decide in time. Nothing was changed."; failed = true
            }
        } catch let error as CancellationError { throw error } catch {
            text = ShellError.wrap(error).message; failed = true
        }
        out.yield(.toolFinished(name: name, failed: failed))
        // The API refuses empty text.
        if text.isEmpty { text = "(empty)" }
        return ["type": "tool_result", "tool_use_id": call["id"] ?? "", "content": .string(text), "is_error": .bool(failed)]
    }

    // MARK: HTTP

    private func open(messages: [JSONValue], system: String, tools: [AgentTool], model: String, key: String) async throws -> URLSession.AsyncBytes {
        var body: [String: JSONValue] = [
            "model": .string(model), "max_tokens": .number(Double(min(Self.longestReply, limits.all.withLock { $0[model] } ?? Self.longestReply))), "stream": true, "messages": .array(messages),
            // Reuses the unchanged start of the conversation at a tenth of the price or less.
            "cache_control": ["type": "ephemeral"],
        ]
        // When a safety check declines an answer, Anthropic tries once more on another of its models. Not every model allows this.
        let hasFallback = model == Self.defaultModel
        if hasFallback { body["fallbacks"] = "default" }
        if !system.isEmpty { body["system"] = .string(system) }
        if !tools.isEmpty {
            body["tools"] = .array(tools.map {
                ["name": .string($0.name), "description": .string($0.description), "input_schema": $0.inputSchema]
            })
        }
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!, timeoutInterval: 300)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(Self.version, forHTTPHeaderField: "anthropic-version")
        if hasFallback { request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta") }
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.httpBody = Data(JSONValue.object(body).canonicalText.utf8)

        var askedForLimit = false
        for attempt in 0... {
            let (bytes, response) = try await session.bytes(for: request)
            let http = response as? HTTPURLResponse
            guard let status = http?.statusCode, status != 200 else { return bytes }
            if attempt < 2, [429, 500, 502, 503, 504, 529].contains(status) {
                let wait = http?.value(forHTTPHeaderField: "retry-after").flatMap(Double.init) ?? pow(2, Double(attempt))
                if wait <= 30 { try await Task.sleep(for: .seconds(wait)); continue }
            }
            var data = Data()
            for try await byte in bytes { data.append(byte); if data.count > 65536 { break } }
            let said = try? JSONDecoder().decode(JSONValue.self, from: data)
            if status == 400, !askedForLimit, limits.all.withLock({ $0[model] }) == nil, said?["error"]?["message"]?.stringValue?.contains("max_tokens") == true {
                askedForLimit = true
                _ = await models()
                if let most = limits.all.withLock({ $0[model] }), most < Self.longestReply {
                    body["max_tokens"] = .number(Double(most))
                    request.httpBody = Data(JSONValue.object(body).canonicalText.utf8)
                    continue
                }
            }
            throw Self.failure(status: status, body: said)
        }
        fatalError("unreachable")
    }

    static func failure(status: Int, body: JSONValue?) -> ShellError {
        let said = body?["error"]?["message"]?.stringValue ?? "HTTP \(status)"
        return switch status {
        case 401: ShellError(.signInExpired, String(localized: "Anthropic did not accept your API key."), recovery: String(localized: "Check the key in Settings."))
        case 429: ShellError(.unavailable, String(localized: "Your Anthropic account has reached its rate limit."), recovery: String(localized: "Wait a minute, then try again."))
        case 500...: ShellError(.unavailable, String(localized: "Anthropic is busy right now."), recovery: String(localized: "Try again in a moment."))
        default: ShellError(.failed, String(localized: "Anthropic refused the request: \(said)"))
        }
    }

    private func chunks(_ bytes: URLSession.AsyncBytes) -> AsyncThrowingStream<Data, any Error> {
        AsyncThrowingStream { out in
            let task = Task {
                do {
                    var line = Data()
                    for try await byte in bytes {
                        line.append(byte)
                        if byte == 10 { out.yield(line); line = Data() }
                    }
                    out.finish()
                } catch { out.finish(throwing: error) }
            }
            out.onTermination = { _ in task.cancel() }
        }
    }
}

/// Puts one streamed reply together. The content goes back to the API with the tool results, so every block is kept as it came.
struct MessageReader {
    private(set) var content: [JSONValue] = []
    private(set) var stopReason: String?
    private(set) var isComplete = false
    private var block: [String: JSONValue] = [:]
    private var input = ""

    mutating func read(_ line: String, into text: inout ReplyText) throws -> [AgentEvent] {
        guard line.hasPrefix("data:"), let event = try? JSONValue(parsing: String(line.dropFirst(5))) else { return [] }
        switch event["type"]?.stringValue {
        case "content_block_start":
            block = event["content_block"]?.objectValue ?? [:]; input = ""
            guard block["type"]?.stringValue == "text" else { break }
            text.startBlock()
            return text.add(block["text"]?.stringValue ?? "")
        case "content_block_delta":
            guard let delta = event["delta"] else { break }
            switch delta["type"]?.stringValue {
            case "text_delta": append(delta, "text"); return text.add(delta["text"]?.stringValue ?? "")
            case "thinking_delta": append(delta, "thinking")
            case "signature_delta": block["signature"] = delta["signature"]
            case "input_json_delta": input += delta["partial_json"]?.stringValue ?? ""
            default: break
            }
        case "content_block_stop":
            if block["type"]?.stringValue == "tool_use", !input.isEmpty {
                // Cut off by the length limit; the stop reason says so and the call never runs.
                block["input"] = (try? JSONValue(parsing: input)) ?? [:]
            }
            // Another model took over halfway. The API wants the first one's words back, but not its thinking or tool calls; those never run.
            if block["type"]?.stringValue == "fallback" {
                content.removeAll { ["tool_use", "thinking", "redacted_thinking", "connector_text"].contains($0["type"]?.stringValue) }
            }
            // The API refuses empty text blocks.
            if block["type"]?.stringValue != "text" || block["text"]?.stringValue?.isEmpty == false { content.append(.object(block)) }
        case "message_delta": stopReason = event["delta"]?["stop_reason"]?.stringValue ?? stopReason
        case "message_stop": isComplete = true
        case "error":
            throw APIKeyRuntime.failure(status: event["error"]?["type"]?.stringValue == "invalid_request_error" ? 400 : 529, body: event)
        default: break
        }
        return []
    }

    private mutating func append(_ delta: JSONValue, _ field: String) {
        block[field] = .string((block[field]?.stringValue ?? "") + (delta[field]?.stringValue ?? ""))
    }
}
