import Foundation
import GRDB
import ShellCore

/// Every table as one JSON file and one CSV file: the app's in `Records`, the shell's in `App`.
enum RecordExport {
    static func write(_ pool: DatabasePool, to folder: URL) throws {
        // One read, so all tables show the same moment.
        try pool.read { db in
            for table in try Schema.tables(db) where table != "shell_attachment" {
                let isShell = Schema.area(ofTable: table) != .records
                let place = folder.appending(path: isShell ? "App" : "Records", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
                let name = isShell ? String(table.dropFirst(Schema.prefix.count)) : table.replacing("/", with: "-")
                try write(table, db, nested: isShell ? nested : [], json: place.appending(path: name + ".json"), csv: place.appending(path: name + ".csv"))
            }
            try writeAttachments(db, to: folder.appending(path: "App/Attachments", directoryHint: .isDirectory))
        }
    }

    /// Files a person can open, named after the attachment. The start of its id tells two of the same name apart.
    private static func writeAttachments(_ db: Database, to folder: URL) throws {
        let messages = try ChatMessage.fetchCursor(db, sql: "SELECT * FROM shell_message WHERE attachments <> '[]'")
        while let message = try messages.next() {
            for attachment in message.attachments {
                guard let data = try Data.fetchOne(db, sql: "SELECT data FROM shell_attachment WHERE id = ?", arguments: [attachment.id]) else { continue }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                // Of a document only the text was kept.
                let isPlain = attachment.kind == .image || attachment.name.lowercased().hasSuffix(".txt")
                try data.write(to: folder.appending(path: "\(attachment.id.prefix(8)) \(short(attachment.name.replacing("/", with: "-")))\(isPlain ? "" : ".txt")"))
            }
        }
    }

    /// A file name has room for 255 UTF-16 units, and the export adds a few. The ending stays, because it says what the file is.
    private static func short(_ name: String) -> String {
        let end = name.suffix(20)
        var start = name.dropLast(20)
        while !start.isEmpty, "\(start)\(end)".decomposedStringWithCanonicalMapping.utf16.count > 240 { start.removeLast() }
        return "\(start)\(end)"
    }

    /// The shell's columns that hold JSON. All other text stays text, also a note that looks like JSON.
    private static let nested: Set = ["arguments", "attachments", "value", "route"]

    /// Row by row, so a large table does not have to fit in memory.
    private static func write(_ table: String, _ db: Database, nested: Set<String>, json: URL, csv: URL) throws {
        let json = try open(json), csv = try open(csv)
        defer { try? json.close(); try? csv.close() }
        try csv.write(contentsOf: line(db.columns(in: table).map(\.name)))
        try json.write(contentsOf: Data("[".utf8))
        let rows = try Row.fetchCursor(db, sql: "SELECT * FROM \(table.quotedDatabaseIdentifier)")
        var first = true
        while let row = try rows.next() {
            var object: [String: Any] = [:]
            var fields: [String] = []
            for (column, value) in row {
                object[column] = jsonObject(value, isNested: nested.contains(column))
                fields.append(text(value) ?? "")
            }
            let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
            try json.write(contentsOf: Data((first ? "\n" : ",\n").utf8) + data)
            try csv.write(contentsOf: line(fields))
            first = false
        }
        try json.write(contentsOf: Data("\n]\n".utf8))
    }

    private static func open(_ url: URL) throws -> FileHandle {
        try Data().write(to: url)
        return try FileHandle(forWritingTo: url)
    }

    private static func text(_ value: DatabaseValue) -> String? {
        switch value.storage {
        case .null: nil
        case .int64(let v): String(v)
        case .double(let v): String(v)
        case .string(let v): v
        case .blob(let v): String(data: v, encoding: .utf8) ?? v.base64EncodedString()
        }
    }

    private static func jsonObject(_ value: DatabaseValue, isNested: Bool) -> Any {
        switch value.storage {
        case .int64(let v): return v
        case .double(let v) where v.isFinite: return v
        default:
            guard let text = text(value) else { return NSNull() }
            return isNested ? (try? JSONSerialization.jsonObject(with: Data(text.utf8))) ?? text : text
        }
    }

    private static func line(_ fields: [String]) -> Data {
        Data((fields.map { field in
            field.contains { $0 == "," || $0 == "\"" || $0.isNewline } ? "\"" + field.replacing("\"", with: "\"\"") + "\"" : field
        }.joined(separator: ",") + "\r\n").utf8)
    }
}
