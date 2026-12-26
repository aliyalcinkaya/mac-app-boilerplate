import AppKit
import CoreSpotlight
import ShellCore
import SwiftUI

/// The app's life: windows, menus, links, shortcuts and quitting. In `main.swift`:
///
///     let delegate = ShellAppDelegate(model)
///     NSApplication.shared.delegate = delegate
///     NSApplication.shared.run()
public final class ShellAppDelegate: NSObject, NSApplicationDelegate {
    private(set) static weak var current: ShellAppDelegate?

    let app: AppModel
    private(set) var controllers: [ShellWindowController] = []
    private var menu: MainMenu?
    private var menuBarIcon: MenuBarIcon?
    private var capture: QuickCapturePanel?
    private var watchers: [Task<Void, Never>] = []
    private var pendingSave: Task<Void, Never>?
    private var waitingLinks: [URL] = []
    private var isReady = false
    private let quitting = QuitSequence()
    private var globalShortcuts: [String: KeyShortcut] = [:]
    /// Held while the app runs, so the MCP helper knows it is open.
    private var presence: AppPresence?

    /// Pass the `presence` that the app claimed before it opened its store; a second claim would find it taken.
    public init(_ app: AppModel, presence: AppPresence? = nil) {
        self.app = app; self.presence = presence
        super.init()
        Self.current = self
    }

    // MARK: Launch

    public func applicationWillFinishLaunching(_ notification: Notification) {
        // Also when it runs from the terminal, outside a bundle.
        NSApp.setActivationPolicy(.regular)
        let menu = MainMenu(app: app) { [weak self] in self?.front?.model }
        self.menu = menu
        NSApp.mainMenu = menu.menu
        NSApp.servicesMenu = menu.servicesMenu
        NSApp.windowsMenu = menu.windowsMenu
        NSApp.helpMenu = menu.helpMenu
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        presence = presence ?? AppPresence(paths: app.paths)
        app.openRoute = { [weak self] route, inNewTab in self?.open(route, inNewTab: inNewTab) }
        app.start()
        watch({ [app] in app.settings.theme }) { theme in
            NSApp.appearance = switch theme { case .system: nil; case .light: NSAppearance(named: .aqua); case .dark: NSAppearance(named: .darkAqua) }
        }
        openWindow()
        watch({ [app] in app.settings.shortcuts }) { [weak self] _ in self?.menu?.applyShortcuts(); self?.registerGlobalShortcuts() }
        watch({ [app] in app.settings.firstRunDone }) { [weak self] _ in self?.registerGlobalShortcuts() }
        watch({ [app] in app.settings.menuBarIcon }) { [weak self] shown in
            guard let self else { return }
            menuBarIcon = shown ? MenuBarIcon(app: app) { [weak self] in self?.open(nil, inNewTab: false) } : nil
        }
        isReady = true
        application(NSApp, open: waitingLinks)
        waitingLinks = []
        NSApp.activate()
    }

    /// Runs `change` now and after every change of `value`.
    private func watch<T: Sendable & Equatable>(_ value: @escaping @MainActor @Sendable () -> T, _ change: @escaping @MainActor (T) -> Void) {
        var last = value()
        change(last)
        watchers.append(Task { for await now in Observations(value) where now != last { last = now; change(now) } })
    }

    private func registerGlobalShortcuts() {
        guard app.settings.firstRunDone else { return }
        let active = app.activeShortcuts
        for command in app.commands where command.isGlobal && globalShortcuts[command.id] != active[command.id] {
            globalShortcuts[command.id] = active[command.id]
            do {
                try app.services.hotkeys.register(active[command.id], id: command.id) { [weak self] in
                    guard let self, app.canRun(command, in: front?.model) else { return }
                    app.run(command, in: front?.model)
                }
            } catch {
                // The keys stay in the menu, so the command still works inside the app. The old ones stop everywhere.
                try? app.services.hotkeys.register(nil, id: command.id) {}
                front?.model.toast = Toast(String(localized: "\(ShellError.wrap(error).message) “\(String(localized: command.title))” works only inside \(app.identity.name) for now."),
                                           actionTitle: "Open Settings") { [app] in app.openRoute?(Route(ShellPageID.settings, item: "shortcuts"), false) }
            }
        }
    }

    // MARK: Commands, by id

    /// The window in front, for a test channel or an app's own code.
    public var frontWindow: WindowModel? { front?.model }

    public func canRun(commandID: String) -> Bool {
        app.commands.first { $0.id == commandID }.map { app.canRun($0, in: front?.model) } ?? false
    }

    /// Runs a command as its menu item would. False when it is unknown or not available now.
    @discardableResult public func run(commandID: String) -> Bool {
        guard let command = app.commands.first(where: { $0.id == commandID }), app.canRun(command, in: front?.model) else { return false }
        app.run(command, in: front?.model)
        return true
    }

    // MARK: Windows and tabs

    /// The window in front, also while a panel or the About window has the keyboard.
    var front: ShellWindowController? {
        for window in [NSApp.keyWindow, NSApp.mainWindow] + NSApp.orderedWindows.map(Optional.some) {
            if let controller = window?.windowController as? ShellWindowController, controllers.contains(controller) { return controller }
        }
        return controllers.last
    }

    /// The front window, or the ones that were open last time, or a new one.
    @discardableResult func openWindow() -> WindowModel? {
        if let front { return front.model }
        show(restoreWindows())
        if let front { app.trackPage(front.model.route) }
        return front?.model
    }

    /// In this order, so the last one ends up in front.
    func show(_ windows: [NSWindow]) {
        for window in windows {
            // Otherwise macOS folds separate windows into tabs of the first one.
            window.tabbingMode = .disallowed
            window.makeKeyAndOrderFront(nil)
            window.tabbingMode = .preferred
        }
    }

    /// Builds the saved windows with their tabs, or one new window. Gives the selected tab of each, back to front.
    func restoreWindows() -> [NSWindow] {
        let saved = ((try? app.services.store.value(SavedWindows.self, forKey: SavedWindows.key)) ?? nil)?.keeping(app.canOpen)
        let screens = NSScreen.screens.map(\.visibleFrame)
        let selected = (saved?.windows ?? []).compactMap { window -> NSWindow? in
            let tabs = window.tabs.compactMap {
                make($0.route, threadID: $0.threadID, frame: SavedWindows.reachable(window.frame, on: screens)).window
            }
            for (last, next) in zip(tabs, tabs.dropFirst()) { last.addTabbedWindow(next, ordered: .above) }
            // Showing it also selects its tab.
            return tabs.indices.contains(window.selected) ? tabs[window.selected] : tabs.first
        }
        return selected.isEmpty ? [make(Route(app.homePage)).window].compactMap(\.self) : selected
    }

    @discardableResult private func make(_ route: Route, threadID: String? = nil, frame: CGRect? = nil) -> ShellWindowController {
        let controller = ShellWindowController(app: app, route: route, threadID: threadID, frame: frame, owner: self)
        controllers.append(controller)
        return controller
    }

    func openTab(_ route: Route, beside controller: ShellWindowController) {
        let next = make(route, frame: controller.window?.frame)
        guard let window = controller.window, let tab = next.window else { return }
        app.trackPage(route)
        window.addTabbedWindow(tab, ordered: .above)
        tab.makeKeyAndOrderFront(nil)
    }

    /// Shows a page, or with no route just the app.
    func open(_ route: Route?, inNewTab: Bool) {
        NSApp.activate()
        let wasClosed = controllers.isEmpty
        openWindow()
        guard let front else { return }
        if let route, app.canOpen(route) {
            // A new tab for a closed app is simply its window.
            if inNewTab, !wasClosed, app.settings.firstRunDone { openTab(route, beside: front); return }
            front.model.go(route)
        }
        front.window?.makeKeyAndOrderFront(nil)
    }

    func closed(_ controller: ShellWindowController) {
        controllers.removeAll { $0 === controller }
        windowsChanged()
    }

    /// Saves soon, once, however many windows moved.
    func windowsChanged() {
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            guard (try? await Task.sleep(for: .milliseconds(500))) != nil else { return }
            self?.saveWindows()
        }
    }

    func saveWindows() {
        // After the last window closes, keep what it showed: the Dock icon and the next launch bring it back.
        guard !controllers.isEmpty else { return }
        var windows: [(first: NSWindow, saved: SavedWindows.Window)] = []
        var done: Set<ObjectIdentifier> = []
        let order = NSApp.orderedWindows
        for controller in controllers {
            guard let window = controller.window, !done.contains(ObjectIdentifier(window)) else { continue }
            let group = window.tabGroup?.windows ?? [window]
            done.formUnion(group.map(ObjectIdentifier.init))
            let tabs = group.compactMap { $0.windowController as? ShellWindowController }
            let selected = window.tabGroup?.selectedWindow ?? window
            windows.append((selected, SavedWindows.Window(
                frame: (selected.windowController as? ShellWindowController ?? controller).restingFrame,
                tabs: tabs.map { .init(route: $0.model.route, threadID: $0.model.threadID) },
                selected: tabs.firstIndex { $0.window === selected } ?? 0)))
        }
        windows.sort { (order.firstIndex(of: $0.first) ?? .max) > (order.firstIndex(of: $1.first) ?? .max) }
        do { try app.services.store.setValue(SavedWindows(windows: windows.map(\.saved)), forKey: SavedWindows.key) }
        catch { ShellLog.logger("windows").error("Could not save the open windows: \(error.localizedDescription, privacy: .public)") }
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard controllers.isEmpty else { return true }
        openWindow()
        return false
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    public func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func showQuickCapture() {
        let panel = capture ?? QuickCapturePanel(app: app)
        capture = panel
        panel.toggle()
    }

    // MARK: Links and Spotlight

    public func application(_ application: NSApplication, open urls: [URL]) {
        // A link can arrive before the first window does.
        guard isReady else { waitingLinks += urls; return }
        for url in urls { open(url) }
    }

    @discardableResult func open(_ url: URL) -> Bool {
        guard let route = Route(url: url, scheme: app.identity.urlScheme) else { return false }
        if route.page == ShellCommandID.releaseNotes, app.page(route.page) == nil {
            open(nil, inNewTab: false)
            // A sheet that is open may hold what the person typed, and an app without notes has nothing to show.
            if let model = front?.model, model.sheet == nil, !app.configuration.whatsNew.isEmpty { model.sheet = .whatsNew }
        } else {
            open(route, inNewTab: false)
        }
        return true
    }

    public func application(_ application: NSApplication, continue userActivity: NSUserActivity,
                            restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void) -> Bool {
        // A record picked in Spotlight. The index stores each record's link as its id.
        guard userActivity.activityType == CSSearchableItemActionType,
              let link = userActivity.userInfo?[CSSearchableItemActivityIdentifier] as? String, let url = URL(string: link),
              Route(url: url, scheme: app.identity.urlScheme).map(app.canOpen) == true else { return false }
        self.application(application, open: [url])
        return true
    }

    // MARK: Quitting

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if !quitting.hasBegun {
            if app.vaultIsBusy {
                NSApp.activate()
                front?.model.toast = Toast(String(localized: "\(app.identity.name) is still working on your data. Quit again when it is done."))
                return .terminateCancel
            }
            saveWindows()
            guard app.jobs.running.isEmpty || confirmsStoppingJobs() else { return .terminateCancel }
            // Ends every Undo that is still on offer.
            for controller in controllers { controller.model.toast = nil }
        }
        return quitting.begin { [app] in await app.finishBeforeQuitting() }
    }

    private func confirmsStoppingJobs() -> Bool {
        let running = app.jobs.running
        let alert = NSAlert()
        alert.messageText = running.count == 1 ? String(localized: "1 job is still running")
            : String(localized: "\(running.count) jobs are still running")
        alert.informativeText = String(localized: "“\(running[0].title)” stops if you quit now.")
        alert.addButton(withTitle: String(localized: "Keep Running"))
        alert.addButton(withTitle: String(localized: "Quit Anyway")).hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }

    public func applicationWillTerminate(_ notification: Notification) {
        pendingSave?.cancel()
        watchers.forEach { $0.cancel() }
        app.stop()
    }
}

/// The system About window.
enum AboutPanel {
    static func show(_ app: AppModel) {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: options(app))
    }

    static func options(_ app: AppModel) -> [NSApplication.AboutPanelOptionKey: Any] {
        let credits = NSMutableAttributedString()
        if !app.configuration.whatsNew.isEmpty, let url = Route(ShellCommandID.releaseNotes).url(scheme: app.identity.urlScheme) {
            let center = NSMutableParagraphStyle()
            center.alignment = .center
            credits.append(NSAttributedString(string: String(localized: "Release Notes"), attributes: [
                .link: url, .paragraphStyle: center, .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            ]))
        }
        return [.applicationName: app.identity.name, .applicationVersion: app.identity.version, .version: app.identity.build, .credits: credits]
    }
}
