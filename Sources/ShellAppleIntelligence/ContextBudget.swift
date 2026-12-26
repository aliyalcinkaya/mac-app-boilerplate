import Foundation
import FoundationModels
import ShellCore

/// Shares the model's small context between the instructions, the tools, the chat so far, what tools give back and the answer.
struct ContextBudget {
    /// Kept free for the answer.
    static let answer = 700
    /// Kept free for the results of tools, when there are tools.
    static let results = 900
    /// What the framework adds around each message.
    static let perMessage = 10

    /// A guess on the safe side, for macOS before 26.4: three letters a token, and one a token outside plain Latin text.
    static func estimate(_ text: String) -> Int {
        let plain = text.utf8.count { $0 < 0x80 }
        return plain / 3 + text.unicodeScalars.count { !$0.isASCII } + 1
    }

    /// The start of `text` that fits `room` tokens, cut at a space or a new line when there is one near the end. Some languages have none.
    static func start(of text: String, room: Int, model: any OnDeviceModel) async -> String {
        var text = text, count = await model.tokens(text)
        while count > room {
            guard room > 0, text.count > 1 else { return "" }
            let cut = text.prefix(min(text.count * room / count, text.count * 9 / 10))
            text = String(cut.suffix(cut.count / 4).lastIndex(where: \.isWhitespace).map { cut[..<$0] } ?? cut)
            count = await model.tokens(text + "…")
            if count <= room { return text + "…" }
        }
        return text
    }

    /// The newest turns that fit `room` tokens, oldest first. A long one is cut to half the room, so that an answer never pushes out its
    /// question. `isWhole` is false when any part was left out.
    static func newest(of turns: [ChatMessage], room: Int, model: any OnDeviceModel) async -> (turns: [ChatMessage], isWhole: Bool) {
        var left = room, kept: [ChatMessage] = []
        for var turn in turns.reversed() {
            let most = min(left, room / 2)
            var count = await model.tokens(turn.text) + perMessage
            if count > most {
                guard most > 100 else { break }
                turn.text = await start(of: turn.text, room: most - perMessage, model: model)
                count = await model.tokens(turn.text) + perMessage
            }
            kept.insert(turn, at: 0); left -= count
        }
        return (kept, kept.map(\.text) == turns.map(\.text))
    }
}
