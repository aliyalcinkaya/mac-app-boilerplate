import AppKit
import ShellCore
import ShellSidebar
import SwiftUI

/// What one window's frame remembers beyond its `WindowModel`.
@Observable final class WindowFrame {
    static let minimum = CGSize(width: 760, height: 480)
    static let standard = CGSize(width: 1200, height: 780)
    static let chatWidths = 300.0...520.0
    static let standardChatWidth = 340.0
    /// Below this, beside a sidebar of the standard width, the sidebar gives its labels up for the page.
    static let roomyPage = 600.0
    /// What a sidebar wider than the standard leaves to the page.
    static let smallestPage = 420.0

    let sidebar: SidebarState
    /// How wide the sidebar may be in this window.
    private(set) var sidebarWidths = ShellSettings.sidebarWidths
    /// The person's width, as far as there is room. The saved one comes back with a wider window.
    var sidebarWidth: Double {
        get { ResizeHandle.clamp(settings.sidebarWidth, to: sidebarWidths) }
        set { settings.sidebarWidth = newValue }
    }
    var chatWidth: Double { didSet { try? store.setValue(chatWidth, forKey: "chat.width") } }
    /// Set by the page on screen, through `exportCommand`.
    @ObservationIgnored var export: PageExport?
    @ObservationIgnored private let store: any KeyValueStore
    @ObservationIgnored private let settings: ShellSettings

    init(app: AppModel) {
        let settings = app.settings
        self.settings = settings
        store = app.services.store
        sidebar = SidebarState(saved: { settings.sidebarCompact }, save: { settings.sidebarCompact = $0 })
        chatWidth = ((try? app.services.store.value(Double.self, forKey: "chat.width")) ?? nil) ?? Self.standardChatWidth
    }

    /// `chat` is the pane's width, or 0 when it is closed. The person's own sidebar width does not count, or a wide sidebar would close itself.
    static func isNarrow(window: Double, chat: Double) -> Bool { window - ShellSettings.defaultSidebarWidth - chat < roomyPage }

    static func sidebarWidths(window: Double, chat: Double) -> ClosedRange<Double> {
        let all = ShellSettings.sidebarWidths
        return all.lowerBound...max(all.lowerBound, min(all.upperBound, window - chat - smallestPage))
    }

    func makeRoom(window: Double, chat: Double) {
        sidebar.setNarrow(Self.isNarrow(window: window, chat: chat))
        let widths = Self.sidebarWidths(window: window, chat: chat)
        if widths != sidebarWidths { sidebarWidths = widths }
    }

    /// For the View menu's Widen Sidebar and Narrow Sidebar.
    func moveSidebarEdge(by amount: Double) {
        switch SidebarEdge.moved(by: amount, from: sidebarWidth, compact: sidebar.compact, in: sidebarWidths) {
        case .icons: sidebar.setCompact(true)
        case .open(let width): sidebar.setCompact(false); if width != sidebarWidth { sidebarWidth = width }
        }
    }

    /// The chat pane never takes the page's last 320 points.
    static func chatWidth(wanted: Double, window: Double, sidebar: Double) -> Double {
        max(chatWidths.lowerBound, min(wanted, window - sidebar - 320))
    }
}

public extension View {
    /// Turns on File › Export Page… while this page is on screen. Nil when there is nothing to export yet.
    func exportCommand(_ action: (() -> Void)?) -> some View { modifier(ExportCommand(action: action)) }
}

final class PageExport { var action: (() -> Void)? }

private struct ExportCommand: ViewModifier {
    let action: (() -> Void)?
    @Environment(WindowModel.self) private var window
    @State private var export = PageExport()
    private var frame: WindowFrame? { (window.window?.windowController as? ShellWindowController)?.frame }

    func body(content: Content) -> some View {
        // On every redraw, so it exports what the page shows now.
        export.action = action
        return content
            .onAppear { frame?.export = export }
            // The next page may have appeared first.
            .onDisappear { if frame?.export === export { frame?.export = nil } }
    }
}

/// The windows and tabs to reopen, back to front.
struct SavedWindows: Codable, Equatable {
    static let key = "windows"
    struct Tab: Codable, Equatable { var route: Route; var threadID: String? }
    struct Window: Codable, Equatable { var frame: CGRect; var tabs: [Tab]; var selected: Int }
    var windows: [Window]

    /// Leaves out pages this version no longer has.
    func keeping(_ canOpen: (Route) -> Bool) -> SavedWindows {
        SavedWindows(windows: windows.compactMap { window in
            let kept = window.tabs.enumerated().filter { canOpen($0.element.route) }
            guard !kept.isEmpty else { return nil }
            return Window(frame: window.frame, tabs: kept.map(\.element), selected: kept.firstIndex { $0.offset == window.selected } ?? 0)
        })
    }

    /// The frame, if enough of its header is on a screen to grab it.
    static func reachable(_ frame: CGRect, on screens: [CGRect]) -> CGRect? {
        let header = CGRect(x: frame.minX, y: frame.maxY - 40, width: frame.width, height: 40)
        return screens.contains { let part = $0.intersection(header); return part.width >= 120 && part.height >= 20 } ? frame : nil
    }
}

/// One tab. macOS shows windows with the same tabbing identifier as native tabs.
final class ShellWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    let app: AppModel
    let model: WindowModel
    let frame: WindowFrame
    /// The size to come back to; a full-screen window keeps the one it had before.
    private(set) var restingFrame: CGRect
    private weak var shell: ShellAppDelegate?
    private var watcher: Task<Void, Never>?

    init(app: AppModel, route: Route, threadID: String? = nil, frame saved: CGRect? = nil, owner: ShellAppDelegate) {
        self.app = app
        shell = owner
        model = WindowModel(route: route, threadID: threadID)
        frame = WindowFrame(app: app)
        let window = ShellTabWindow(contentRect: CGRect(origin: .zero, size: WindowFrame.standard),
                                    styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        restingFrame = window.frame
        super.init(window: window)
        SidebarStyle.configure(window)
        window.isReleasedWhenClosed = false
        // Windows come back from the record store, not from AppKit's own saved state.
        window.isRestorable = false
        window.tabbingIdentifier = app.identity.bundleID
        window.tabbingMode = .preferred
        window.delegate = self
        model.window = window
        let content = NSHostingController(rootView: ShellRootView(frame: frame).environment(app).environment(model))
        content.sizingOptions = []
        content.sceneBridgingOptions = [.toolbars]
        window.contentViewController = content
        window.addButtons(NSHostingView(rootView: WindowButtons().environment(app).environment(model)))
        window.contentMinSize = WindowFrame.minimum
        if let saved { window.setFrame(saved, display: false) } else { window.setContentSize(WindowFrame.standard); window.center() }
        restingFrame = window.frame
        updateTitle()
        watcher = Task { [weak self, model] in
            var page = route.page
            for await _ in Observations({ [model] in SavedWindows.Tab(route: model.route, threadID: model.threadID) }) {
                guard let self else { return }
                if page != model.route.page { page = model.route.page; app.trackPage(model.route) }
                updateTitle()
                shell?.windowsChanged()
            }
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("ShellWindowController is made in code") }

    private func updateTitle() { window?.title = app.pageTitle(model.route) }

    /// The + button in the tab bar.
    @objc override func newWindowForTab(_ sender: Any?) { shell?.openTab(Route(app.homePage), beside: self) }

    /// Command-F, when nothing with the focus can search: the page's search field, or else the search box.
    @objc override func performTextFinderAction(_ sender: Any?) {
        guard app.settings.firstRunDone else { return }
        if let search = window?.toolbar?.items.lazy.compactMap({ $0 as? NSSearchToolbarItem }).first { search.beginSearchInteraction() } else { model.paletteOpen = true }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        item.action != #selector(performTextFinderAction(_:))
            || (app.settings.firstRunDone && item.tag == NSTextFinder.Action.showFindInterface.rawValue)
    }

    private func moved() {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        restingFrame = window.frame
        shell?.windowsChanged()
    }
    func windowDidMove(_ notification: Notification) { moved() }
    func windowDidResize(_ notification: Notification) { moved() }
    func windowDidBecomeMain(_ notification: Notification) { shell?.windowsChanged() }

    func windowWillClose(_ notification: Notification) {
        watcher?.cancel()
        // Ends an Undo that is still on offer.
        model.toast = nil
        shell?.closed(self)
    }
}
