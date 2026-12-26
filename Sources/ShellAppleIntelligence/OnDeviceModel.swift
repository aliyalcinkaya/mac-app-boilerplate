import Foundation
import FoundationModels

/// What this module needs from Apple's model. Tests stand in for it.
protocol OnDeviceModel: Sendable {
    /// Tokens for everything together: instructions, tools, the chat so far and the answer.
    var contextSize: Int { get }
    /// Nil when the model can be used now.
    var problem: ModelProblem? { get }
    func tokens(_ text: String) async -> Int
    func tokens(_ tools: [ShellTool]) async -> Int
    /// The whole answer so far, each time it grows. Runs the tools itself.
    func answer(_ prompt: String, after transcript: Transcript, tools: [ShellTool]) -> AsyncThrowingStream<String, any Error>
    func write<Content: Generable & Sendable>(_ type: Content.Type, _ prompt: String, instructions: String) async throws -> Content
}

/// Why the model cannot be used.
enum ModelProblem: Sendable, Hashable { case notSupported, turnedOff, downloading, language }

/// The model that comes with macOS.
struct SystemModel: OnDeviceModel {
    private var model: SystemLanguageModel { .default }
    var contextSize: Int { model.contextSize }

    var problem: ModelProblem? {
        switch model.availability {
        case .available: model.supportsLocale() ? nil : .language
        case .unavailable(.appleIntelligenceNotEnabled): .turnedOff
        case .unavailable(.modelNotReady): .downloading
        case .unavailable: .notSupported
        }
    }

    func tokens(_ text: String) async -> Int {
        guard #available(macOS 26.4, *), let count = try? await model.tokenCount(for: text) else { return ContextBudget.estimate(text) }
        return count
    }

    func tokens(_ tools: [ShellTool]) async -> Int {
        guard #available(macOS 26.4, *), let count = try? await model.tokenCount(for: tools as [any Tool]) else {
            return tools.reduce(0) { $0 + ContextBudget.estimate($1.name + $1.description + $1.schemaText) }
        }
        return count
    }

    func answer(_ prompt: String, after transcript: Transcript, tools: [ShellTool]) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { out in
            let task = Task {
                do {
                    let session = LanguageModelSession(model: model, tools: tools, transcript: transcript)
                    for try await snapshot in session.streamResponse(to: prompt) { out.yield(snapshot.content) }
                    out.finish()
                } catch { out.finish(throwing: error) }
            }
            out.onTermination = { _ in task.cancel() }
        }
    }

    /// The same words for the same text.
    private static var greedy: GenerationOptions {
        #if compiler(>=6.4)
        GenerationOptions(samplingMode: .greedy)
        #else
        GenerationOptions(sampling: .greedy)
        #endif
    }

    func write<Content: Generable & Sendable>(_ type: Content.Type, _ prompt: String, instructions: String) async throws -> Content {
        try await LanguageModelSession(model: model, instructions: instructions)
            .respond(to: prompt, generating: type, options: Self.greedy).content
    }
}
