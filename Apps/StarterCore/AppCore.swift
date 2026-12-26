import Foundation
import ShellCore
import ShellData
import ShellMCP
import ShellStore

/// What the app and its MCP helper share: who the app is, its records, its data file and its tools.
public struct AppCore: Sendable {
    public let identity: AppIdentity
    public let paths: AppPaths
    public let store: SQLiteStore
    public let records: Records
    public let warehouse: DuckDBWarehouse
    public let tools: [AgentTool]
    /// The pages this app has, when it is one of several from this code (docs/several-apps.md). Nil means all.
    public let pages: Set<String>?

    public init(identity: AppIdentity = .bundled(), pages: Set<String>? = Bundle.main.setting("ShellPages").map { Set($0.split(separator: " ").map(String.init)) },
                environment: [String: String] = ProcessInfo.processInfo.environment) throws {
        self.identity = identity; self.pages = pages
        ShellLog.configure(identity: identity)
        paths = AppPaths(identity: identity, environment: environment)
        try paths.createDirectories()
        store = try SQLiteStore(url: paths.database, migrations: Records.migrations)
        records = Records(pool: store.pool)
        warehouse = DuckDBWarehouse(file: paths.warehouse)
        tools = StarterTools.all(records: records, store: store, warehouse: warehouse).filter { tool in pages.map { $0.contains(StarterTools.page(of: tool.name)) } ?? true }
    }

    /// Tells an agent what the app is for. The chat and the MCP server both use it.
    public var instructions: String {
        let kinds = [("projects", "projects"), ("notes", "notes"), ("integrations", "data tables")].filter { has($0.0) }.map(\.1)
        let list = kinds.formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
        return """
        \(identity.name) is a Mac app that keeps \(list) on this Mac. \
        Use its tools for anything about them: list or get first, then change. \
        \(has("integrations") ? "For numbers from the data tables, call list_tables, then query_data with one SELECT in DuckDB's SQL. What the other tools list is not in those tables: answer from their results. " : "")\
        Every change waits for the person's approval in the app. Keep answers short and name the \(list) you used.
        """
    }

    /// For `FileVault`. A backup can be older than the connection that filled a table, and the table stays. It must also stay hidden from AI tools.
    public static func keepTablesHidden(_ now: SQLiteStore, _ restored: SQLiteStore) throws {
        try restored.setValue(StarterTools.hiddenTables(in: now), forKey: StarterTools.hiddenKey)
    }

    public func has(_ page: String) -> Bool { pages?.contains(page) ?? true }

    /// Runs the MCP helper until the AI tool closes its end.
    public func serve() async throws {
        try await MCPToolServer(identity: identity, paths: paths, tools: tools, store: store, instructions: instructions).run()
    }
}

public extension AppIdentity {
    /// Read from Info.plist, which scripts/build-app writes from App.env. The helper sits in the same bundle, so it reads the same one.
    /// Outside a bundle, such as in tests, it is a copy without any addresses.
    static func bundled(_ bundle: Bundle = .main) -> AppIdentity {
        let (version, build) = versionInfo(bundle)
        guard let scheme = bundle.setting("ShellURLScheme"), let id = bundle.bundleIdentifier, let name = bundle.setting("CFBundleName") else {
            return AppIdentity(name: "Starter", bundleID: "dev.macappshell.starter.unbundled", urlScheme: "starter", version: version, build: build)
        }
        func url(_ key: String) -> URL? { bundle.setting(key).flatMap(URL.init(string:)) }
        return AppIdentity(name: name, bundleID: id, urlScheme: scheme, version: version, build: build,
                           helpURL: url("ShellHelpURL"), feedbackURL: url("ShellFeedbackURL"), telemetryURL: url("ShellTelemetryURL"))
    }
}

public extension Bundle {
    /// A text value from Info.plist; nil when it is missing or empty, which is how App.env switches a feature off.
    func setting(_ key: String) -> String? { (infoDictionary?[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
    /// The build with sample records: scripts/build-app preview.
    var isPreview: Bool { setting("ShellBuildKind") == "preview" }
}

public enum ReleaseNotes {
    /// The finished versions in CHANGELOG.md, newest first, without its introduction and "Unreleased".
    public static func text(_ changelog: String) -> String {
        let parts = "\n\(changelog)".components(separatedBy: "\n## ").dropFirst()
        return parts.filter { !$0.hasPrefix("Unreleased") }.map { "## " + $0.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: "\n\n")
    }
}
