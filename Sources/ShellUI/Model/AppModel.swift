import AppKit
import Observation
import ShellCore
import SwiftUI

/// One per app. Everything on screen reads from here; views get it with `@Environment(AppModel.self)`.
@MainActor @Observable public final class AppModel {
    public let identity: AppIdentity
    public let paths: AppPaths
    public let settings: ShellSettings
    @ObservationIgnored public let services: ShellServices
    @ObservationIgnored public let configuration: ShellConfiguration
    public let jobs: JobCenter

    /// Kept in step with the store, also when the MCP helper writes to it.
    public private(set) var connections: [Connection] = []
    public private(set) var pendingApprovals: [Approval] = []
    /// What failed since the app opened. The sidebar shows it until the person dismisses it, also when notifications are off.
    public private(set) var failedJobs: [Job] = []
    public private(set) var licence: LicenceState = .notNeeded
    public var isOnline: Bool { services.network.isOnline }
    /// An app without agents has no chat pane either.
    var hasChat: Bool { !services.runtimes.isEmpty }
    /// Names chats and summarizes notes. Nil without one, or when the person switched it off.
    public var textAssistant: (any TextAssistant)? { settings.assistantOn ? services.textAssistant : nil }
    /// Set by the frame; opens a route in the front window, or in a new tab.
    @ObservationIgnored public var openRoute: ((Route, _ inNewTab: Bool) -> Void)?
    /// Connections already gone from the screen while their Undo is still on offer. See `disconnect`.
    @ObservationIgnored var leaving: Set<String> = [] { didSet { reload([.connections]) } }
    @ObservationIgnored var disconnecting: [String: Task<Void, Never>] = [:]
    /// True while the vault makes a backup or puts other data in place. The app does not quit then: halfway, some files are new and some old.
    var vaultIsBusy: Bool { vaultWork > 0 }
    @ObservationIgnored private var vaultWork = 0
    @ObservationIgnored private var watchers: [Task<Void, Never>] = []
    @ObservationIgnored private var expiry: Task<Void, Never>?

    public init(identity: AppIdentity, paths: AppPaths, services: ShellServices, configuration: ShellConfiguration) {
        self.identity = identity; self.paths = paths; self.services = services; self.configuration = configuration
        settings = ShellSettings(store: services.store, sidebarTransparency: configuration.sidebarTransparency)
        jobs = JobCenter(store: services.store)
    }

    /// Starts watching the store. Call once, after launch.
    public func start() {
        guard watchers.isEmpty else { return }
        services.notifications.onDecision = { [weak self] id, approve in
            guard let self, !decide(id, approve: approve) else { return }
            notify(AppNotice(title: String(localized: "This request can no longer be answered"),
                             body: String(localized: "It expired or was already decided. Ask for the change again if you still want it.")))
        }
        services.notifications.whileInFront = { [weak self] in self?.whileInFront($0) ?? .banner }
        jobs.onEnd = { [weak self] in self?.ended($0) }
        track("app_opened")
        reloadRecords()
        // After the records: a click that started the app may be about a request among them.
        services.notifications.onOpen = { [weak self] in self?.open($0) }
        watchers.append(Task { [weak self, store = services.store] in
            for await area in store.changes([.connections, .approvals, .jobs]) { self?.reload([area]) }
        })
    }

    public func stop() { watchers.forEach { $0.cancel() }; watchers = []; expiry?.cancel() }

    /// Reads again what the store holds, also after a restore or a delete replaced it.
    func reloadRecords() {
        jobs.clear()
        failedJobs = []
        chat.reload()
        refreshLicence()
        reload([.connections, .approvals])
    }

    private func reload(_ areas: Set<StoreArea>) {
        let store = services.store
        if areas.contains(.connections) { connections = ((try? store.connections()) ?? connections).filter { !leaving.contains($0.id) } }
        if areas.contains(.approvals), let now = try? store.approvals(state: .pending) {
            let live = now.filter { $0.createdAt.timeIntervalSinceNow > -Approval.lifetime }
            let known = Set(pendingApprovals.map(\.id))
            pendingApprovals = live
            // Answered or withdrawn elsewhere, so its banner has nothing left to ask.
            known.subtracting(live.map(\.id)).forEach(withdrawBanner)
            for approval in live where !known.contains(approval.id) {
                notify(AppNotice(id: Self.noticeID(approval: approval.id), title: String(localized: "\(approval.requestedBy) wants to make a change"),
                                 body: approval.summary, route: approval.threadID.map { Route(ShellPageID.chat, item: $0) }, group: "approvals", approvalID: approval.id,
                                 approvesFromBanner: approval.fitsBanner))
            }
            reloadAtNextExpiry()
        }
        if areas.contains(.jobs) {
            for job in (try? store.jobs(limit: 20)) ?? [] where job.state == .queued && !jobs.jobs.contains(where: { $0.id == job.id }) {
                if !configuration.runQueued(self, job) {
                    var failed = job; failed.state = .failed; failed.detail = String(localized: "The app does not know this request."); failed.endedAt = .now
                    try? store.save(failed)
                }
            }
        }
        updateBadge()
    }

    /// Nothing changes in the store when a request gets too old, so nobody else would take it off the Dock icon and out of the chats.
    private func reloadAtNextExpiry() {
        expiry?.cancel()
        guard let next = pendingApprovals.map(\.expiresAt).min() else { return }
        expiry = Task { [weak self] in
            guard (try? await Task.sleep(for: .seconds(max(0, next.timeIntervalSinceNow) + 0.1))) != nil else { return }
            self?.reload([.approvals])
        }
    }

    private func updateBadge() { services.notifications.setBadge(pendingApprovals.count) }

    // MARK: Notifications

    /// Shows a notification from macOS, when the person allows them. It is gone when they clear it, so what they must not miss also shows in the app.
    public func notify(_ notice: AppNotice) { services.notifications.deliver(notice) }

    /// Asks for notifications, once ever. Call it when the person starts something whose end they will want to hear about.
    public func askToNotify() {
        Task { [permissions = services.permissions] in
            if await permissions.status(.notifications) == .notAsked { _ = await permissions.request(.notifications) }
        }
    }

    private static func noticeID(approval id: String) -> String { "approval-\(id)" }

    private func ended(_ job: Job) {
        guard job.state != .cancelled else { return }
        failedJobs.removeAll { $0.id == job.id || ($0.request != nil && $0.request == job.request) }
        let detail = job.detail ?? "", connection = job.request.flatMap { $0.hasPrefix("sync:") ? "connection:" + $0.dropFirst(5) : nil }
        if job.state == .failed { failedJobs.insert(job, at: 0) }
        // Someone who looks at the app sees it there. An Undo that is still on offer stays.
        else if NSApp?.isActive == true, let window = ShellAppDelegate.current?.frontWindow, window.toast?.action == nil {
            window.toast = Toast(detail.isEmpty ? String(localized: "\(job.title) is done") : "\(job.title): \(detail)")
        }
        // The same work again takes the place of its last notice.
        notify(AppNotice(id: Self.jobPrefix + (job.request ?? job.id), title: job.title, body: detail, route: job.route, group: connection ?? "jobs"))
    }
    private static let jobPrefix = "job-"

    public func dismissFailure(_ id: String) { failedJobs.removeAll { $0.id == id } }

    /// A banner over what the person already sees would only be in the way.
    private func whileInFront(_ notice: AppNotice) -> AppNotice.WhileInFront {
        if let id = notice.approvalID { return ShellAppDelegate.current?.frontWindow.map { shows(approvalID: id, in: $0) } == true ? .nothing : .banner }
        return notice.id.hasPrefix(Self.jobPrefix) ? .list : .banner
    }

    func shows(approvalID: String, in window: WindowModel) -> Bool {
        if window.sheet == .approvals { return true }
        guard hasChat && settings.chatVisible || window.route.page == ShellPageID.chat, let thread = window.threadID else { return false }
        return chat.approvals(for: thread).contains { $0.id == approvalID }
    }

    /// A click on a notice.
    private func open(_ notice: AppNotice) {
        if let route = notice.route, canOpen(route) { openRoute?(route, false); return }
        // Without a page of its own, a notice brings the app to the front.
        ShellAppDelegate.current?.open(nil, inNewTab: false)
        if notice.approvalID != nil, let window = ShellAppDelegate.current?.frontWindow { showApprovals(in: window) }
    }

    /// Every request that waits, wherever it came from.
    func showApprovals(in window: WindowModel) {
        if pendingApprovals.isEmpty { window.toast = Toast(String(localized: "No change waits for you any more.")) }
        // Another sheet may hold something the person typed. The sidebar still says that a change waits.
        else if window.sheet == nil { window.sheet = .approvals }
    }

    @discardableResult public func decide(_ approvalID: String, approve: Bool) -> Bool {
        do {
            try services.store.decide(approvalID: approvalID, approve: approve)
            pendingApprovals.removeAll { $0.id == approvalID }
            withdrawBanner(approvalID)
            updateBadge()
            return true
        } catch {
            reload([.approvals])
            return false
        }
    }

    private func withdrawBanner(_ approvalID: String) { services.notifications.withdraw(noticeID: Self.noticeID(approval: approvalID)) }

    public func refreshLicence() { licence = services.licence?.state() ?? .notNeeded }

    /// A trial or a key can end while the app is open. Another open sheet puts this off until the person comes back the next time.
    func checkLicence(in window: WindowModel) {
        refreshLicence()
        if !licence.allowsUse, window.sheet == nil { window.sheet = .licenceNeeded }
    }

    /// Names and counts only, never what a person wrote.
    func track(_ event: String, _ properties: [String: JSONValue] = [:]) { services.telemetry?.track(event, properties) }

    func trackPage(_ route: Route) { track("page_opened", ["page": .string(route.page)]) }

    /// The one way a command runs, from the menu bar, the palette or a shortcut.
    func run(_ command: ShellCommand, in window: WindowModel?) {
        track("command_run", ["command": .string(command.id)])
        command.run(self, window)
    }

    /// Work that must not be cut off or skipped when the app quits.
    func finishBeforeQuitting() async {
        // First, or an update that waits would install without its backup.
        await services.updates?.cancelBeforeQuitting()
        // Together, so a slow server does not take the app's own cleanup's time.
        async let own: Void = configuration.beforeQuitting()
        async let sent: Void? = services.telemetry?.flush()
        for task in disconnecting.values { await task.value }
        _ = await (own, sent)
    }

    /// Runs work of the vault and keeps the app open until it ends.
    func whileVaultWorks<T>(_ work: () async throws -> T) async rethrows -> T {
        vaultWork += 1
        defer { vaultWork -= 1 }
        return try await work()
    }

    // MARK: Lookups

    public func page(_ id: String) -> ShellPage? { configuration.pages.first { $0.id == id } }
    /// The person's shortcut for a command, or its default.
    public func shortcut(for command: ShellCommand) -> KeyShortcut? { settings.shortcuts[command.id] ?? command.shortcut }

    public func open(_ url: URL) {
        guard let route = Route(url: url, scheme: identity.urlScheme),
              route.page == "settings" || page(route.page) != nil else { return }
        openRoute?(route, false)
    }

    public var accentColor: Color { settings.accent.color }
}

public extension AccentChoice {
    var color: Color {
        switch self {
        case .system: .accentColor
        case .blue: .blue
        case .purple: .purple
        case .pink: .pink
        case .red: .red
        case .orange: .orange
        case .yellow: .yellow
        case .green: .green
        case .graphite: .gray
        }
    }
}

/// A message at the bottom of the window, with an optional Undo.
public struct Toast: Identifiable {
    public let id = UUID()
    public var text: String
    public var actionTitle: LocalizedStringResource?
    public var action: (@MainActor () -> Void)?
    /// Runs once when the message goes away for any reason, after `action`: the moment an Undo is no longer on offer.
    public var onClose: (@MainActor () -> Void)?
    public init(_ text: String, actionTitle: LocalizedStringResource? = nil, action: (@MainActor () -> Void)? = nil,
                onClose: (@MainActor () -> Void)? = nil) {
        self.text = text; self.actionTitle = actionTitle; self.action = action; self.onClose = onClose
    }
}

/// The sheets a window can show.
public enum ShellSheet: Hashable, Identifiable {
    case releaseNotes, whatsNew, feedback, deleteEverything, licence, approvals
    /// The license sheet after the trial has ended: it offers only to quit until there is a key.
    case licenceNeeded
    case connect(connectorID: String), reconnect(connectionID: String)
    /// Other answers in the setup form of a connection.
    case connectionSettings(connectionID: String)
    public var id: Self { self }
}

/// One per window; with native tabs, one per tab.
@MainActor @Observable public final class WindowModel {
    public private(set) var route: Route
    public private(set) var backStack: [Route] = []
    public private(set) var forwardStack: [Route] = []
    /// Goes up each time a page is asked for, also when it is the one on screen. A page that selects `route.item` observes this, not the
    /// route, so the same link works a second time.
    public private(set) var visits = 0
    public var sheet: ShellSheet?
    public var toast: Toast? { didSet { if oldValue?.id != toast?.id { oldValue?.onClose?() } } }
    public var paletteOpen = false
    /// The chat this window shows, in the pane and on the Chat page.
    public var threadID: String?
    @ObservationIgnored public weak var window: NSWindow?
    @ObservationIgnored public var undoManager: UndoManager? { window?.undoManager }

    public init(route: Route = Route("home"), threadID: String? = nil) { self.route = route; self.threadID = threadID }

    public func go(_ next: Route) {
        visits += 1
        guard next != route else { return }
        backStack.append(route); if backStack.count > 100 { backStack.removeFirst() }
        forwardStack = []; route = next
    }
    public func back() { guard let last = backStack.popLast() else { return }; forwardStack.append(route); route = last; visits += 1 }
    public func forward() { guard let next = forwardStack.popLast() else { return }; backStack.append(route); route = next; visits += 1 }

    /// An Undo made for data that has been replaced would write the old records into the new data.
    func forgetUndo() { toast = nil; undoManager?.removeAllActions() }
}
