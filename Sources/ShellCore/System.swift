import Foundation
import Observation

// MARK: - Permissions

/// The macOS permissions the shell can ask for.
public enum PermissionKind: String, Sendable, CaseIterable, Identifiable {
    case notifications, accessibility, fullDiskAccess, screenRecording, microphone, camera, automation
    public var id: String { rawValue }
}
/// What the person has answered so far.
public enum PermissionStatus: Sendable, Hashable { case granted, denied, notAsked }

/// What the app asks for and why, in one plain sentence.
public struct PermissionNeed: Sendable, Hashable, Identifiable {
    public var id: String { kind.rawValue }
    public var kind: PermissionKind
    public var reason: String
    public init(_ kind: PermissionKind, reason: String) { self.kind = kind; self.reason = reason }
}

/// Reads and asks for the permissions the app names in `needs`.
@MainActor public protocol PermissionManaging: AnyObject {
    var needs: [PermissionNeed] { get }
    func status(_ kind: PermissionKind) async -> PermissionStatus
    /// Shows the system prompt when macOS has one, otherwise opens System Settings.
    func request(_ kind: PermissionKind) async -> PermissionStatus
    func openSystemSettings(_ kind: PermissionKind)
}

// MARK: - Mac services

/// Opens the app when the person logs in.
@MainActor public protocol LoginItemControlling: AnyObject {
    var isEnabled: Bool { get }
    func setEnabled(_ enabled: Bool) throws
}

/// Shortcuts that work while another app is in front.
@MainActor public protocol HotkeyRegistering: AnyObject {
    /// Works from any app. Nil removes it. Throws when another app already owns the keys.
    func register(_ shortcut: KeyShortcut?, id: String, action: @escaping @MainActor () -> Void) throws
}

/// Banners, their buttons, and the number on the Dock icon.
@MainActor public protocol NotificationDelivering: AnyObject {
    /// Called when the person clicks a banner or one of its buttons.
    var onOpen: ((AppNotice) -> Void)? { get set }
    var onDecision: ((_ approvalID: String, _ approve: Bool) -> Void)? { get set }
    /// Asked for each notice that arrives while the app is in front. Without an answer it is a banner.
    var whileInFront: ((AppNotice) -> AppNotice.WhileInFront)? { get set }
    /// A banner through the system. Approval notices get a Reject button, and Approve when `approvesFromBanner` is set.
    /// Only a request for approval may ask for the permission here; see `AppModel.askToNotify`.
    func deliver(_ notice: AppNotice)
    func withdraw(noticeID: String)
    func setBadge(_ count: Int)
}

/// Puts records into the Mac's own search.
public protocol SpotlightIndexing: Sendable {
    func index(_ items: [SearchResult]) async throws
    func remove(ids: [String]) async throws
    func removeAll() async throws
}

/// Gathers what helps to solve a problem, for the person to send.
public protocol DiagnosticsCollecting: Sendable {
    /// One zip: logs, versions, settings without values that could be private. Never secrets or records.
    func collect() async throws -> URL
}

/// Sends the feedback form.
public protocol FeedbackSending: Sendable {
    /// Sends to `AppIdentity.feedbackURL`; throws `.unavailable` when the app has none.
    func send(message: String, email: String?, diagnostics: URL?) async throws
}

/// First launch from Downloads or a disk image.
@MainActor public protocol ApplicationMoving: AnyObject {
    var shouldOffer: Bool { get }
    /// Copies to Applications, opens the copy and quits.
    func move() throws
}

/// Whether this Mac is online.
@MainActor public protocol ConnectionMonitoring: AnyObject {
    var isOnline: Bool { get }
    func recheck() async -> Bool
}

/// The text a person pastes into an AI tool the app does not set up itself.
public struct MCPServerInfo: Sendable, Hashable {
    /// Environment the app's own chat sets for the helper: who asks, and from which chat.
    public static let callerVariable = "SHELL_MCP_CALLER"
    public static let threadVariable = "SHELL_MCP_THREAD"
    /// Short name in the AI tool's list, such as "starter".
    public var name: String
    public var command: String
    public var arguments: [String]
    public init(name: String, command: String, arguments: [String] = []) {
        self.name = name; self.command = command; self.arguments = arguments
    }
    public var setupText: String {
        let server = JSONValue.object(["command": .string(command), "args": .array(arguments.map { .string($0) })])
        return JSONValue.object(["mcpServers": .object([name: server])]).prettyText
    }
}

// MARK: - Jobs

/// Long work with progress. Survives closing a window; an update waits for it.
@MainActor @Observable public final class JobCenter {
    public private(set) var jobs: [Job] = []
    public var running: [Job] { jobs.filter { $0.state == .running } }
    /// Called once when a job ends, for a notification.
    @ObservationIgnored public var onEnd: ((Job) -> Void)?
    @ObservationIgnored private let store: any RecordStore
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var idle: [CheckedContinuation<Void, Never>] = []

    public init(store: any RecordStore) {
        self.store = store
        var saved = (try? store.jobs(limit: .max)) ?? []
        // A job still marked running belongs to a launch that ended before it did, however long ago.
        for i in saved.indices where saved[i].state == .running {
            saved[i].state = .failed; saved[i].detail = String(localized: "The app closed before this finished."); saved[i].endedAt = .now
            try? store.save(saved[i])
        }
        jobs = Array(saved.prefix(50))
    }

    public typealias Progress = @Sendable (_ fraction: Double?, _ detail: String) -> Void

    /// `route` is the page the job is about; its notice opens that. A job that was waiting in the store under this id keeps who asked for it.
    @discardableResult
    public func run(_ title: String, id: String = UUID().uuidString, request: String? = nil, route: Route? = nil,
                    work: @escaping @Sendable (@escaping Progress) async throws -> String) -> Job {
        let waiting = ((try? store.jobs(limit: 50)) ?? []).first { $0.id == id && $0.state == .queued }
        let job = Job(id: id, title: title, request: request, route: route, trigger: waiting?.trigger ?? .person)
        jobs.removeAll { $0.id == id }
        jobs.insert(job, at: 0)
        try? store.save(job)
        tasks[id] = Task { [weak self] in
            do {
                let detail = try await work { [weak self] fraction, detail in
                    Task { @MainActor [weak self] in self?.update(id) { $0.progress = fraction; $0.detail = detail } }
                }
                self?.end(id, .finished, detail)
            } catch is CancellationError {
                self?.end(id, .cancelled, nil)
            } catch {
                self?.end(id, .failed, ShellError.text(error))
            }
        }
        return job
    }

    public func cancel(_ id: String) { tasks[id]?.cancel() }
    /// Forgets ended jobs, after their records were deleted.
    public func clear() { jobs.removeAll { tasks[$0.id] == nil } }

    /// Returns when no job is running.
    public func waitUntilIdle() async {
        guard !tasks.isEmpty else { return }
        await withCheckedContinuation { idle.append($0) }
    }

    private func update(_ id: String, _ change: (inout Job) -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == id }), jobs[i].state == .running else { return }
        change(&jobs[i])
    }

    private func end(_ id: String, _ state: Job.State, _ detail: String?) {
        update(id) { $0.state = state; $0.detail = detail; $0.endedAt = .now; if state == .finished { $0.progress = 1 } }
        tasks[id] = nil
        if let job = jobs.first(where: { $0.id == id }) { try? store.save(job); onEnd?(job) }
        if tasks.isEmpty { idle.forEach { $0.resume() }; idle = [] }
    }
}
