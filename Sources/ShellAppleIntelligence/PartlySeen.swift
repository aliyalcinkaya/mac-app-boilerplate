import Foundation
import ShellCore
import Synchronization

/// Records of which the model does not have every text in front of it. It must not write such a text back, or the rest would be lost.
/// Works on what tools give back and ask for, so it holds for every tool of every app.
struct PartlySeen: Codable, Sendable, Equatable {
    struct Record: Codable, Sendable, Equatable {
        /// Its ids, or its names when it has none. Tells records apart.
        var key: Set<String>
        /// Everything a tool could call it by.
        var names: Set<String>
        /// Fields the model has as they are, and fields of which it lacks something.
        var whole: Set<String>, missing: Set<String>
    }
    private(set) var records: [Record] = []

    /// Compares what a tool gave with what the model got to read. `shown` is nil when too little was left to tell.
    static func records(in value: JSONValue, shown: JSONValue?, arguments: JSONValue) -> [Record] {
        var found: [Record] = []
        let asked = arguments.objectValue ?? [:]
        func visit(_ value: JSONValue, _ shown: JSONValue?, ids: Set<String>, names: Set<String>, isRoot: Bool = false) {
            switch value {
            case .object(let fields):
                let ownIDs = texts(fields) { isID($0) }, ownNames = texts(fields) { isID($0) || isName($0) }
                let ids = isRoot || ownNames.isEmpty ? ids.union(ownIDs) : ownIDs, names = isRoot || ownNames.isEmpty ? names.union(ownNames) : ownNames
                // An answer is often only a wrapper, with the record in a field of its own.
                let inside = isRoot && ownNames.isEmpty ? fields.filter { !texts($0.value.objectValue ?? [:], where: isID).isEmpty } : [:]
                let own = fields.filter { inside[$0.key] == nil }, whole = Set(own.filter { shown?[$0.key] == $0.value }.keys)
                found.append(Record(key: ids.isEmpty ? names : ids, names: names, whole: whole, missing: Set(own.keys).subtracting(whole)))
                for (name, field) in fields { visit(field, shown?[name], ids: ids, names: names, isRoot: inside[name] != nil) }
            case .array(let items):
                if isRoot { found.append(Record(key: ids.isEmpty ? names : ids, names: names, whole: [], missing: shown == value ? [] : ["items"])) }
                let seen = shown?.arrayValue ?? []
                // What was left out of the list is not known to the model at all.
                for (item, seen) in zip(items, seen) { visit(item, seen, ids: ids, names: names) }
                if shown == nil { for item in items { visit(item, nil, ids: ids, names: names) } }
            default:
                if isRoot { found.append(Record(key: ids.isEmpty ? names : ids, names: names, whole: [], missing: shown == value ? [] : ["text"])) }
            }
        }
        visit(value, shown, ids: texts(asked, where: isID), names: texts(asked) { isID($0) || isName($0) }, isRoot: true)
        return found.filter { !$0.names.isEmpty }
    }

    /// What is left of a record once its answer is over: the next one has the short fields at most.
    static func later(_ record: Record, in value: JSONValue) -> Record {
        var record = record
        let long = longFields(value)
        record.missing.formUnion(record.whole.intersection(long)); record.whole.subtract(long)
        return record
    }

    mutating func add(_ new: [Record]) {
        for record in new {
            records.removeAll { $0.key.isSubset(of: record.key) && $0.missing.isSubset(of: record.missing.union(record.whole)) }
            if !record.missing.isEmpty { records.append(record) }
        }
        records = records.suffix(200)
    }

    /// Whether these arguments name such a record and carry something that could replace what the model lacks. A field with a fixed list of
    /// values, and one the model has as it is, may change.
    func forbids(_ arguments: JSONValue, of tool: AgentTool) -> Bool {
        let fixed = Self.fixedFields(tool.inputSchema)
        // A tool that takes an id adds something new when it gets none, even under the same name.
        let takesID = (tool.inputSchema["properties"]?.objectValue ?? [:]).keys.contains(where: Self.isID)
        return records.contains { record in
            let names = takesID ? record.key : record.names
            func isNamed(_ value: JSONValue, _ name: String = "") -> Bool {
                switch value {
                case .string(let text): !fixed.contains(name) && names.contains(text)
                case .number: Self.isID(name) && names.contains(value.canonicalText)
                case .array(let items): items.contains { isNamed($0, name) }
                case .object(let fields): fields.contains { isNamed($0.value, $0.key) }
                default: false
                }
            }
            func isRisk(_ value: JSONValue, _ name: String) -> Bool {
                if fixed.contains(name) { return false }
                if record.missing.contains(name) { return true }
                if record.whole.contains(name) { return false }
                switch value {
                case .string(let text): return !names.contains(text)
                case .array(let items): return !isNamed(value, name) || items.contains { isRisk($0, "") }
                case .object(let fields): return !isNamed(value, name) || fields.contains { isRisk($0.value, $0.key) }
                default: return false
                }
            }
            return isNamed(arguments) && (arguments.objectValue ?? [:]).contains { isRisk($0.value, $0.key) }
        }
    }

    // MARK: Names of fields

    private static func isID(_ name: String) -> Bool {
        let name = name.lowercased()
        return ["id", "uuid", "guid", "key", "path", "url", "file", "slug"].contains(name) || name.hasSuffix("_id") || name.hasSuffix("id") && name.count > 5
    }
    private static func isName(_ name: String) -> Bool { ["name", "title"].contains(name.lowercased()) || name.lowercased().hasSuffix("_name") }

    private static func texts(_ fields: [String: JSONValue], where isWanted: (String) -> Bool) -> Set<String> {
        Set(fields.compactMap { name, value in
            guard isWanted(name) else { return nil }
            switch value { case .string(let text): return text.isEmpty ? nil : text; case .number: return value.canonicalText; default: return nil }
        })
    }

    private static func longFields(_ value: JSONValue) -> Set<String> {
        switch value {
        case .object(let fields):
            fields.reduce(into: []) { long, field in
                switch field.value {
                case .string(let text): if text.count > 200 { long.insert(field.key) }
                case .array, .object: long.insert(field.key); long.formUnion(longFields(field.value))
                default: break
                }
            }
        case .array(let items): items.reduce(into: []) { $0.formUnion(longFields($1)) }
        default: []
        }
    }

    private static func fixedFields(_ schema: JSONValue) -> Set<String> {
        var fixed: Set<String> = []
        for (name, field) in schema["properties"]?.objectValue ?? [:] {
            if field["enum"] != nil { fixed.insert(name) }
            fixed.formUnion(fixedFields(field)); if let items = field["items"] { fixed.formUnion(fixedFields(items)) }
        }
        return fixed
    }
}

/// Remembers them for each chat, because the next answer may still quote a text that was cut in this one.
final class PartlySeenStore: Sendable {
    static let key = "apple.partly-seen"
    private let store: any RecordStore
    private let lock = Mutex(())
    init(_ store: any RecordStore) { self.store = store }

    func load(_ threadID: String?) throws -> PartlySeen {
        guard let threadID else { return PartlySeen() }
        return try all()[threadID] ?? PartlySeen()
    }

    func add(_ records: [PartlySeen.Record], to threadID: String?) throws {
        guard let threadID, !records.isEmpty else { return }
        try lock.withLock { _ in
            var all = try all(), seen = all[threadID] ?? PartlySeen()
            seen.add(records)
            guard seen != all[threadID] ?? PartlySeen() else { return }
            all[threadID] = seen
            // Nothing stays of a deleted chat.
            let chats = Set(try store.threads().map(\.id)).union([threadID])
            try store.setValue(all.filter { chats.contains($0.key) }, forKey: Self.key)
        }
    }

    private func all() throws -> [String: PartlySeen] { try store.value(forKey: Self.key) ?? [:] }
}
