import AppKit
import ShellCore
import SwiftUI

/// The optional icon at the right of the menu bar.
final class MenuBarIcon: NSObject, NSMenuDelegate {
    private let app: AppModel
    private let show: () -> Void
    private let menu = NSMenu()
    private lazy var popover = NSPopover()
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

    init(app: AppModel, show: @escaping () -> Void) {
        self.app = app
        self.show = show
        super.init()
        // An app of your own puts its picture in Resources: MenuBarIcon.pdf, or MenuBarIcon.png and MenuBarIcon@2x.png.
        let image = NSImage(named: "MenuBarIcon") ?? NSImage(systemSymbolName: "sparkle", accessibilityDescription: nil)
        image?.isTemplate = true
        item.button?.image = image
        item.button?.setAccessibilityLabel(app.identity.name)
        menu.delegate = self
        item.button?.target = self
        item.button?.action = #selector(click)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
    }

    /// The app's rows open in a panel. A right click, or an app without rows, gets the menu.
    @objc private func click() {
        guard let button = item.button else { return }
        if popover.isShown { popover.performClose(nil); return }
        let event = NSApp.currentEvent
        let wantsMenu = event?.type == .rightMouseDown || event?.modifierFlags.contains(.control) == true
        guard !wantsMenu, app.settings.firstRunDone, !app.configuration.menuBarRows(app).isEmpty else {
            item.menu = menu
            button.performClick(nil)
            item.menu = nil
            return
        }
        popover.behavior = .transient
        popover.contentViewController = NSHostingController(rootView: MenuBarPanel(open: { [weak self] route in
            self?.popover.performClose(nil)
            if let route { self?.app.openRoute?(route, false) } else { self?.show() }
        }, run: { [weak self] id in
            self?.popover.performClose(nil)
            // Its sheet is in the main window, which may be minimised. The other commands bring their own window.
            if id == ShellCommandID.approvals { self?.showApprovals() } else { ShellAppDelegate.current?.run(commandID: id) }
        }).environment(app))
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        // Without this the keyboard and VoiceOver stay in the app in front.
        popover.contentViewController?.view.window?.makeKey()
    }

    isolated deinit { NSStatusBar.system.removeStatusItem(item) }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        Self.fill(menu, app: app, target: self)
    }

    static func fill(_ menu: NSMenu, app: AppModel, target: MenuBarIcon?) {
        let running = app.jobs.running.count
        menu.addItem(withTitle: running == 0 ? String(localized: "\(app.identity.name) is running")
            : running == 1 ? String(localized: "1 job running") : String(localized: "\(running) jobs running"), action: nil, keyEquivalent: "")
        if !app.pendingApprovals.isEmpty {
            let item = menu.addItem(withTitle: waiting(app.pendingApprovals.count), action: #selector(showApprovals), keyEquivalent: "")
            item.target = target
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Open \(app.identity.name)"), action: #selector(open), keyEquivalent: "").target = target
        let shortcuts = app.activeShortcuts
        for command in app.commands where [ShellCommandID.capture, ShellCommandID.settings].contains(command.id) && app.canRun(command, in: nil) {
            let item = menu.addItem(withTitle: String(localized: command.title), action: #selector(run(_:)), keyEquivalent: "")
            item.set(shortcuts[command.id])
            item.representedObject = command.id
            item.target = target
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: String(localized: "Quit \(app.identity.name)"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
    }

    static func waiting(_ count: Int) -> String {
        count == 1 ? String(localized: "1 change waits for you") : String(localized: "\(count) changes wait for you")
    }

    @objc private func open() { show() }
    @objc private func showApprovals() {
        show()
        ShellAppDelegate.current?.run(commandID: ShellCommandID.approvals)
    }
    @objc private func run(_ item: NSMenuItem) {
        if let id = item.representedObject as? String { ShellAppDelegate.current?.run(commandID: id) }
    }
}
