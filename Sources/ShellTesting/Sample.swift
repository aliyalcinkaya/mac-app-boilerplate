import Foundation
import ShellCore

/// Made-up data for tests, previews and the gallery. Dates count back from a fixed moment, so pictures stay the same.
public enum Sample {
    public static let now = Date(timeIntervalSince1970: 1_790_000_000)
    public static func ago(minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }

    public static let identity = AppIdentity(name: "Starter", bundleID: "com.example.starter", urlScheme: "starter", version: "0.1.0", build: "1")

    /// A new, empty data folder in the temporary directory. The caller deletes it.
    public static func paths() throws -> AppPaths {
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appending(path: "shell-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory),
                             isIsolated: true)
        try paths.createDirectories()
        return paths
    }

    public static let connections = [
        Connection(id: "crm", connectorID: "example", label: "Example CRM", agentAccess: .readWrite, lastSyncedAt: ago(minutes: 12), createdAt: ago(minutes: 9000)),
        Connection(id: "shop", connectorID: "example", label: "Example Shop", status: .expired, lastSyncedAt: ago(minutes: 2900),
                   lastError: "The sign-in has expired.", createdAt: ago(minutes: 8000)),
    ]

    public static let threads = [
        ChatThread(id: "revenue", title: "Revenue last month", runtimeID: "claude", createdAt: ago(minutes: 60), updatedAt: ago(minutes: 5)),
        ChatThread(id: "contacts", title: "New contacts", runtimeID: "claude", createdAt: ago(minutes: 1500), updatedAt: ago(minutes: 1440)),
    ]

    public static let messages = [
        ChatMessage(id: "m1", threadID: "revenue", role: .user, text: "How was revenue last month?", createdAt: ago(minutes: 7)),
        ChatMessage(id: "m2", threadID: "revenue", role: .tool, text: "query_data", createdAt: ago(minutes: 6)),
        ChatMessage(id: "m3", threadID: "revenue", role: .assistant, text: "Revenue was **$48,200**, up 6% on the month before.\n\n- Shop: $31,900\n- Services: $16,300",
                    createdAt: ago(minutes: 5)),
        ChatMessage(id: "m4", threadID: "contacts", role: .user, text: "Who joined this week?", createdAt: ago(minutes: 1441)),
        ChatMessage(id: "m5", threadID: "contacts", role: .error, text: "You’re offline.", errorKind: .offline, createdAt: ago(minutes: 1440)),
    ]

    /// Made now, because a request older than an hour can no longer be answered.
    public static func approval(id: String = "sync") -> Approval {
        Approval(id: id, tool: "sync_connection", summary: "Sync Example CRM now", arguments: ["connection": "crm"], requestedBy: "Claude Code")
    }

    public static let jobs = [
        Job(id: "import", title: "Import from Example CRM", state: .finished, progress: 1, detail: "1,204 rows read", startedAt: ago(minutes: 14), endedAt: ago(minutes: 12)),
        Job(id: "export", title: "Export report", state: .failed, detail: "The disk is full.", startedAt: ago(minutes: 200), endedAt: ago(minutes: 199)),
    ]

    public static let tables: [String: [[String: JSONValue]]] = [
        "contacts": (1...25).map { (n: Int) -> [String: JSONValue] in
            let city: String = ["Sydney", "Berlin", "Austin"][n % 3]
            return ["id": JSONValue.number(Double(n)), "name": JSONValue.string("Contact \(n)"), "city": JSONValue.string(city)]
        },
        "revenue": (1...12).map { (n: Int) -> [String: JSONValue] in
            let amount: Int = 30_000 + n * 1_500 + (n % 4) * 900
            return ["month": JSONValue.string(String(format: "2026-%02d", n)), "amount": JSONValue.number(Double(amount))]
        },
    ]

    public static let searchResults = [
        SearchResult(id: "project-1", title: "Website", subtitle: "Project", symbol: "folder", route: Route("projects", item: "1")),
        SearchResult(id: "project-2", title: "Spring launch", subtitle: "Project", symbol: "folder", route: Route("projects", item: "2")),
    ]

    /// Two tools: one reads, one waits for approval.
    public static let tools = [
        AgentTool(name: "list_projects", description: "Lists projects.", inputSchema: ["type": "object", "properties": [:]], changesData: false) { _, _ in
            .array(searchResults.map { ["id": .string($0.id), "title": .string($0.title)] })
        },
        AgentTool(name: "rename_project", description: "Renames a project.",
                  inputSchema: ["type": "object", "properties": ["id": ["type": "string"], "title": ["type": "string"]], "required": ["id", "title"]],
                  changesData: true, summary: { "Rename project \($0["id"]?.stringValue ?? "") to \($0["title"]?.stringValue ?? "")" }) { arguments, _ in arguments },
    ]

    /// A store with everything above in it.
    public static func store() -> InMemoryStore {
        InMemoryStore(connections: connections, threads: threads, messages: messages, approvals: [approval()], jobs: jobs)
    }
}
