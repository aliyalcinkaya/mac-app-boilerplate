import Foundation
import ShellCore

/// Notion databases shared with an internal integration: one table that lists them, and one for each with its rows.
public struct NotionConnector: Connector {
    public let id = "notion"
    public let name = "Notion"
    public var summary: String { String(localized: "The databases you share with it.") }
    public let symbol = "doc.text"
    public let category = ConnectorCategory.platforms
    public var auth: ConnectorAuth {
        .token(label: String(localized: "Integration token"), help: String(localized: "Create an internal integration, then share your databases with it in Notion."),
               helpURL: URL(string: "https://www.notion.so/profile/integrations"))
    }
    private let http: ConnectorHTTP
    private static let api = URL(string: "https://api.notion.com/v1")!

    public init() { self.init(http: ConnectorHTTP(service: "Notion")) }
    init(http: ConnectorHTTP) { self.http = http }

    public func verify(token: String) async throws -> String {
        let (me, _) = try await http.json(try request("users/me", token))
        return me["bot"]?["workspace_name"]?.stringValue ?? me["name"]?.stringValue ?? name
    }

    public func sync(token: String, progress: @escaping @Sendable (Double?, String) -> Void) async throws -> SyncOutput {
        progress(nil, String(localized: "Finding databases…"))
        // By id, so two databases with the same title keep their table names from sync to sync.
        let databases = try await all("search", ["filter": ["property": "object", "value": "data_source"]], token).rows
            .sorted { ($0["id"]?.stringValue ?? "") < ($1["id"]?.stringValue ?? "") }
        var tables: [String: [[String: JSONValue]]] = [:], list: [[String: JSONValue]] = []
        for (index, database) in databases.enumerated() {
            guard let id = database["id"]?.stringValue else { continue }
            let title = Self.text(database["title"]), slug = tableSlug(title)
            progress(Double(index) / Double(databases.count), title.isEmpty ? String(localized: "Untitled database") : title)
            let pages = try await all("data_sources/\(id)/query", [:], token)
            let base = "notion_" + (slug.isEmpty ? "untitled" : slug)
            var table = base, number = 2
            while tables[table] != nil || table == "notion_databases" { table = "\(base)_\(number)"; number += 1 }
            // A wiki lists other databases among its pages; those have a table of their own.
            tables[table] = pages.rows.filter { $0["object"]?.stringValue == "page" }.map(Self.row)
            list.append(["id": .string(id), "title": .string(title), "url": database["url"] ?? .null, "created_at": database["created_time"] ?? .null,
                         "edited_at": database["last_edited_time"] ?? .null, "table_name": .string(table), "rows": .number(Double(tables[table]!.count)),
                         "is_complete": .bool(pages.isComplete)])
        }
        tables["notion_databases"] = list
        return SyncOutput(tables: tables)
    }

    private func request(_ path: String, _ token: String, body: JSONValue? = nil) throws -> URLRequest {
        var request = URLRequest(url: Self.api.appending(path: path))
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        // The newest version that still returns every property of a page.
        request.setValue("2026-03-11", forHTTPHeaderField: "Notion-Version")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(body)
        }
        return request
    }

    /// Notion stops a query after 10,000 rows and says so; `isComplete` is false then.
    private func all(_ path: String, _ fields: [String: JSONValue], _ token: String) async throws -> (rows: [JSONValue], isComplete: Bool) {
        var body = fields.merging(["page_size": 100]) { $1 }, rows: [JSONValue] = []
        while true {
            let (page, _) = try await http.json(try request(path, token, body: .object(body)))
            guard let items = page["results"]?.arrayValue else { throw ShellError(.failed, String(localized: "Notion sent a reply that could not be read.")) }
            rows += items
            guard page["has_more"]?.boolValue == true, let cursor = page["next_cursor"]?.stringValue, body["start_cursor"]?.stringValue != cursor else {
                return (rows, page["request_status"]?["type"]?.stringValue != "incomplete")
            }
            body["start_cursor"] = .string(cursor)
        }
    }

    static func row(_ page: JSONValue) -> [String: JSONValue] {
        var row: [String: JSONValue] = [:]
        for (name, property) in page["properties"]?.objectValue ?? [:] {
            let name = name.isEmpty ? "untitled" : name
            row[name] = value(property)
            if let end = property["date"]?["end"], end != .null { row["\(name) end"] = end }
        }
        row["page_id"] = page["id"] ?? .null; row["page_url"] = page["url"] ?? .null
        row["page_created_at"] = page["created_time"] ?? .null; row["page_edited_at"] = page["last_edited_time"] ?? .null
        return row
    }

    /// One plain value for a property; several become text with commas.
    static func value(_ property: JSONValue) -> JSONValue {
        guard let type = property["type"]?.stringValue, let value = property[type] else { return .null }
        func joined(_ items: [String]) -> JSONValue { items.isEmpty ? .null : .string(items.joined(separator: ", ")) }
        switch type {
        case "title", "rich_text": let text = text(value); return text.isEmpty ? .null : .string(text)
        case "select", "status": return value["name"] ?? .null
        case "multi_select", "files": return joined((value.arrayValue ?? []).compactMap { $0["name"]?.stringValue })
        case "people": return joined((value.arrayValue ?? []).compactMap { $0["name"]?.stringValue ?? $0["id"]?.stringValue })
        case "relation": return joined((value.arrayValue ?? []).compactMap { $0["id"]?.stringValue })
        case "created_by", "last_edited_by": return value["name"] ?? value["id"] ?? .null
        case "date": return value["start"] ?? .null
        case "formula": return Self.value(value)
        case "rollup":
            guard let items = value["array"]?.arrayValue else { return Self.value(value) }
            return joined(items.map(Self.value).filter { $0 != .null }.map { $0.stringValue ?? $0.canonicalText })
        case "unique_id":
            guard let number = value["number"]?.numberValue else { return .null }
            return .string((value["prefix"]?.stringValue.map { "\($0)-" } ?? "") + "\(Int(number))")
        case "verification": return value["state"] ?? .null
        case "place": return value["name"] ?? .null
        case "button", "unsupported": return .null
        default: return value
        }
    }

    private static func text(_ parts: JSONValue?) -> String { (parts?.arrayValue ?? []).compactMap { $0["plain_text"]?.stringValue }.joined() }
}
