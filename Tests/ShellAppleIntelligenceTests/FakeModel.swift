import Foundation
import FoundationModels
import ShellCore
import Synchronization
import Testing
@testable import ShellAppleIntelligence

/// Stands in for Apple's model: one token for every four letters, and answers from a script.
final class FakeModel: OnDeviceModel {
    /// What the runtime handed over for one answer.
    struct Request: Sendable { var prompt: String, transcript: Transcript, tools: [ShellTool] }
    typealias Script = @Sendable (Request, _ say: @Sendable (String) -> Void) async throws -> Void

    let contextSize: Int
    let problem: ModelProblem?
    private let scripts: Mutex<[Script]>
    private let log = Mutex<[Request]>([])
    private let writer: @Sendable (String) throws -> any Sendable
    private let written = Mutex<[String]>([])

    init(contextSize: Int = 4096, problem: ModelProblem? = nil, write: @escaping @Sendable (String) throws -> any Sendable = { _ in throw ModelFailure.busy },
         _ scripts: Script...) {
        self.contextSize = contextSize; self.problem = problem; writer = write; self.scripts = Mutex(scripts)
    }

    var requests: [Request] { log.withLock { $0 } }
    var texts: [String] { written.withLock { $0 } }
    func tokens(_ text: String) async -> Int { (text.count + 3) / 4 }
    func tokens(_ tools: [ShellTool]) async -> Int { tools.count * 90 }

    func answer(_ prompt: String, after transcript: Transcript, tools: [ShellTool]) -> AsyncThrowingStream<String, any Error> {
        let request = Request(prompt: prompt, transcript: transcript, tools: tools)
        log.withLock { $0.append(request) }
        let script = scripts.withLock { $0.isEmpty ? nil : $0.removeFirst() }
        return AsyncThrowingStream { out in
            let task = Task {
                do { try await script?(request) { out.yield($0) }; out.finish() } catch { out.finish(throwing: error) }
            }
            out.onTermination = { _ in task.cancel() }
        }
    }

    func write<Content: Generable & Sendable>(_ type: Content.Type, _ prompt: String, instructions: String) async throws -> Content {
        written.withLock { $0.append(prompt) }
        return try writer(prompt) as! Content
    }
}

extension FakeModel.Request {
    /// As the model calls a tool, with an error wrapped the way the framework does it.
    @discardableResult func call(_ name: String, _ json: String = "{}") async throws -> String {
        let tool = try #require(tools.first { $0.name == name })
        do { return try await tool.call(arguments: GeneratedContent(json: json)) } catch { throw LanguageModelSession.ToolCallError(tool: tool, underlyingError: error) }
    }
    var turns: [String] {
        transcript.compactMap { entry in
            switch entry {
            case .prompt(let prompt): "user: " + Self.text(prompt.segments)
            case .response(let response): "assistant: " + Self.text(response.segments)
            default: nil
            }
        }
    }
    var system: String { if case .instructions(let entry) = transcript.first { Self.text(entry.segments) } else { "" } }
    private static func text(_ segments: [Transcript.Segment]) -> String {
        segments.map { if case .text(let text) = $0 { text.content } else { "" } }.joined()
    }
}
