import Foundation

// MARK: - Short texts by a model

/// What a longer text says, in a sentence and a few points.
public struct NoteSummary: Codable, Sendable, Hashable {
    public var gist: String
    public var points: [String]
    public init(gist: String, points: [String] = []) { self.gist = gist; self.points = points }
    /// The gist as a paragraph and the points as a list.
    public var markdown: String { ([gist] + (points.isEmpty ? [] : [points.map { "- " + $0 }.joined(separator: "\n")])).joined(separator: "\n\n") }
}

/// Writes titles and summaries. What it gives is a suggestion: show a summary before anything is saved.
public protocol TextAssistant: Sendable {
    /// Who writes them, as people know it, such as "Apple Intelligence".
    var name: String { get }
    /// Whether it can be used now. The person can turn a model on or off while the app runs.
    func isAvailable() async -> Bool
    /// A few words for a list. Nil when there is no good one, so the caller keeps what it has.
    func title(for text: String) async -> String?
    func summary(of text: String) async throws -> NoteSummary
}

// MARK: - Dictation

/// What dictation reports while the person speaks.
public enum DictationEvent: Sendable, Hashable {
    /// macOS is still getting the language, from 0 to 1. Nil when the length is unknown.
    case preparing(Double?)
    /// The microphone is on.
    case listening
    /// Everything heard since the start. It replaces the text before it, and the last words can still change.
    case text(String)
}

/// Turns speech into text on this Mac.
public protocol Dictation: Sendable {
    /// Asks for the microphone if needed and listens until `stop`. Cancelling the task that reads the stream drops what is not reported yet.
    func start() -> AsyncThrowingStream<DictationEvent, any Error>
    /// Turns the microphone off. The stream reports the last words, then ends.
    func stop()
}
