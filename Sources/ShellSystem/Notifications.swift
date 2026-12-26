import AppKit
import ShellCore
import UserNotifications

/// Banners through Notification Center. Make it before the app finishes launching, so a click that starts the app still arrives.
@MainActor public final class SystemNotifications: NSObject, NotificationDelivering {
    public var onOpen: ((AppNotice) -> Void)? { didSet { flush() } }
    public var onDecision: ((_ approvalID: String, _ approve: Bool) -> Void)? { didSet { flush() } }

    public var whileInFront: ((AppNotice) -> AppNotice.WhileInFront)?

    enum Response: Equatable { case open(AppNotice), decide(approvalID: String, approve: Bool) }
    nonisolated static let approvalCategory = "approval", rejectOnlyCategory = "approval-reject", approveAction = "approve", rejectAction = "reject", noticeKey = "notice"
    /// Clicks that came in before the app set its handlers.
    private var waiting: [Response] = []
    private var deliveries: [String: Task<Void, Never>] = [:]

    public override init() {
        super.init()
        guard runsInAppBundle else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        // Approving from the lock screen asks for the Mac's password first.
        let approve = UNNotificationAction(identifier: Self.approveAction, title: String(localized: "Approve"), options: .authenticationRequired)
        let reject = UNNotificationAction(identifier: Self.rejectAction, title: String(localized: "Reject"), options: .destructive)
        // Shown when the person hides previews, such as on the lock screen.
        let hidden = String(localized: "A change needs your approval.")
        center.setNotificationCategories(Set([(Self.approvalCategory, [approve, reject]), (Self.rejectOnlyCategory, [reject])].map {
            UNNotificationCategory(identifier: $0.0, actions: $0.1, intentIdentifiers: [], hiddenPreviewsBodyPlaceholder: hidden)
        }))
    }

    public func deliver(_ notice: AppNotice) {
        guard runsInAppBundle else { return }
        deliveries[notice.id] = Task {
            defer { deliveries[notice.id] = nil }
            let center = UNUserNotificationCenter.current()
            do {
                // An outside AI tool can ask for a change before the person did anything that asks for this permission. Other notices never ask,
                // and asking does nothing after the first answer.
                if notice.approvalID != nil { _ = try await center.requestAuthorization(options: [.alert, .sound, .badge]) }
                guard [.authorized, .provisional].contains(await center.notificationSettings().authorizationStatus), !Task.isCancelled else { return }
                // One that waited while the app was closed is still there.
                if notice.approvalID != nil, await center.deliveredNotifications().contains(where: { $0.request.identifier == notice.id }) { return }
                try await center.add(UNNotificationRequest(identifier: notice.id, content: Self.content(for: notice), trigger: nil))
                if Task.isCancelled { center.removeDeliveredNotifications(withIdentifiers: [notice.id]) }
            } catch {
                ShellLog.logger("notifications").info("Not shown: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    public func withdraw(noticeID: String) {
        guard runsInAppBundle else { return }
        deliveries[noticeID]?.cancel()
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [noticeID])
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [noticeID])
    }

    /// The Dock tile needs no permission, unlike a badge set through Notification Center.
    public func setBadge(_ count: Int) { NSApp?.dockTile.badgeLabel = count > 0 ? String(count) : nil }

    static func content(for notice: AppNotice) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = notice.title; content.body = notice.body
        if let group = notice.group { content.threadIdentifier = group }
        if let data = try? JSONEncoder().encode(notice) { content.userInfo = [noticeKey: String(decoding: data, as: UTF8.self)] }
        if notice.approvalID != nil { content.categoryIdentifier = notice.approvesFromBanner ? approvalCategory : rejectOnlyCategory; content.sound = .default }
        return content
    }

    nonisolated static func response(action: String, notice json: String?) -> Response? {
        guard let json, let notice = try? JSONDecoder().decode(AppNotice.self, from: Data(json.utf8)) else { return nil }
        switch action {
        case approveAction where notice.approvesFromBanner: return notice.approvalID.map { .decide(approvalID: $0, approve: true) }
        case rejectAction: return notice.approvalID.map { .decide(approvalID: $0, approve: false) }
        case UNNotificationDefaultActionIdentifier: return .open(notice)
        default: return nil
        }
    }

    nonisolated static func options(_ display: AppNotice.WhileInFront) -> UNNotificationPresentationOptions {
        switch display { case .nothing: []; case .list: [.list]; case .banner: [.banner, .list, .sound] }
    }

    nonisolated static func notice(_ content: UNNotificationContent) -> AppNotice? {
        (content.userInfo[noticeKey] as? String).flatMap { try? JSONDecoder().decode(AppNotice.self, from: Data($0.utf8)) }
    }

    func receive(_ response: Response) { waiting.append(response); flush() }

    private func flush() {
        // Emptied first, because a handler may set another handler, which comes back here.
        let responses = waiting; waiting = []
        for response in responses {
            switch response {
            case .open(let notice): if let onOpen { onOpen(notice) } else { waiting.append(response) }
            case .decide(let id, let approve): if let onDecision { onDecision(id, approve) } else { waiting.append(response) }
            }
        }
    }
}

extension SystemNotifications: UNUserNotificationCenterDelegate {
    /// Without this, macOS shows nothing while the app is in front.
    public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                                   willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        guard let notice = Self.notice(notification.request.content) else { return Self.options(.banner) }
        return Self.options(await display(notice) ?? .banner)
    }
    private func display(_ notice: AppNotice) -> AppNotice.WhileInFront? { whileInFront?(notice) }

    public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        guard let response = Self.response(action: response.actionIdentifier,
                                           notice: response.notification.request.content.userInfo[Self.noticeKey] as? String) else { return }
        await receive(response)
    }
}
