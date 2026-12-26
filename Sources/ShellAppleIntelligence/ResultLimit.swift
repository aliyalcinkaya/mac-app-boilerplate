import Foundation
import ShellCore

/// Makes a tool's result small enough for the model, and says in it what was left out.
struct ResultLimit: Sendable {
    /// Most records of a list, and most rows of a table.
    var records = 10, rows = 20

    /// `value` as text of at most about `room` letters.
    func text(_ value: JSONValue, room: Int) -> String { cutting(value, room: room).text }

    /// Also gives the value as it is in the text; nil when the text ends in the middle of it.
    func cutting(_ value: JSONValue, room: Int) -> (text: String, shown: JSONValue?) {
        var limit = self, letters = max(room, 40)
        while true {
            let (text, shown) = limit.cut(value, letters: letters)
            if text.count <= room { return (text, shown) }
            // Long texts give way first, then the length of the list, and short texts last.
            if letters > 200 { letters = max(letters * 3 / 4, 200) }
            else if limit.records > 1 || limit.rows > 1 { limit.records = max(limit.records / 2, 1); limit.rows = max(limit.rows / 2, 1) }
            else if letters > 40 { letters = 40 }
            else {
                let note = "\nLeft out: \(text.count - room) more letters. Ask for less."
                return (text.prefix(max(room - note.count, 0)) + note, nil)
            }
        }
    }

    private func cut(_ value: JSONValue, letters: Int) -> (String, JSONValue) {
        var notes: [String] = []
        var small: JSONValue
        if let text = value.stringValue { let short = shorten(text, letters); return (short, .string(short)) }
        if case .array(let items) = value { small = .array(first(of: items, "items", &notes)) }
        else if let fields = value.objectValue {
            small = .object(Dictionary(uniqueKeysWithValues: fields.map { name, value in
                if case .array(let items) = value { (name, .array(first(of: items, name, &notes))) } else { (name, value) }
            }))
        } else { small = value }
        small = shorten(all: small, letters)
        return (([small.canonicalText] + notes.sorted()).joined(separator: "\n"), small)
    }

    /// Lists of plain values stay whole: they are the names of columns.
    private func first(of items: [JSONValue], _ name: String, _ notes: inout [String]) -> [JSONValue] {
        let most: Int
        switch items.first { case .object: most = records; case .array: most = rows; default: return items }
        guard items.count > most else { return items }
        notes.append("Left out: \(items.count - most) of the \(items.count) \(name). Search, filter or add up instead of reading them all.")
        return Array(items.prefix(most))
    }

    private func shorten(all value: JSONValue, _ letters: Int) -> JSONValue {
        switch value {
        case .string(let text): .string(shorten(text, letters))
        case .array(let items): .array(items.map { shorten(all: $0, letters) })
        case .object(let fields): .object(fields.mapValues { shorten(all: $0, letters) })
        default: value
        }
    }

    private func shorten(_ text: String, _ letters: Int) -> String {
        text.count <= letters ? text : "\(text.prefix(letters))… (\(text.count - letters) more letters left out)"
    }
}
