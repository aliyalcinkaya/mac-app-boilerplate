import Foundation

/// What AI tools may do with one connection's data.
public enum AgentAccess: String, Codable, Sendable, CaseIterable { case off, read, readWrite }

/// A service the person connected. Its secret is in the Keychain, never here.
public struct Connection: Codable, Sendable, Identifiable, Hashable {
    public enum Status: String, Codable, Sendable { case connected, expired, error }
    public var id: String
    public var connectorID: String
    /// What the person sees, such as the signed-in account's name.
    public var label: String
    public var status: Status
    public var agentAccess: AgentAccess
    public var lastSyncedAt: Date?
    public var lastError: String?
    public var createdAt: Date
    public init(id: String = UUID().uuidString, connectorID: String, label: String, status: Status = .connected,
                agentAccess: AgentAccess = .read, lastSyncedAt: Date? = nil, lastError: String? = nil, createdAt: Date = .now) {
        self.id = id; self.connectorID = connectorID; self.label = label; self.status = status
        self.agentAccess = agentAccess; self.lastSyncedAt = lastSyncedAt; self.lastError = lastError; self.createdAt = createdAt
    }
}

/// One conversation. Its messages are stored one by one.
public struct ChatThread: Codable, Sendable, Identifiable, Hashable {
    public var id: String
    public var title: String
    public var runtimeID: String
    /// The runtime's own session id, so the next turn continues it.
    public var runtimeSession: String?
    public var createdAt: Date
    public var updatedAt: Date
    public init(id: String = UUID().uuidString, title: String, runtimeID: String, runtimeSession: String? = nil,
                createdAt: Date = .now, updatedAt: Date = .now) {
        self.id = id; self.title = title; self.runtimeID = runtimeID; self.runtimeSession = runtimeSession
        self.createdAt = createdAt; self.updatedAt = updatedAt
    }
}

/// A picture or a text the person added to a chat message. The store keeps its contents, so the file it came from may go.
public struct ChatAttachment: Codable, Sendable, Identifiable, Hashable {
    public enum Kind: String, Codable, Sendable, CaseIterable { case image, text }
    public var id: String
    /// The file's name, as the person knows it.
    public var name: String
    public var kind: Kind
    /// What the contents are: `image/png`, `image/jpeg` or `text/plain`.
    public var type: String
    public init(id: String = UUID().uuidString, name: String, kind: Kind, type: String) {
        self.id = id; self.name = name; self.kind = kind; self.type = type
    }
}

/// An attachment with its contents.
public struct ChatFile: Sendable, Identifiable, Hashable {
    public var id: String { attachment.id }
    public var attachment: ChatAttachment
    public var data: Data
    public init(_ attachment: ChatAttachment, data: Data) { self.attachment = attachment; self.data = data }
}

/// One line in a chat: text from either side, a tool that ran, or an error.
public struct ChatMessage: Codable, Sendable, Identifiable, Hashable {
    public enum Role: String, Codable, Sendable { case user, assistant, tool, error }
    public var id: String
    public var threadID: String
    public var role: Role
    /// Markdown for the assistant; the tool's name for a tool line.
    public var text: String
    /// A tool that failed.
    public var failed: Bool
    /// What went wrong, for an error line; decides which button it gets.
    public var errorKind: ShellError.Kind?
    /// What the person added. Their contents come from `RecordStore.attachment`.
    public var attachments: [ChatAttachment]
    public var createdAt: Date
    public init(id: String = UUID().uuidString, threadID: String, role: Role, text: String, failed: Bool = false,
                errorKind: ShellError.Kind? = nil, attachments: [ChatAttachment] = [], createdAt: Date = .now) {
        self.id = id; self.threadID = threadID; self.role = role; self.text = text; self.failed = failed
        self.errorKind = errorKind; self.attachments = attachments; self.createdAt = createdAt
    }
}

/// A change an agent asked for. Approved once, for exactly these arguments, then consumed.
public struct Approval: Codable, Sendable, Identifiable, Hashable {
    public enum State: String, Codable, Sendable { case pending, approved, rejected, used, expired }
    public var id: String
    public var tool: String
    /// One plain sentence saying what will happen.
    public var summary: String
    public var arguments: JSONValue
    /// Who asked: "Chat", "Claude Code", "Codex", or the MCP client's name.
    public var requestedBy: String
    /// The app's own chat that asked, when one did.
    public var threadID: String?
    public var state: State
    public var createdAt: Date
    public var decidedAt: Date?
    /// A pending or approved request older than this is refused.
    public static let lifetime: TimeInterval = 60 * 60
    /// Whether a banner shows all of `summary`. If not, the banner has no Approve, and the card opens with the exact request
    /// unfolded, so nobody approves text they were not shown. macOS cuts long banners, and tools cut long values.
    public var fitsBanner: Bool { summary.count <= 150 && !summary.contains(where: \.isNewline) }
    public init(id: String = UUID().uuidString, tool: String, summary: String, arguments: JSONValue, requestedBy: String,
                threadID: String? = nil, state: State = .pending, createdAt: Date = .now, decidedAt: Date? = nil) {
        self.id = id; self.tool = tool; self.summary = summary; self.arguments = arguments; self.requestedBy = requestedBy
        self.threadID = threadID; self.state = state; self.createdAt = createdAt; self.decidedAt = decidedAt
    }
}

/// Work that takes a while, such as a sync, with its progress.
public struct Job: Codable, Sendable, Identifiable, Hashable {
    /// `queued` is work the MCP helper asked for; only the app runs it, because only the app reads secrets.
    public enum State: String, Codable, Sendable { case queued, running, finished, failed, cancelled }
    /// Who started it.
    public enum Trigger: String, Codable, Sendable { case person, agent }
    public var id: String
    public var title: String
    public var state: State
    /// What a queued job does, such as `sync:<connection id>`. The app matches on it.
    public var request: String?
    /// 0...1, or nil when the length is unknown.
    public var progress: Double?
    public var detail: String?
    /// The page the job is about. Copy it into the job's notice, so that a click opens the page.
    public var route: Route?
    public var trigger: Trigger
    public var startedAt: Date
    public var endedAt: Date?
    public init(id: String = UUID().uuidString, title: String, state: State = .running, request: String? = nil, progress: Double? = nil,
                detail: String? = nil, route: Route? = nil, trigger: Trigger = .person, startedAt: Date = .now, endedAt: Date? = nil) {
        self.id = id; self.title = title; self.state = state; self.request = request; self.progress = progress; self.detail = detail
        self.route = route; self.trigger = trigger; self.startedAt = startedAt; self.endedAt = endedAt
    }
}

/// One notification from macOS. A click opens `route`, or the request it is about. Nothing keeps it: what lasts is on the page it leads to.
public struct AppNotice: Codable, Sendable, Identifiable, Hashable {
    /// What it does while the person already looks at the app: nothing, a line in Notification Center, or a banner.
    public enum WhileInFront: Sendable { case nothing, list, banner }
    /// A second notice with the same id takes the place of the first.
    public var id: String
    public var title: String
    public var body: String
    public var route: Route?
    /// Notification Center puts notices with the same group together.
    public var group: String?
    public var approvalID: String?
    /// Set it from `Approval.fitsBanner`. Without it the banner has only Reject.
    public var approvesFromBanner: Bool
    public init(id: String = UUID().uuidString, title: String, body: String = "", route: Route? = nil, group: String? = nil,
                approvalID: String? = nil, approvesFromBanner: Bool = false) {
        self.id = id; self.title = title; self.body = body; self.route = route; self.group = group
        self.approvalID = approvalID; self.approvesFromBanner = approvesFromBanner
    }
}

/// A place in the app: `starter://projects/2` is page "projects", item "2".
public struct Route: Codable, Sendable, Hashable {
    public var page: String
    public var item: String?
    public init(_ page: String, item: String? = nil) { self.page = page; self.item = item }

    public init?(url: URL, scheme: String) {
        guard url.scheme?.lowercased() == scheme.lowercased(), let host = url.host(percentEncoded: false), !host.isEmpty else { return nil }
        let rest = url.pathComponents.filter { $0 != "/" }
        self.init(host, item: rest.isEmpty ? nil : rest.joined(separator: "/"))
    }

    public func url(scheme: String) -> URL? {
        var c = URLComponents(); c.scheme = scheme; c.host = page
        if let item { c.path = "/" + item }
        return c.url
    }
}

/// One hit in the palette or in Spotlight, and the place it opens.
public struct SearchResult: Sendable, Identifiable, Hashable {
    public var id: String
    public var title: String
    public var subtitle: String
    public var symbol: String
    public var route: Route
    public init(id: String, title: String, subtitle: String, symbol: String, route: Route) {
        self.id = id; self.title = title; self.subtitle = subtitle; self.symbol = symbol; self.route = route
    }
}
