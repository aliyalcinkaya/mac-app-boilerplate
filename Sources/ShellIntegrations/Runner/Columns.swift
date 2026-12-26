import CryptoKit
import Foundation

/// Makes table rows from a provider's records.
struct RowMaker: Sendable {
    struct Failure: Error { let description: String }
    let stream: ConnectorFile.Stream
    let templates: Templates
    /// Column names and kinds. Nil keeps the record as it is.
    let kinds: [String: String]?

    init(_ stream: ConnectorFile.Stream, _ templates: Templates) {
        self.stream = stream; self.templates = templates
        kinds = stream.schema.map { schema in Dictionary(uniqueKeysWithValues: schema.flatMap { kind, names in names.map { ($0, kind) } }) }
    }

    /// Every declared column, missing ones as null. A field the file does not declare is left out: it may hold something private.
    func row(_ record: Value, _ names: [String: Value]) throws -> [String: Value] {
        var row: [String: Value]
        if let columns = stream.columns {
            row = stream.columnsAndRecord == true ? record.fields ?? [:] : [:]
            row.merge(try shape(columns, record, names)) { $1 }
        } else { row = record.fields ?? [:] }
        guard let kinds else { return row.mapValues { Self.plain($0) } }
        return Dictionary(uniqueKeysWithValues: kinds.map { name, kind in (name, Self.fit(row[name] ?? .null, kind)) })
    }

    private func shape(_ columns: [String: Column], _ record: Value, _ names: [String: Value]) throws -> [String: Value] {
        var made: [String: Value] = [:]
        for name in columns.keys { _ = try fill(name, columns, record, names, &made, depth: 0) }
        return made
    }

    private func fill(_ name: String, _ columns: [String: Column], _ record: Value, _ names: [String: Value], _ made: inout [String: Value], depth: Int) throws -> Value {
        if let known = made[name] { return known }
        guard depth < 20, let column = columns[name] else { throw Failure(description: "\(name) depends on itself") }
        let value = try value(column, name, columns, record, names, &made, depth: depth)
        made[name] = value == .undefined ? .null : value
        return made[name]!
    }

    private func value(_ c: Column, _ name: String, _ columns: [String: Column], _ record: Value, _ names: [String: Value], _ made: inout [String: Value], depth: Int) throws -> Value {
        func otherwise(_ made: inout [String: Value]) throws -> Value {
            try c.otherwise.map { try value($0, name, columns, record, names, &made, depth: depth + 1) } ?? .null
        }
        if let path = c.nullUnless {
            let decides = record.at(path)
            guard c.nullUnlessIs.map({ !decides.isMissing && $0.contains(decides.asText) }) ?? decides.isTrue else { return try otherwise(&made) }
        }
        var v: Value
        if let from = c.from {
            switch from {
            case .one(let path): v = record.at(path)
            case .first(let paths): v = paths.lazy.map { record.at($0) }.first { !$0.isMissing && $0 != .string("") } ?? .null
            }
        } else if let fixed = c.value { v = fixed }
        else if let key = c.config { v = names["config"]?[key] ?? .null; if v == .string("") { v = .null } }
        else if let run = c.run { v = run == "partition" ? names["partition"] ?? .null : names["window"]?["first"] ?? .null }
        else if let path = c.parent { v = names["parent"]?.at(path) ?? .null }
        else if let path = c.partition { v = names["partition"]?.at(path) ?? .null }
        else if c.record == true { v = record }
        else if let pick = c.pick { v = Self.pick(record.at(pick.from), pick) }
        else if let format = c.now { v = .string(Self.written(names["now"]?.text.flatMap(Moment.parse) ?? .now, format)) }
        else if let parts = c.md5 {
            var texts = c.md5Text?.prefix.map { [$0] } ?? []
            for part in parts { let part = part == name || columns[part] == nil ? record.at(part) : try fill(part, columns, record, names, &made, depth: depth + 1); texts.append(part.isMissing ? "" : part.asText) }
            if c.md5Text?.skipEmpty == true { texts.removeAll(where: \.isEmpty) }
            v = .string(Insecure.MD5.hash(data: Data(texts.joined(separator: c.md5Text?.separator ?? "").utf8)).map { String(format: "%02x", $0) }.joined())
        } else { v = record.at(name) }

        if let reading = c.as { v = try read(v, reading, c, names) }
        else if let keys = c.keys {
            let drop = Set(keys.drop ?? []), prefix = keys.stripPrefix ?? ""
            v = .object(Dictionary((v.fields ?? [:]).compactMap { key, value in
                let key = !prefix.isEmpty && key.hasPrefix(prefix) ? String(key.dropFirst(prefix.count)) : key
                return drop.contains(key) ? nil : (key, value)
            }) { $1 })
        }
        if c.trim == true, let text = v.text { v = .string(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
        if c.falsyAsNull == true, !v.isTrue { v = .null }
        let staysNull = c.falsyAsNull == true && v.isMissing
        if let inner = c.columns, !staysNull { v = .object(try shape(inner, v.fields == nil ? .object([:]) : v, names)) }
        if let inner = c.items, !staysNull { v = .array(try (v.items ?? []).map { .object(try shape(inner, $0, names)) }) }
        if c.emptyAsNull == true, v == .object([:]) { v = .null }
        if let marks = c.afterLast, let text = v.text, let at = text.lastIndex(where: { marks.contains($0) }) { v = .string(String(text[text.index(after: at)...])) }
        if let map = c.map { v = (v.isMissing ? nil : map[v.asText] ?? map["*"]) ?? .null }
        if let by = c.divide { v = v.number.map { .double($0 / by) } ?? .null }
        if let by = c.multiply { v = v.number.map { .double($0 * by) } ?? .null }
        if let kind = c.to { v = Self.convert(v, kind) }
        if c.lower == true, let text = v.text { v = .string(text.lowercased()) }
        if let paths = c.pluck { v = Self.pluck(v, paths) }
        if let separator = c.join {
            if let items = v.items { v = .string(items.map(\.asText).joined(separator: separator)) } else if !v.isMissing { v = .string(v.asText) }
        }
        return v.isMissing ? try otherwise(&made) : v
    }

    // MARK: Times

    private func zone(_ template: String?, _ names: [String: Value]) throws -> TimeZone {
        guard let template else { return Moment.utc }
        let name = try templates.render(template, names)
        guard let zone = TimeZone(identifier: name) else { throw Failure(description: "\(name) is not a time zone") }
        return zone
    }

    private func read(_ value: Value, _ reading: String, _ c: Column, _ names: [String: Value]) throws -> Value {
        let time: Date?
        switch reading {
        case "date_text": return Self.day(value).map(Value.string) ?? .null
        case "wall_clock": time = try value.text.map { Moment.wallClock($0.trimmingCharacters(in: .whitespaces), try zone(c.wallClockZone, names)) } ?? nil
        default:
            guard let number = value.number else { return .null }
            // Some send another unit than their documentation says; the size tells.
            guard let utc = Moment.sane(Date(timeIntervalSince1970: reading == "unix_ms" ? number / 1000 : number)) ?? Moment.epoch(number) else { return .null }
            time = c.wallClockZone == nil ? utc : Moment.local(utc, try zone(c.wallClockZone, names))
        }
        guard let time else { return .null }
        if c.dateInZone != nil { return .string(Moment.day(time, try zone(c.dateInZone, names))) }
        return .string(Self.written(time, c.format ?? "rfc3339"))
    }

    private static func written(_ time: Date, _ format: String) -> String { Moment.rfc3339(time, end: format == "python_iso" ? "+00:00" : "Z") }

    /// The day of a date or time, in its own offset.
    static func day(_ value: Value) -> String? {
        guard let text = value.text else { return nil }
        if text.utf8.count == 8, text.allSatisfy(\.isNumber) { return "\(text.prefix(4))-\(text.dropFirst(4).prefix(2))-\(text.suffix(2))" }
        return text.count >= 10 ? String(text.prefix(10)) : nil
    }

    // MARK: Values

    private static func pick(_ list: Value, _ pick: Column.Pick) -> Value {
        let found = Set((list.items ?? []).filter { $0[pick.where].text == pick.is }.compactMap { item -> Value? in
            switch item.at(pick.value) {
            case .string(let text): let text = text.trimmingCharacters(in: .whitespacesAndNewlines); return text.isEmpty ? nil : .string(text)
            case let number where number.number != nil: return number
            default: return nil
            }
        })
        return found.count == 1 ? found.first! : .null
    }

    static func convert(_ value: Value, _ kind: String) -> Value {
        if case .bool = value { return .null }
        switch kind {
        case "float": return value.number.map(Value.double) ?? .null
        case "integer":
            if case .int = value { return value }
            if let text = value.text { return Int64(text.trimmingCharacters(in: .whitespaces)).map(Value.int) ?? .null }
            return value.number.flatMap { Int64(exactly: $0) }.map(Value.int) ?? .null
        default:
            if case .int = value { return value }
            return value.number.flatMap { abs($0) < 9e15 ? .int(Int64($0)) : nil } ?? .null
        }
    }

    /// The distinct texts found at the paths of each item; `a|b` tries b when a has none, `*` is every item of a list.
    private static func pluck(_ value: Value, _ paths: [String]) -> Value {
        guard !value.isMissing else { return .null }
        func find(_ value: Value, _ path: ArraySlice<Substring>) -> [String] {
            guard let part = path.first else { return value.text.map { $0.isEmpty ? [] : [$0] } ?? (value.number == nil ? [] : [value.asText]) }
            return part == "*" ? (value.items ?? []).flatMap { find($0, path.dropFirst()) } : find(value[String(part)], path.dropFirst())
        }
        var texts: [String] = []
        for item in value.items ?? [value] {
            for path in paths {
                let found = path.split(separator: "|").lazy.map { find(item, $0.split(separator: ".")[...]) }.first { !$0.isEmpty } ?? []
                for text in found where !texts.contains(text) { texts.append(text) }
            }
        }
        return .array(texts.map(Value.string))
    }

    /// Lists and objects as JSON text; the rest as it is.
    static func plain(_ value: Value) -> Value {
        switch value {
        case .array, .object: .string(value.json)
        case .undefined: .null
        default: value
        }
    }

    /// `value` in the column's kind. One that does not fit stays as it is, so nothing is lost.
    static func fit(_ value: Value, _ kind: String) -> Value {
        if value.isMissing { return .null }
        switch kind {
        case "text", "json": return .string(value.asText)
        case "int", "number":
            if case .string(let text) = value {
                if text.isEmpty { return .null }
                if let whole = Int64(text) { return .int(whole) }
                return value.number.map(Value.double) ?? value
            }
            return plain(value)
        case "bool":
            return switch value.text?.lowercased() { case "true": .bool(true); case "false": .bool(false); case "": .null; default: plain(value) }
        case "time":
            if value.number != nil, let time = Moment.read(value) { return .string(Moment.rfc3339(time, end: "Z")) }
            return value == .string("") ? .null : plain(value)
        default: return value == .string("") ? .null : plain(value)
        }
    }
}
