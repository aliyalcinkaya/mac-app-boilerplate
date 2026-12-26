import ShellCore

/// Decides whether a query reads nothing but the tables a caller may see. It goes by DuckDB's own parse of the query and refuses
/// what it does not know: `read_duckdb`, a file name after FROM, the catalog and SHOW all reach a table without naming it as one.
struct ReadCheck {
    private let tables: Set<Name>
    init(tables: Set<String>) { self.tables = Set(tables.map(Name.init)) }

    /// Two names are one for DuckDB when their bytes are, with A to Z in either case. Swift also takes “K” (the Kelvin sign) for a k and
    /// the two ways to write é for one, so a WITH name could stand in for a hidden table here and not there.
    struct Name: Hashable {
        private let bytes: [UInt8]
        init(_ name: String) { bytes = name.utf8.map { 65...90 ~= $0 ? $0 + 32 : $0 } }
    }

    /// These make rows from their arguments alone.
    private static let functions: Set = ["range", "generate_series", "unnest", "json_each", "json_tree"]
    private static let otherSources: Set = ["SUBQUERY", "JOIN", "PIVOT", "EXPRESSION_LIST", "EMPTY"]

    /// `parsed` is what json_serialize_sql gave.
    func check(_ parsed: JSONValue?) throws {
        guard let parsed, parsed["error"] == false, let statements = parsed["statements"] else {
            if parsed?["error_type"] == "parser", let message = parsed?["error_message"]?.stringValue { throw ShellError(.invalid, message) }
            throw ShellError(.notAllowed, String(localized: "The tables this query reads can’t be determined, so it can’t run here."),
                             recovery: String(localized: "Write it as one SELECT. PIVOT needs a fixed list of values, such as IN ('a', 'b')."))
        }
        try walk(statements, names: [])
    }

    /// `names` are the WITH names that count here. DuckDB looks at those before its tables.
    private func walk(_ value: JSONValue, names: Set<Name>) throws {
        if let items = value.arrayValue { return try items.forEach { try walk($0, names: names) } }
        guard var fields = value.objectValue else { return }
        var names = names
        if let with = fields.removeValue(forKey: "cte_map") {
            guard let entries = with["map"]?.arrayValue else { throw refusal("WITH") }
            for entry in entries {
                guard let name = entry["key"]?.stringValue, let query = entry["value"] else { throw refusal("WITH") }
                // Only the queries after it can use the name.
                try walk(query, names: names)
                names.insert(Name(name))
            }
        }
        if fields["type"] == "RECURSIVE_CTE_NODE", let name = fields["cte_name"]?.stringValue, let step = fields.removeValue(forKey: "right") {
            try walk(step, names: names.union([Name(name)])) // The repeated half reads its own result.
        }
        // Expressions have a class; what a query can read from has an alias and no class.
        if fields["class"] == nil, fields["alias"] != nil, let type = fields["type"]?.stringValue { try checkSource(type, fields, names) }
        for field in fields.values { try walk(field, names: names) }
    }

    private func checkSource(_ type: String, _ fields: [String: JSONValue], _ names: Set<Name>) throws {
        switch type {
        case "BASE_TABLE":
            let path = fields["qualified_name"]?["path"]?.arrayValue?.map { $0.stringValue ?? "" } ?? [], name = Name(path.last ?? "")
            let isTable = tables.contains(name) && (path.count == 1 || path.count == 2 && Name(path[0]) == Name("main"))
            guard isTable || path.count == 1 && names.contains(name) else { throw refusal(path.joined(separator: ".")) }
        case "TABLE_FUNCTION":
            let name = fields["function"]?["function_name"]?.stringValue ?? ""
            guard Self.functions.contains(name.lowercased()) else { throw refusal("\(name)()") }
        case "SHOW_REF": throw refusal("SHOW, DESCRIBE, SUMMARIZE")
        default: guard Self.otherSources.contains(type) else { throw refusal(type) }
        }
    }

    private func refusal(_ what: String) -> ShellError { ShellError(.notAllowed, String(localized: "This query can’t read from “\(what)” here.")) }
}
