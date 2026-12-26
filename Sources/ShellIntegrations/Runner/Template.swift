import Foundation
import Synchronization

/// Evaluates the small Jinja subset connector files use. It sees only the names it is given,
/// can't call anything, and stops after a fixed number of steps.
final class Templates: Sendable {
    struct Failure: Error, CustomStringConvertible { let description: String }

    /// Filters and tests a file may use.
    static let filters: Set<String> = ["date", "iso", "add_days", "add_seconds", "unix_ms", "wall_clock", "values_of", "host", "link_next", "default", "d", "int", "float", "length",
        "count", "replace", "split", "join", "first", "last", "trim", "lower", "upper", "string", "map", "list", "tojson", "urlencode", "safe", "select", "reject", "selectattr", "rejectattr",
        "items", "min", "max", "unique"]
    static let tests: Set<String> = ["defined", "undefined", "none", "startingwith", "equalto", "eq", "ne", "in", "string", "number", "mapping"]

    private let parsed = Mutex<[String: [Node]]>([:])

    func render(_ source: String, _ names: [String: Value]) throws -> String {
        guard source.contains("{{") || source.contains("{%") else { return source }
        var run = Run(names: names), out = ""
        try run.output(nodes(source), &out)
        return out
    }

    /// A request's address. What came from a reply is encoded, so an id can't lead elsewhere.
    func address(_ source: String, _ names: [String: Value]) throws -> String {
        var run = Run(names: names, isAddress: true), out = ""
        try run.output(nodes(source), &out)
        return out
    }

    func value(_ expression: String, _ names: [String: Value]) throws -> Value {
        guard case .print(let expr)? = try nodes("{{ \(expression) }}").first else { throw Failure(description: expression) }
        var run = Run(names: names)
        return try run.evaluate(expr)
    }

    func test(_ expression: String, _ names: [String: Value]) throws -> Bool { try value(expression, names).isTrue }

    /// A JSON body: texts are templates, a text that is one `{{ expression }}` keeps its kind, and empty results are left out.
    func json(_ template: Value, _ names: [String: Value]) throws -> Value? {
        switch template {
        case .string(let source):
            let result: Value = if let only = Self.single(source) { try value(only, names) } else { .string(try render(source, names)) }
            return result.isMissing || result == .string("") ? nil : result
        case .array(let items): return .array(try items.compactMap { try json($0, names) })
        case .object(let fields): return .object(try fields.compactMapValues { try json($0, names) })
        default: return template
        }
    }

    /// Reads a template without running it.
    func check(_ source: String) throws { _ = try nodes(source) }

    private static func single(_ source: String) -> String? {
        let text = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("{{"), text.hasSuffix("}}"), !text.contains("{%") else { return nil }
        let inner = text.dropFirst(2).dropLast(2)
        return inner.contains("{{") || inner.contains("}}") ? nil : String(inner)
    }

    private func nodes(_ source: String) throws -> [Node] {
        if let known = parsed.withLock({ $0[source] }) { return known }
        guard source.utf8.count <= 20_000 else { throw Failure(description: "too long") }
        var parser = try Parser(source)
        let nodes = try parser.block(until: [])
        parsed.withLock { $0[source] = nodes }
        return nodes
    }
}

indirect enum Expr: Sendable {
    case value(Value), name(String), list([Expr]), dict([(Expr, Expr)])
    case get(Expr, Expr), slice(Expr, Expr?, Expr?)
    case filter(Expr, String, [Expr], [String: Expr]), test(Expr, String, [Expr]), binary(String, Expr, Expr), not(Expr), negative(Expr)
    case choice(Expr, Expr, Expr?)
}

enum Node: Sendable {
    case text(String), print(Expr), set(String, Expr)
    case choose([(Expr?, [Node])])
    case each([String], Expr, Expr?, [Node])
}

private enum Token: Equatable { case name(String), number(Value), text(String), mark(String) }

private struct Parser {
    typealias Failure = Templates.Failure
    enum Piece { case text(String), print([Token]), statement([Token]) }
    var pieces: [Piece] = [], at = 0
    var tokens: [Token] = [], position = 0, depth = 0

    init(_ source: String) throws {
        var rest = Substring(source), trim = false
        while let open = rest.firstRange(of: /\{[{%]-?/) {
            var text = rest[..<open.lowerBound]
            if trim { text = text.drop(while: \.isWhitespace) }
            if rest[open].hasSuffix("-") { while text.last?.isWhitespace == true { text.removeLast() } }
            if !text.isEmpty { pieces.append(.text(String(text))) }
            let statement = rest[open].contains("%")
            let (tokens, end) = try Self.scan(rest[open.upperBound...], close: statement ? "%}" : "}}")
            trim = end.trim
            pieces.append(statement ? .statement(tokens) : .print(tokens))
            rest = end.rest
        }
        if trim { rest = rest.drop(while: \.isWhitespace) }
        if !rest.isEmpty { pieces.append(.text(String(rest))) }
    }

    private static func scan(_ source: Substring, close: String) throws -> ([Token], (rest: Substring, trim: Bool)) {
        var rest = source, tokens: [Token] = [], braces = 0
        while let c = rest.first {
            if c.isWhitespace { rest.removeFirst(); continue }
            if braces == 0 {
                if rest.hasPrefix(close) { return (tokens, (rest.dropFirst(2), false)) }
                if rest.hasPrefix("-" + close) { return (tokens, (rest.dropFirst(3), true)) }
            }
            if c == "'" || c == "\"" {
                rest.removeFirst(); var text = ""
                while let next = rest.popFirst(), next != c {
                    guard next == "\\", let escaped = rest.popFirst() else { text.append(next); continue }
                    switch escaped {
                    case "n": text.append("\n")
                    case "t": text.append("\t")
                    case "r": text.append("\r")
                    case "u":
                        guard let code = UInt32(rest.prefix(4), radix: 16), let scalar = Unicode.Scalar(code) else { throw Failure(description: "bad text") }
                        text.unicodeScalars.append(scalar); rest = rest.dropFirst(4)
                    default: text.append(escaped)
                    }
                }
                tokens.append(.text(text)); continue
            }
            if c.isASCII, c.isNumber, let match = rest.prefixMatch(of: /[0-9]+(\.[0-9]+)?/) {
                let text = String(match.0)
                tokens.append(.number(match.1 == nil ? .int(Int64(text) ?? .max) : .double(Double(text)!))); rest = rest[match.range.upperBound...]; continue
            }
            if c == "_" || c.isLetter { let name = rest.prefix { $0 == "_" || $0.isLetter || $0.isNumber }; tokens.append(.name(String(name))); rest = rest[name.endIndex...]; continue }
            let two = String(rest.prefix(2))
            if ["==", "!=", ">=", "<=", "//"].contains(two) { tokens.append(.mark(two)); rest = rest.dropFirst(2); continue }
            guard "+-*/%~|.,:()[]{}<>=".contains(c) else { throw Failure(description: "unexpected \(c)") }
            if c == "{" { braces += 1 } else if c == "}" { braces -= 1 }
            tokens.append(.mark(String(c))); rest.removeFirst()
        }
        throw Failure(description: "a template is not closed")
    }

    mutating func block(until ends: Set<String>) throws -> [Node] {
        var nodes: [Node] = []
        while at < pieces.count {
            switch pieces[at] {
            case .text(let text): at += 1; nodes.append(.text(text))
            case .print(let list): at += 1; nodes.append(.print(try whole(list)))
            case .statement(let list):
                guard case .name(let word)? = list.first else { throw Failure(description: "empty statement") }
                if ends.contains(word) { return nodes }
                at += 1; tokens = list; position = 1
                nodes.append(try statement(word))
            }
        }
        guard ends.isEmpty else { throw Failure(description: "a statement is not closed") }
        return nodes
    }

    private mutating func statement(_ word: String) throws -> Node {
        switch word {
        case "set":
            let name = try identifier(); try expect("="); let value = try expression(); try finished()
            return .set(name, value)
        case "if":
            let condition = try expression(); try finished()
            var branches: [(Expr?, [Node])] = [(condition, try block(until: ["elif", "else", "endif"]))]
            while true {
                guard at < pieces.count, case .statement(let list) = pieces[at], case .name(let next)? = list.first else { throw Failure(description: "an if is not closed") }
                at += 1; tokens = list; position = 1
                if next == "endif" { return .choose(branches) }
                let condition: Expr? = next == "elif" ? try expression() : nil
                try finished()
                branches.append((condition, try block(until: ["elif", "else", "endif"])))
            }
        case "for":
            var names = [try identifier()]
            while take(",") { names.append(try identifier()) }
            guard word_("in") else { throw Failure(description: "for needs in") }
            let list = try or(), filter = word_("if") ? try expression() : nil
            try finished()
            let body = try block(until: ["endfor"]); at += 1
            return .each(names, list, filter, body)
        default: throw Failure(description: "unknown statement \(word)")
        }
    }

    private mutating func whole(_ list: [Token]) throws -> Expr { tokens = list; position = 0; let e = try expression(); try finished(); return e }
    private func finished() throws { guard position == tokens.count else { throw Failure(description: "an expression has something left over") } }
    private var next: Token? { position < tokens.count ? tokens[position] : nil }
    private mutating func take(_ mark: String) -> Bool { if next == .mark(mark) { position += 1; return true }; return false }
    private mutating func word_(_ word: String) -> Bool { if next == .name(word) { position += 1; return true }; return false }
    private mutating func expect(_ mark: String) throws { guard take(mark) else { throw Failure(description: "expected \(mark)") } }
    private mutating func identifier() throws -> String {
        guard case .name(let name)? = next else { throw Failure(description: "expected a name") }
        position += 1; return name
    }

    private mutating func expression() throws -> Expr {
        depth += 1; defer { depth -= 1 }
        guard depth < 60 else { throw Failure(description: "nested too deeply") }
        let value = try or()
        guard word_("if") else { return value }
        let condition = try or()
        return .choice(condition, value, word_("else") ? try expression() : nil)
    }

    private mutating func or() throws -> Expr { var l = try and(); while word_("or") { l = .binary("or", l, try and()) }; return l }
    private mutating func and() throws -> Expr { var l = try not(); while word_("and") { l = .binary("and", l, try not()) }; return l }
    private mutating func not() throws -> Expr { word_("not") ? .not(try not()) : try compare() }

    private mutating func compare() throws -> Expr {
        var left = try concat()
        while true {
            if case .mark(let mark)? = next, ["==", "!=", "<", ">", "<=", ">="].contains(mark) { position += 1; left = .binary(mark, left, try concat()) }
            else if word_("in") { left = .binary("in", left, try concat()) }
            else if next == .name("not"), position + 1 < tokens.count, tokens[position + 1] == .name("in") { position += 2; left = .not(.binary("in", left, try concat())) }
            else { return left }
        }
    }

    private mutating func concat() throws -> Expr { var l = try sum(); while take("~") { l = .binary("~", l, try sum()) }; return l }
    private mutating func sum() throws -> Expr { try chain(["+", "-"]) { try $0.product() } }
    private mutating func product() throws -> Expr { try chain(["*", "/", "//", "%"]) { try $0.unary() } }
    private mutating func chain(_ marks: Set<String>, _ part: (inout Parser) throws -> Expr) throws -> Expr {
        var left = try part(&self)
        while case .mark(let mark)? = next, marks.contains(mark) { position += 1; left = .binary(mark, left, try part(&self)) }
        return left
    }

    /// As in Jinja, `-record.size | string` is `(-(record.size)) | string`.
    private mutating func unary() throws -> Expr {
        let isNegative = take("-"), value = try path(try primary())
        return try postfix(isNegative ? .negative(value) : value)
    }

    private mutating func path(_ start: Expr) throws -> Expr {
        var e = start
        while true {
            if take(".") {
                if case .number(let index)? = next { position += 1; e = .get(e, .value(index)) } else { e = .get(e, .value(.string(try identifier()))) }
            } else if take("[") {
                let from: Expr? = next == .mark(":") ? nil : try expression()
                if take(":") {
                    let to: Expr? = next == .mark("]") ? nil : try expression()
                    e = .slice(e, from, to)
                } else { e = .get(e, from!) }
                try expect("]")
            } else { return e }
        }
    }

    private mutating func postfix(_ start: Expr) throws -> Expr {
        var e = start
        while true {
            e = try path(e)
            if take("|") {
                let name = try identifier()
                guard Templates.filters.contains(name) else { throw Failure(description: "unknown filter \(name)") }
                var values: [Expr] = [], named: [String: Expr] = [:]
                if take("(") {
                    while !take(")") {
                        if case .name(let key)? = next, position + 1 < tokens.count, tokens[position + 1] == .mark("=") { position += 2; named[key] = try expression() }
                        else { values.append(try expression()) }
                        if !take(",") { try expect(")"); break }
                    }
                }
                e = .filter(e, name, values, named)
            } else if word_("is") {
                let negated = word_("not"), name = try identifier()
                guard Templates.tests.contains(name) else { throw Failure(description: "unknown test \(name)") }
                var values: [Expr] = []
                if take("(") { while !take(")") { values.append(try expression()); if !take(",") { try expect(")"); break } } }
                else if case .text? = next { values.append(try primary()) }
                e = negated ? .not(.test(e, name, values)) : .test(e, name, values)
            } else { return e }
        }
    }

    private mutating func primary() throws -> Expr {
        depth += 1; defer { depth -= 1 }
        guard depth < 60, let token = next else { throw Failure(description: "an expression ends early") }
        position += 1
        switch token {
        case .number(let value): return .value(value)
        case .text(let text): return .value(.string(text))
        case .name(let name):
            switch name {
            case "true", "True": return .value(.bool(true))
            case "false", "False": return .value(.bool(false))
            case "none", "None": return .value(.null)
            default: return .name(name)
            }
        case .mark("("):
            var items = [try expression()]; var tuple = false
            while take(",") { tuple = true; if next == .mark(")") { break }; items.append(try expression()) }
            try expect(")")
            return tuple ? .list(items) : items[0]
        case .mark("["):
            var items: [Expr] = []
            while !take("]") { items.append(try expression()); if !take(",") { try expect("]"); break } }
            return .list(items)
        case .mark("{"):
            var pairs: [(Expr, Expr)] = []
            while !take("}") { let key = try expression(); try expect(":"); pairs.append((key, try expression())); if !take(",") { try expect("}"); break } }
            return .dict(pairs)
        default: throw Failure(description: "unexpected mark")
        }
    }
}

private struct Run {
    typealias Failure = Templates.Failure
    var names: [String: Value]
    var isAddress = false
    var steps = 0

    private mutating func step(_ count: Int = 1) throws {
        steps += count
        guard steps < 200_000 else { throw Failure(description: "a template takes too long") }
    }

    mutating func output(_ nodes: [Node], _ out: inout String) throws {
        for node in nodes {
            try step()
            guard out.utf8.count < 4_000_000 else { throw Failure(description: "a template gives too much text") }
            switch node {
            case .text(let text): out += text
            case .print(let expr):
                let text = Self.shown(try evaluate(expr))
                // At the start it is a whole address, which is checked as one.
                out += isAddress && !out.isEmpty && Self.isOutside(expr) ? text.percentEncoded() : text
            case .set(let name, let expr): names[name] = try evaluate(expr)
            case .choose(let branches):
                for (condition, body) in branches where try condition.map({ try evaluate($0).isTrue }) ?? true { try output(body, &out); break }
            case .each(let targets, let list, let filter, let body):
                let before = names
                func assign(_ item: Value) { if targets.count == 1 { names[targets[0]] = item } else { for (i, t) in targets.enumerated() { names[t] = item[String(i)] } } }
                var items = try Self.list(evaluate(list))
                if let filter { items = try items.filter { assign($0); try step(); return try evaluate(filter).isTrue } }
                for (index, item) in items.enumerated() {
                    try step()
                    assign(item)
                    names["loop"] = .object(["first": .bool(index == 0), "last": .bool(index == items.count - 1), "index": .int(Int64(index + 1)), "index0": .int(Int64(index)),
                                             "length": .int(Int64(items.count))])
                    try output(body, &out)
                }
                names = before
            }
        }
    }

    /// Whether a value comes from a provider's reply and is not encoded yet, so it could change where an address leads.
    private static func isOutside(_ expr: Expr) -> Bool {
        switch expr {
        case .name(let name): ["parent", "record", "partition", "slice", "lookup"].contains(name)
        case .value: false
        case .list(let items): items.contains(where: isOutside)
        case .dict(let pairs): pairs.contains { isOutside($0) || isOutside($1) }
        case .get(let base, let key): isOutside(base) || isOutside(key)
        case .slice(let base, _, _): isOutside(base)
        case .filter(let base, let name, let arguments, _): !["urlencode", "safe"].contains(name) && (isOutside(base) || arguments.contains(where: isOutside))
        case .test, .not: false
        case .binary(_, let left, let right): isOutside(left) || isOutside(right)
        case .negative(let value): isOutside(value)
        case .choice(_, let yes, let no): isOutside(yes) || no.map(isOutside) ?? false
        }
    }

    static func shown(_ value: Value) -> String {
        switch value {
        case .undefined: ""
        case .null: "none"
        default: value.asText
        }
    }

    static func list(_ value: Value) -> [Value] {
        switch value {
        case .array(let items): items
        case .object(let fields): fields.keys.sorted().map(Value.string)
        case .string(let text): text.map { .string(String($0)) }
        default: []
        }
    }

    mutating func evaluate(_ expr: Expr) throws -> Value {
        try step()
        switch expr {
        case .value(let value): return value
        case .name(let name): return names[name] ?? .undefined
        case .list(let items): return .array(try items.map { try evaluate($0) })
        case .dict(let pairs): return .object(Dictionary(try pairs.map { (Self.shown(try evaluate($0)), try evaluate($1)) }) { $1 })
        case .get(let base, let key):
            let base = try evaluate(base), key = try evaluate(key)
            if case .int(let index) = key, case .array(let items) = base { let i = index < 0 ? items.count + Int(index) : Int(index); return items.indices.contains(i) ? items[i] : .undefined }
            return base[Self.shown(key)]
        case .slice(let base, let from, let to):
            let base = try evaluate(base)
            let from = try from.map { try whole(evaluate($0)) }, to = try to.map { try whole(evaluate($0)) }
            func range(_ count: Int) -> Range<Int> {
                func clamp(_ v: Int) -> Int { min(max(v < 0 ? count + v : v, 0), count) }
                let start = clamp(from ?? 0); return start..<max(start, clamp(to ?? count))
            }
            switch base {
            case .string(let text): let c = Array(text); try step(c.count / 100); return .string(String(c[range(c.count)]))
            case .array(let items): return .array(Array(items[range(items.count)]))
            default: return .undefined
            }
        case .not(let e): return .bool(!(try evaluate(e).isTrue))
        case .negative(let e):
            switch try evaluate(e) {
            case .int(let v) where v != .min: return .int(-v)
            case .double(let v): return .double(-v)
            default: throw Failure(description: "- needs a number")
            }
        case .choice(let condition, let yes, let no): return try evaluate(condition).isTrue ? try evaluate(yes) : try no.map { try evaluate($0) } ?? .undefined
        case .binary(let mark, let l, let r): return try binary(mark, l, r)
        case .test(let e, let name, let arguments): return .bool(try test(name, evaluate(e), arguments.map { try evaluate($0) }))
        case .filter(let e, let name, let arguments, let named): return try filter(name, evaluate(e), arguments.map { try evaluate($0) }, named.mapValues { try evaluate($0) })
        }
    }

    private func whole(_ value: Value) throws -> Int {
        guard case .int(let v) = value else { throw Failure(description: "an index is not a number") }
        return Int(v)
    }

    private mutating func binary(_ mark: String, _ left: Expr, _ right: Expr) throws -> Value {
        let l = try evaluate(left)
        if mark == "or" { return l.isTrue ? l : try evaluate(right) }
        if mark == "and" { return l.isTrue ? try evaluate(right) : l }
        let r = try evaluate(right)
        switch mark {
        case "==": return .bool(Self.equal(l, r))
        case "!=": return .bool(!Self.equal(l, r))
        case "~": return .string(Self.shown(l) + Self.shown(r))
        case "in": return .bool(Self.contains(r, l))
        case "<", ">", "<=", ">=":
            let order: Int
            if let a = Self.numeric(l), let b = Self.numeric(r) { order = a < b ? -1 : a > b ? 1 : 0 }
            else if let a = l.text, let b = r.text { order = a.unicodeScalars.lexicographicallyPrecedes(b.unicodeScalars) ? -1 : a == b ? 0 : 1 }
            else if l.isMissing || r.isMissing { order = l.isMissing ? (r.isMissing ? 0 : -1) : 1 }
            else { throw Failure(description: "values can't be compared") }
            return .bool(mark == "<" ? order < 0 : mark == ">" ? order > 0 : mark == "<=" ? order <= 0 : order >= 0)
        default: break
        }
        if mark == "+", case .array(let a) = l, case .array(let b) = r { return .array(a + b) }
        if mark == "+", let a = l.text, let b = r.text { return .string(a + b) }
        if case .int(let a) = l, case .int(let b) = r, mark != "/" {
            let result: (Int64, Bool)
            switch mark {
            case "+": result = a.addingReportingOverflow(b)
            case "-": result = a.subtractingReportingOverflow(b)
            case "*": result = a.multipliedReportingOverflow(by: b)
            default:
                guard b != 0 else { throw Failure(description: "divides by zero") }
                guard b != -1 else { result = mark == "//" ? Int64(0).subtractingReportingOverflow(a) : (0, false); break }
                let q = a / b, rest = a % b, down = rest != 0 && (rest < 0) != (b < 0)
                result = (mark == "//" ? (down ? q - 1 : q) : (down ? rest + b : rest), false)
            }
            guard !result.1 else { throw Failure(description: "a number is too big") }
            return .int(result.0)
        }
        guard let a = Self.numeric(l), let b = Self.numeric(r) else { throw Failure(description: "\(mark) needs numbers") }
        switch mark {
        case "+": return .double(a + b)
        case "-": return .double(a - b)
        case "*": return .double(a * b)
        default:
            guard b != 0 else { throw Failure(description: "divides by zero") }
            return .double(mark == "/" ? a / b : mark == "//" ? (a / b).rounded(.down) : a - b * (a / b).rounded(.down))
        }
    }

    static func numeric(_ value: Value) -> Double? { if case .string = value { nil } else { value.number } }

    static func equal(_ a: Value, _ b: Value) -> Bool {
        if let x = numeric(a), let y = numeric(b) { return x == y }
        if a.isMissing, b.isMissing { return true }
        return a == b
    }

    static func contains(_ whole: Value, _ part: Value) -> Bool {
        switch whole {
        case .string(let text): let p = shown(part); return p.isEmpty || text.contains(p)
        case .array(let items): return items.contains { equal($0, part) }
        case .object(let fields): return fields[shown(part)] != nil
        default: return false
        }
    }

    private func test(_ name: String, _ value: Value, _ arguments: [Value]) throws -> Bool {
        switch name {
        case "defined": value != .undefined
        case "undefined": value == .undefined
        case "none": value == .null
        case "startingwith": Self.shown(value).hasPrefix(Self.shown(arguments.first ?? .undefined))
        case "eq", "equalto": Self.equal(value, arguments.first ?? .undefined)
        case "ne": !Self.equal(value, arguments.first ?? .undefined)
        case "in": Self.contains(arguments.first ?? .undefined, value)
        case "string": value.text != nil
        case "number": Self.numeric(value) != nil
        default: value.fields != nil
        }
    }

    private func time(_ value: Value) throws -> Date {
        guard let date = Moment.read(value) else { throw Failure(description: "a value is not a time") }
        return date
    }

    private func zone(_ value: Value?) throws -> TimeZone {
        guard let name = value?.text, !name.isEmpty else { return Moment.utc }
        guard let zone = TimeZone(identifier: name) else { throw Failure(description: "\(name) is not a time zone") }
        return zone
    }

    private mutating func filter(_ name: String, _ value: Value, _ arguments: [Value], _ named: [String: Value]) throws -> Value {
        let first = arguments.first
        func matching() throws -> [Value] {
            let attribute = name.hasSuffix("attr"), rest = Array(arguments.dropFirst(attribute ? 1 : 0))
            let kept = try Self.list(value).filter { item in
                let looked = attribute ? item.at(Self.shown(first ?? .undefined)) : item
                guard let check = rest.first?.text else { return looked.isTrue }
                guard Templates.tests.contains(check) else { throw Failure(description: "unknown test \(check)") }
                return try test(check, looked, Array(rest.dropFirst()))
            }
            return kept
        }
        switch name {
        case "date": return .string(Moment.day(try time(value), try zone(first)))
        case "iso": return .string(Moment.rfc3339(Date(timeIntervalSince1970: try time(value).timeIntervalSince1970.rounded(.down)), end: "Z", digits: 0))
        case "wall_clock": return .string(Moment.clock(try time(value), try zone(first)))
        case "unix_ms": return .string(String(Int64((try time(value).timeIntervalSince1970 * 1000).rounded(.down))))
        case "add_seconds", "add_days":
            guard let count = first?.number else { throw Failure(description: "\(name) needs a number") }
            guard let moved = Moment.sane(try time(value).addingTimeInterval(count * (name == "add_days" ? 86_400 : 1))) else { throw Failure(description: "a time is out of range") }
            return .string(Moment.rfc3339(moved))
        case "host":
            guard let host = Hosts.host(ofTyped: value.text ?? "") else { throw Failure(description: "a value is not an address") }
            return .string(host)
        case "link_next": return .string(Self.nextLink(value.text ?? ""))
        case "values_of":
            var found: [Value] = []
            func walk(_ v: Value) {
                if case .object(let fields) = v { for key in fields.keys.sorted() { if key == first?.text { found.append(fields[key]!) }; walk(fields[key]!) } }
                if case .array(let items) = v { items.forEach(walk) }
            }
            walk(value)
            return .array(found)
        case "default", "d":
            let useFalse = arguments.count > 1 && arguments[1].isTrue
            return value == .undefined || (useFalse && !value.isTrue) ? first ?? .string("") : value
        case "int":
            switch value {
            case .undefined, .null: return .int(0)
            case .bool(let v): return .int(v ? 1 : 0)
            case .int: return value
            default:
                if let text = value.text, let v = Int64(text.trimmingCharacters(in: .whitespaces)) { return .int(v) }
                guard let v = value.number, abs(v) < 9e18 else { throw Failure(description: "a value is not a number") }
                return .int(Int64(v))
            }
        case "float":
            guard let v = value.isMissing ? 0 : value.number else { throw Failure(description: "a value is not a number") }
            return .double(v)
        case "length", "count":
            switch value {
            case .undefined, .null: return .int(0)
            case .string(let text): return .int(Int64(text.unicodeScalars.count))
            case .array(let items): return .int(Int64(items.count))
            case .object(let fields): return .int(Int64(fields.count))
            default: throw Failure(description: "a value has no length")
            }
        case "replace":
            guard arguments.count == 2 else { throw Failure(description: "replace needs two texts") }
            let from = Self.shown(arguments[0])
            return .string(from.isEmpty ? Self.shown(value) : Self.shown(value).replacingOccurrences(of: from, with: Self.shown(arguments[1])))
        case "split":
            let text = Self.shown(value)
            guard let mark = first?.text, !mark.isEmpty else { return .array(text.split(whereSeparator: \.isWhitespace).map { .string(String($0)) }) }
            return .array(text.components(separatedBy: mark).map(Value.string))
        case "join": return .string(Self.list(value).map(Self.shown).joined(separator: first.map(Self.shown) ?? ""))
        case "first": return Self.list(value).first ?? .undefined
        case "last": return Self.list(value).last ?? .undefined
        case "trim": return .string(Self.shown(value).trimmingCharacters(in: .whitespacesAndNewlines))
        case "lower": return .string(Self.shown(value).lowercased())
        case "upper": return .string(Self.shown(value).uppercased())
        case "string": return .string(Self.shown(value))
        case "list": return .array(Self.list(value))
        case "items": return .array((value.fields ?? [:]).sorted { $0.key < $1.key }.map { .array([.string($0.key), $0.value]) })
        case "map":
            if let attribute = named["attribute"] {
                return .array(Self.list(value).map { let v = $0.at(Self.shown(attribute)); return v == .undefined ? named["default"] ?? v : v })
            }
            guard let inner = first?.text, Templates.filters.contains(inner) else { throw Failure(description: "map needs an attribute or a filter") }
            return .array(try Self.list(value).map { try step(); return try filter(inner, $0, Array(arguments.dropFirst()), [:]) })
        case "select", "selectattr": return .array(try matching())
        case "reject", "rejectattr":
            let dropped = try matching()
            return .array(Self.list(value).filter { !dropped.contains($0) })
        case "min", "max":
            let numbers = Self.list(value)
            let less: (Value, Value) -> Bool = { if let a = Self.numeric($0), let b = Self.numeric($1) { a < b } else { Self.shown($0) < Self.shown($1) } }
            return (name == "min" ? numbers.min(by: less) : numbers.max(by: less)) ?? .undefined
        case "unique":
            var seen = Set<Value>()
            return .array(Self.list(value).filter { seen.insert($0).inserted })
        case "tojson": return .string(value.json.replacingOccurrences(of: "<", with: "\\u003c").replacingOccurrences(of: ">", with: "\\u003e")
            .replacingOccurrences(of: "&", with: "\\u0026").replacingOccurrences(of: "'", with: "\\u0027"))
        case "urlencode":
            if case .object(let fields) = value { return .string(fields.sorted { $0.key < $1.key }.map { "\($0.key.percentEncoded())=\(Self.shown($0.value).percentEncoded())" }.joined(separator: "&")) }
            return .string(Self.shown(value).percentEncoded(keeping: isAddress ? "" : "/"))
        // Says that a value in an address comes from the file itself.
        case "safe": return value
        default: throw Failure(description: "unknown filter \(name)")
        }
    }

    /// The `rel="next"` address of a Link header, or nothing.
    static func nextLink(_ header: String) -> String {
        for part in header.split(separator: ",") {
            let pieces = part.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let address = pieces.first, address.hasPrefix("<"), address.hasSuffix(">") else { continue }
            let next = pieces.dropFirst().contains { piece in
                let pair = piece.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                return pair.count == 2 && pair[0].lowercased() == "rel" && pair[1].trimmingCharacters(in: ["\""]).lowercased().split(separator: " ").contains("next")
            }
            if next { return String(address.dropFirst().dropLast()) }
        }
        return ""
    }
}

extension String {
    /// Every byte but letters, digits, `-._~` and `keeping` as `%XX`.
    func percentEncoded(keeping: String = "") -> String {
        addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~" + keeping)) ?? self
    }
}
