import Foundation
import Observation
import ShellCore

/// Asking for a permission grants it, unless it was already denied.
@MainActor @Observable public final class FakePermissions: PermissionManaging {
    public let needs: [PermissionNeed]
    public var statuses: [PermissionKind: PermissionStatus]
    public private(set) var openedSettings: [PermissionKind] = []
    public init(needs: [PermissionNeed] = [PermissionNeed(.notifications, reason: "When a job finishes or needs approval.")],
                statuses: [PermissionKind: PermissionStatus] = [:]) { self.needs = needs; self.statuses = statuses }
    public func status(_ kind: PermissionKind) async -> PermissionStatus { statuses[kind] ?? .notAsked }
    public func request(_ kind: PermissionKind) async -> PermissionStatus {
        if statuses[kind] == .denied { openSystemSettings(kind); return .denied }
        statuses[kind] = .granted
        return .granted
    }
    public func openSystemSettings(_ kind: PermissionKind) { openedSettings.append(kind) }
}

@MainActor @Observable public final class FakeLoginItem: LoginItemControlling {
    public private(set) var isEnabled: Bool
    public var error: ShellError?
    public init(isEnabled: Bool = false) { self.isEnabled = isEnabled }
    public func setEnabled(_ enabled: Bool) throws { if let error { throw error }; isEnabled = enabled }
}

@MainActor public final class FakeHotkeys: HotkeyRegistering {
    /// Shortcuts another app owns.
    public var taken: Set<KeyShortcut>
    public private(set) var registered: [String: KeyShortcut] = [:]
    private var actions: [String: @MainActor () -> Void] = [:]
    public init(taken: Set<KeyShortcut> = []) { self.taken = taken }
    public func register(_ shortcut: KeyShortcut?, id: String, action: @escaping @MainActor () -> Void) throws {
        if let shortcut, taken.contains(shortcut) { throw ShellError(.notAllowed, "\(shortcut.display) is already used.", recovery: "Choose another shortcut.") }
        registered[id] = shortcut; actions[id] = shortcut == nil ? nil : action
    }
    /// Plays the person pressing the keys.
    public func press(_ id: String) { actions[id]?() }
}

@MainActor public final class FakeNotifications: NotificationDelivering {
    public var onOpen: ((AppNotice) -> Void)?
    public var onDecision: ((_ approvalID: String, _ approve: Bool) -> Void)?
    public var whileInFront: ((AppNotice) -> AppNotice.WhileInFront)?
    /// Banners that are showing.
    public private(set) var delivered: [AppNotice] = []
    public private(set) var badge = 0
    public init() {}
    public func deliver(_ notice: AppNotice) { delivered.removeAll { $0.id == notice.id }; delivered.append(notice) }
    public func withdraw(noticeID: String) { delivered.removeAll { $0.id == noticeID } }
    public func setBadge(_ count: Int) { badge = count }
}

@MainActor public final class FakeMover: ApplicationMoving {
    public private(set) var shouldOffer: Bool
    public private(set) var moved = false
    public init(shouldOffer: Bool = true) { self.shouldOffer = shouldOffer }
    public func move() throws { moved = true; shouldOffer = false }
}

@MainActor @Observable public final class FakeNetwork: ConnectionMonitoring {
    public var isOnline: Bool
    /// What the next `recheck` finds.
    public var afterRecheck: Bool
    public init(isOnline: Bool = true, afterRecheck: Bool = true) { self.isOnline = isOnline; self.afterRecheck = afterRecheck }
    public func recheck() async -> Bool { isOnline = afterRecheck; return isOnline }
}

/// Installs nothing. `check` finds the update you give it.
@MainActor @Observable public final class FakeUpdates: UpdateControlling {
    public var state: UpdateState
    public var checksAutomatically = true
    private let update: UpdateInfo?
    public init(state: UpdateState = .idle(lastChecked: nil), update: UpdateInfo? = UpdateInfo(version: "0.2.0", notes: "- Faster start\n- Smaller fixes")) {
        self.state = state; self.update = update
    }
    public func check() { state = update.map { .available($0) } ?? .idle(lastChecked: .now) }
    public func install() { if case .available = state { state = .installing } }
    public func dismiss() { state = .idle(lastChecked: .now) }
    public func cancelBeforeQuitting() async { if case .waitingForJobs = state { dismiss() } }
}
