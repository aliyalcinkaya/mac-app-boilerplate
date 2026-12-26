import AppKit

/// Shows macOS's own tabs in the toolbar's row. AppKit adds its tab bar as a title bar accessory below the toolbar, and has no setting for
/// another place, so this window puts that accessory between the page's name and the buttons at the end of the row.
final class ShellTabWindow: NSWindow {
    /// Where the tabs start, from the window's left edge.
    var tabsStart: CGFloat = 200 { didSet { if tabsStart != oldValue { fitTabs() } } }
    /// As AppKit draws them in a row of their own.
    private static let tabHeight: CGFloat = 28
    private var buttons: NSTitlebarAccessoryViewController?
    private weak var tabs: NSTitlebarAccessoryViewController?
    private var watch: (any NSObjectProtocol)?

    /// The buttons at the end of the row. They are not in the toolbar, because it keeps its items to the left of the tabs.
    func addButtons(_ view: NSView) {
        let accessory = NSTitlebarAccessoryViewController()
        accessory.view = view
        accessory.layoutAttribute = .trailing
        view.setFrameSize(view.fittingSize)
        buttons = accessory
        super.addTitlebarAccessoryViewController(accessory)
    }

    override func addTitlebarAccessoryViewController(_ accessory: NSTitlebarAccessoryViewController) {
        // The app adds nothing below the toolbar, so what comes there is the tab bar.
        guard accessory.layoutAttribute == .bottom else { return super.addTitlebarAccessoryViewController(accessory) }
        accessory.layoutAttribute = .trailing
        super.addTitlebarAccessoryViewController(accessory)
        tabs = accessory
        super.titleVisibility = .hidden
        // AppKit gives it a width of its own when the tab comes to the front.
        watch.map(NotificationCenter.default.removeObserver)
        accessory.view.postsFrameChangedNotifications = true
        watch = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: accessory.view, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.fitTabs() }
        }
        fitTabs()
    }

    /// The selected tab has the page's name already. SwiftUI shows the title again whenever the toolbar changes.
    override var titleVisibility: NSWindow.TitleVisibility {
        get { super.titleVisibility }
        set { super.titleVisibility = showsTabs ? .hidden : newValue }
    }

    override func setFrame(_ frame: NSRect, display: Bool) {
        super.setFrame(frame, display: display)
        fitTabs()
    }

    /// The bar moves to the window of the selected tab some time after that window has its accessory, and a tab can become a window of its own.
    override func update() {
        super.update()
        let title: NSWindow.TitleVisibility = showsTabs ? .hidden : .visible
        if titleVisibility != title { titleVisibility = title }
        fitTabs()
    }

    private var showsTabs: Bool { tabs != nil && tabGroup?.isTabBarVisible == true }

    private func fitTabs() {
        guard let view = tabs?.view else { return }
        let width = max(120, frame.width - tabsStart - (buttons?.view.frame.width ?? 0))
        if abs(view.frame.width - width) > 0.5 { view.setFrameSize(NSSize(width: width, height: view.frame.height)) }
        // AppKit leaves more room below the tabs than above. In this row they are level with the buttons.
        let row = NSRect(x: 0, y: (view.bounds.height - Self.tabHeight) / 2, width: view.bounds.width, height: Self.tabHeight)
        for bar in view.subviews where bar.frame != row { bar.frame = row }
    }
}
