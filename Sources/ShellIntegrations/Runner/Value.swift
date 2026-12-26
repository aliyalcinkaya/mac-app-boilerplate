import CoreFoundation
import Foundation

/// JSON as the runner works with it. Whole numbers stay exact, and a missing value differs from a null one.
enum Value: Sendable, Hashable, Decodable {
    case undefined, null, bool(Bool), int(Int64), double(Double), string(String), array([Value]), object([String: Value])

    init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        if value.decodeNil() { self = .null } else if let v = try? value.decode(Bool.self) { self = .bool(v) } else if let v = try? value.decode(Int64.self) { self = .int(v) }
        else if let v = try? value.decode(Double.self) { self = .double(v) } else if let v = try? value.decode(String.self) { self = .string(v) }
        else if let v = try? value.decode([Value].self) { self = .array(v) } else { self = .object(try value.decode([String: Value].self)) }
    }

    /// Nil when `data` is not JSON.
    init?(json data: Data) {
        guard let any = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) else { return nil }
        self.init(any: any)
    }

    private init(any: Any) {
        switch any {
        case let text as String: self = .string(text)
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() { self = .bool(number.boolValue) }
            else if CFNumberIsFloatType(number) {
                // A whole number too big for 64 bits, such as a long id, keeps its digits as text.
                if number is NSDecimalNumber, !number.stringValue.contains(where: { ".eE".contains($0) }) { self = Int64(number.stringValue).map(Value.int) ?? .string(number.stringValue) }
                else { self = .double(number.doubleValue) }
            } else if number.objCType.pointee == 0x51 { self = Int64(exactly: number.uint64Value).map(Value.int) ?? .string(number.stringValue) }   // "Q", unsigned
            else { self = .int(number.int64Value) }
        case let list as [Any]: self = .array(list.map(Value.init(any:)))
        case let map as [String: Any]: self = .object(map.mapValues(Value.init(any:)))
        default: self = .null
        }
    }

    var isMissing: Bool { self == .undefined || self == .null }
    var text: String? { if case .string(let text) = self { text } else { nil } }
    var items: [Value]? { if case .array(let items) = self { items } else { nil } }
    var fields: [String: Value]? { if case .object(let fields) = self { fields } else { nil } }

    /// Python's truth: null, false, 0, empty text, and an empty list or object are false.
    var isTrue: Bool {
        switch self {
        case .undefined, .null: false
        case .bool(let v): v
        case .int(let v): v != 0
        case .double(let v): v != 0
        case .string(let v): !v.isEmpty
        case .array(let v): !v.isEmpty
        case .object(let v): !v.isEmpty
        }
    }

    var number: Double? {
        switch self {
        case .int(let v): Double(v)
        case .double(let v): v
        case .string(let v): Double(v.trimmingCharacters(in: .whitespaces)).flatMap { $0.isFinite ? $0 : nil }
        default: nil
        }
    }

    subscript(key: String) -> Value {
        switch self {
        case .object(let fields): fields[key] ?? .undefined
        case .array(let items): Int(key).flatMap { items.indices.contains($0) ? items[$0] : nil } ?? .undefined
        default: .undefined
        }
    }

    /// `data.items.0`; empty is the value itself.
    func at(_ path: String) -> Value {
        path.isEmpty ? self : path.split(separator: ".").reduce(self) { $0[String($1)] }
    }

    /// Whether nothing is said about `path`, not even null. An empty list, object or reply on the way says there is nothing.
    func lacks(_ path: String) -> Bool {
        var at = self
        for part in path.split(separator: ".") {
            if at.isMissing || at == .array([]) || at == .object([:]) { return false }
            at = at[String(part)]
            if at == .undefined { return true }
        }
        return false
    }

    /// Text as it is, anything else as JSON.
    var asText: String { if case .string(let text) = self { text } else { json } }

    var json: String { var out: [UInt8] = []; write(to: &out); return String(decoding: out, as: UTF8.self) }

    /// JSON with its keys in order. Bytes, because a sync writes every value it reads and text is far slower to build.
    func write(to out: inout [UInt8]) {
        switch self {
        case .undefined, .null: out += "null".utf8
        case .bool(let v): out += (v ? "true" : "false").utf8
        case .int(let v): out += String(v).utf8
        case .double(let v): out += (!v.isFinite ? "null" : v == v.rounded() && abs(v) < 1e15 ? String(format: "%.1f", v) : "\(v)").utf8
        case .string(let v): Self.quote(v, &out)
        case .array(let items):
            out.append(UInt8(ascii: "["))
            for (index, item) in items.enumerated() { if index > 0 { out.append(UInt8(ascii: ",")) }; item.write(to: &out) }
            out.append(UInt8(ascii: "]"))
        case .object(let fields):
            out.append(UInt8(ascii: "{"))
            for (index, (key, value)) in fields.sorted(by: { $0.key < $1.key }).enumerated() {
                if index > 0 { out.append(UInt8(ascii: ",")) }
                Self.quote(key, &out); out.append(UInt8(ascii: ":")); value.write(to: &out)
            }
            out.append(UInt8(ascii: "}"))
        }
    }

    private static func quote(_ text: String, _ out: inout [UInt8]) {
        func add(_ bytes: some Collection<UInt8>) {
            // Most texts have nothing to escape and go in whole.
            guard bytes.contains(where: { $0 < 0x20 || $0 == 0x22 || $0 == 0x5C }) else { out.append(contentsOf: bytes); return }
            for byte in bytes {
                switch byte {
                case 0x22: out += [0x5C, 0x22]
                case 0x5C: out += [0x5C, 0x5C]
                case 0x0A: out += "\\n".utf8
                case 0x0D: out += "\\r".utf8
                case 0x09: out += "\\t".utf8
                case ..<0x20: out += String(format: "\\u%04x", byte).utf8
                default: out.append(byte)
                }
            }
        }
        out.append(0x22)
        if text.utf8.withContiguousStorageIfAvailable({ add($0) }) == nil { add(text.utf8) }
        out.append(0x22)
    }
}

/// Days and times as connector files write them.
enum Moment {
    static let utc = TimeZone(identifier: "UTC")!

    /// The calendar for UTC, which nearly every time in a sync needs.
    private static let gregorian = calendar(utc)

    private static func padded(_ number: Int, _ width: Int = 2) -> String {
        let text = String(number)
        return text.utf8.count >= width ? text : String(repeating: "0", count: width - text.utf8.count) + text
    }

    static func calendar(_ zone: TimeZone) -> Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = zone; return c }

    /// Years 1 to 9999. A calendar or a whole number can't hold much more.
    private static let known = Date(timeIntervalSince1970: -62_135_596_800)...Date(timeIntervalSince1970: 253_402_300_799)

    /// Nil for a time no provider means.
    static func sane(_ date: Date) -> Date? { known.contains(date) ? date : nil }

    /// A bare number is seconds since 1970, or milliseconds, microseconds or nanoseconds when it is that big.
    static func epoch(_ number: Double) -> Date? {
        let size = abs(number), unit = size <= 1e11 ? 1.0 : size < 2.534e14 ? 1e3 : size < 2.534e17 ? 1e6 : 1e9
        return sane(Date(timeIntervalSince1970: number / unit))
    }

    /// A time as a provider writes it in a record: a text, or a number since 1970.
    static func read(_ value: Value) -> Date? {
        guard let text = value.text else { return value.number.flatMap(epoch) }
        // Eight digits are a day and fourteen a day and time, not a number since 1970.
        return parse(text) ?? (text.utf8.count > 8 && text.wholeMatch(of: /[0-9]{14}/) == nil ? value.number.flatMap(epoch) : nil)
    }

    /// RFC 3339 text, or a `YYYY-MM-DD` day at midnight UTC. A time without an offset is taken as UTC.
    static func parse(_ text: String) -> Date? { parse(text, day: utc) }

    static func parse(_ text: String, day zone: TimeZone) -> Date? {
        let parts = text.utf8.split(separator: UInt8(ascii: "-"), omittingEmptySubsequences: false)
        if text.utf8.count == 10, parts.count == 3, let y = Int(String(parts[0]) ?? ""), let m = Int(String(parts[1]) ?? ""), let d = Int(String(parts[2]) ?? "") {
            return midnight(year: y, month: m, day: d, zone)
        }
        guard text.utf8.count >= 19, let match = text.wholeMatch(of: /([0-9]{4})-([0-9]{2})-([0-9]{2})[Tt ]([0-9]{2}):([0-9]{2}):([0-9]{2})(\.[0-9]+)?(?: ?([Zz]|UTC|[+-][0-9]{2}:?[0-9]{2}))?/) else { return nil }
        let (_, y, mo, d, h, mi, s, fraction, offset) = match.output
        guard let y = Int(y), let mo = Int(mo), let d = Int(d), let h = Double(h), let mi = Double(mi), let s = Double(s),
              let start = midnight(year: y, month: mo, day: d, utc), h < 24, mi < 60, s < 61 else { return nil }
        var shift = 0.0
        if let offset, offset.count > 3 {
            guard let hours = Double(offset.dropFirst().prefix(2)), let minutes = Double(offset.suffix(2)) else { return nil }
            shift = (offset.first == "-" ? -60 : 60) * (hours * 60 + minutes)
        }
        return start.addingTimeInterval(h * 3600 + mi * 60 + s + (fraction.flatMap { Double("0" + $0) } ?? 0) - shift)
    }

    /// The first moment of a day; where clocks skip midnight, the moment after the gap.
    static func midnight(year: Int, month: Int, day: Int, _ zone: TimeZone) -> Date? {
        let calendar = calendar(zone)
        guard let noon = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)),
              calendar.dateComponents([.year, .month, .day], from: noon) == DateComponents(year: year, month: month, day: day) else { return nil }
        return calendar.startOfDay(for: noon)
    }

    static func day(_ date: Date, _ zone: TimeZone = utc) -> String {
        let c = zone == utc ? gregorian.dateComponents([.year, .month, .day], from: date) : calendar(zone).dateComponents([.year, .month, .day], from: date)
        return "\(padded(c.year!, 4))-\(padded(c.month!))-\(padded(c.day!))"
    }

    static func clock(_ date: Date, _ zone: TimeZone = utc) -> String {
        let c = zone == utc ? gregorian.dateComponents([.hour, .minute, .second], from: date) : calendar(zone).dateComponents([.hour, .minute, .second], from: date)
        return "\(day(date, zone)) \(padded(c.hour!)):\(padded(c.minute!)):\(padded(c.second!))"
    }

    /// `2026-09-01T00:00:00` with `end`, and the fraction only when there is one.
    static func rfc3339(_ date: Date, end: String = "+00:00", digits: Int = 6) -> String {
        let date = min(max(date, known.lowerBound), known.upperBound)
        var micros = Int64((date.timeIntervalSince1970 * 1_000_000).rounded())
        let part = ((micros % 1_000_000) + 1_000_000) % 1_000_000
        micros -= part
        let base = clock(Date(timeIntervalSince1970: Double(micros / 1_000_000))).replacingOccurrences(of: " ", with: "T")
        guard part > 0, digits > 0 else { return base + end }
        return base + String(format: ".%06d", part) + end
    }

    static func addDays(_ date: Date, _ days: Int, _ zone: TimeZone = utc) -> Date {
        let c = calendar(zone), noon = c.startOfDay(for: date).addingTimeInterval(43_200)
        return c.startOfDay(for: c.date(byAdding: .day, value: days, to: noon) ?? noon.addingTimeInterval(86_400 * Double(days)))
    }

    /// A time on a clock in `zone`, such as `2026-10-01 12:34:56.789`.
    static func wallClock(_ text: String, _ zone: TimeZone) -> Date? {
        guard let match = text.wholeMatch(of: /([0-9]{4}-[0-9]{2}-[0-9]{2})[ T]([0-9]{2}):([0-9]{2}):([0-9]{2})(\.[0-9]+)?/), let day = parse(String(match.1), day: utc),
              let h = Double(match.2), let mi = Double(match.3), let s = Double(match.4) else { return nil }
        let utcDate = day.addingTimeInterval(h * 3600 + mi * 60 + s)
        return local(utcDate, zone)?.addingTimeInterval(match.5.flatMap { Double("0" + $0) } ?? 0)
    }

    /// The moment a clock in `zone` shows what a UTC clock shows at `date`.
    static func local(_ date: Date, _ zone: TimeZone) -> Date? {
        let parts = calendar(utc).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return calendar(zone).date(from: parts)
    }
}

private extension String {
    init?(_ bytes: Substring.UTF8View.SubSequence) { self.init(bytes: Array(bytes), encoding: .utf8) }
}
