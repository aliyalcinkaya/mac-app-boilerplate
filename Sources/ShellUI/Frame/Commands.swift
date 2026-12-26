import AppKit
import ShellCore
import SwiftUI

/// Ids of the commands every app gets. They are stored with the person's shortcuts, so they never change.
public enum ShellCommandID {
    public static let palette = "palette", sidebar = "sidebar", chat = "chat", settings = "settings"
    public static let newTab = "newtab", closeTab = "closetab", back = "back", forward = "forward"
    public static let capture = "capture", checkForUpdates = "updates", feedback = "feedback", about = "about"
    public static let help = "help", shortcuts = "shortcuts", releaseNotes = "release-notes", export = "export"
    public static let acknowledgments = "acknowledgments"
    public static let widenSidebar = "sidebar-wider", narrowSidebar = "sidebar-narrower", approvals = "approvals"
    public static func page(_ id: String) -> String { "page.\(id)" }

    /// These work during setup and while a sheet is open.
    static let always: Set<String> = [about, help, closeTab]
}

/// Pages the frame knows by name.
enum ShellPageID { static let settings = "settings", chat = "chat" }

public extension AppModel {
    /// Every command: the shell's, one per page, and the app's own. An app command with a shell id replaces the shell's.
    var commands: [ShellCommand] {
        let own = Set(configuration.commands.map(\.id))
        return (builtInCommands + pageCommands).filter { !own.contains($0.id) } + configuration.commands
    }

    /// The shortcuts in force, without clashes. See `ShortcutMap`.
    var activeShortcuts: [String: KeyShortcut] { ShortcutMap.resolve(commands, custom: settings.shortcuts) }
}

extension AppModel {
    var homePage: String { configuration.pages.first?.id ?? "home" }

    func canOpen(_ route: Route) -> Bool { route.page == ShellPageID.settings || page(route.page) != nil }

    func pageTitle(_ route: Route) -> String {
        if let page = page(route.page) { return String(localized: page.title) }
        return route.page == ShellPageID.settings ? String(localized: "Settings") : identity.name
    }

    func canRun(_ command: ShellCommand, in window: WindowModel?) -> Bool {
        // A global command such as Quick Capture works without a window, so the sheet that asks for a key does not stop it.
        let blocked = !settings.firstRunDone || (command.isGlobal ? !licence.allowsUse : window?.window?.attachedSheet != nil)
        return (!blocked || ShellCommandID.always.contains(command.id)) && command.isEnabled(self, window)
    }

    private var pageCommands: [ShellCommand] {
        configuration.pages.map { page in
            ShellCommand(ShellCommandID.page(page.id), title: "Go to \(String(localized: page.title))", symbol: page.symbol, menu: nil) { app, _ in
                app.openRoute?(Route(page.id), false)
            }
        }
    }

    private var builtInCommands: [ShellCommand] {
        typealias ID = ShellCommandID
        /// Runs in the front window, or opens one first.
        func inWindow(_ action: @escaping @MainActor (AppModel, WindowModel) -> Void) -> @MainActor (AppModel, WindowModel?) -> Void {
            { app, window in if let window = window ?? ShellAppDelegate.current?.openWindow() { action(app, window) } }
        }
        func frame(_ window: WindowModel?) -> WindowFrame? { (window?.window?.windowController as? ShellWindowController)?.frame }

        var all = [
            ShellCommand(ID.about, title: "About \(identity.name)", symbol: "info.circle", menu: .app) { app, _ in AboutPanel.show(app) },
            ShellCommand(ID.settings, title: "Settings…", symbol: "gearshape", menu: .app, shortcut: KeyShortcut(",")) { app, _ in
                app.openRoute?(Route(ShellPageID.settings), false)
            },
            ShellCommand(ID.newTab, title: "New Tab", symbol: "plus.square.on.square", menu: .file, shortcut: KeyShortcut("t")) { app, _ in
                app.openRoute?(Route(app.homePage), true)
            },
            // Closes whatever is in front, also the About window.
            ShellCommand(ID.closeTab, title: "Close Tab", symbol: "xmark.square", menu: .file, shortcut: KeyShortcut("w"),
                         isEnabled: { _, _ in NSApplication.shared.keyWindow != nil }) { _, _ in NSApplication.shared.keyWindow?.performClose(nil) },
            ShellCommand(ID.export, title: "Export Page…", symbol: "square.and.arrow.up", menu: .file,
                         isEnabled: { _, window in frame(window)?.export?.action != nil }) { _, window in frame(window)?.export?.action?() },
            ShellCommand(ID.back, title: "Back", symbol: "chevron.left", menu: .view, shortcut: KeyShortcut("["),
                         isEnabled: { _, window in window?.backStack.isEmpty == false }) { _, window in window?.back() },
            ShellCommand(ID.forward, title: "Forward", symbol: "chevron.right", menu: .view, shortcut: KeyShortcut("]"),
                         isEnabled: { _, window in window?.forwardStack.isEmpty == false }) { _, window in window?.forward() },
            ShellCommand(ID.sidebar, title: "Toggle Sidebar", symbol: "sidebar.left", menu: .view, shortcut: KeyShortcut("s", control: true),
                         isEnabled: { _, window in window != nil }) { _, window in frame(window)?.sidebar.toggle() },
            ShellCommand(ID.widenSidebar, title: "Widen Sidebar", symbol: "arrow.right.to.line", menu: .view,
                         isEnabled: { _, window in frame(window).map { $0.sidebar.compact || $0.sidebarWidth < $0.sidebarWidths.upperBound } == true }) { _, window in
                frame(window)?.moveSidebarEdge(by: 20)
            },
            ShellCommand(ID.narrowSidebar, title: "Narrow Sidebar", symbol: "arrow.left.to.line", menu: .view,
                         isEnabled: { _, window in frame(window)?.sidebar.compact == false }) { _, window in frame(window)?.moveSidebarEdge(by: -20) },
            ShellCommand(ID.approvals, title: "Show Changes Waiting for You", symbol: "hand.raised", menu: nil,
                         isEnabled: { app, _ in !app.pendingApprovals.isEmpty }, run: inWindow { app, window in app.showApprovals(in: window) }),
            ShellCommand(ID.chat, title: "Toggle Chat", symbol: "sparkle", menu: .view, shortcut: KeyShortcut("j"),
                         isEnabled: { _, window in window != nil && window?.route.page != ShellPageID.chat }) { app, _ in
                app.settings.chatVisible.toggle()
            },
            ShellCommand(ID.palette, title: "Command Palette…", symbol: "magnifyingglass", menu: .view, shortcut: KeyShortcut("k"),
                         run: inWindow { _, window in window.paletteOpen.toggle() }),
        ]
        if !hasChat { all.removeAll { $0.id == ID.chat } }
        if services.updates != nil {
            // The Updates section shows the progress and the answer.
            all.append(ShellCommand(ID.checkForUpdates, title: "Check for Updates…", symbol: "arrow.clockwise", menu: .app) { app, _ in
                app.openRoute?(Route(ShellPageID.settings, item: "updates"), false)
                app.services.updates?.check()
            })
        }
        if configuration.capture != nil {
            all.append(ShellCommand(ID.capture, title: "Quick Capture", symbol: "square.and.pencil", menu: .file,
                                    shortcut: KeyShortcut("space", command: false, option: true, control: true), isGlobal: true) { _, _ in
                ShellAppDelegate.current?.showQuickCapture()
            })
        }
        if let url = identity.helpURL {
            all.append(ShellCommand(ID.help, title: "\(identity.name) Help", symbol: "questionmark.circle", menu: .help) { _, _ in
                NSWorkspace.shared.open(url)
            })
        }
        all.append(ShellCommand(ID.shortcuts, title: "Keyboard Shortcuts", symbol: "keyboard", menu: .help) { app, _ in
            app.openRoute?(Route(ShellPageID.settings, item: "shortcuts"), false)
        })
        all.append(ShellCommand(ID.feedback, title: "Send Feedback…", symbol: "envelope", menu: .help,
                                run: inWindow { _, window in window.sheet = .feedback }))
        if !configuration.whatsNew.isEmpty {
            all.append(ShellCommand(ID.releaseNotes, title: "Release Notes", symbol: "doc.text", menu: .help,
                                    run: inWindow { _, window in window.sheet = .whatsNew }))
        }
        // scripts/build-app puts them there; a build without them has nothing to open.
        if let folder = Self.licenceTexts(in: .main) {
            all.append(ShellCommand(ID.acknowledgments, title: "Acknowledgments", symbol: "text.book.closed", menu: .help) { _, _ in NSWorkspace.shared.open(folder) })
        }
        return all
    }

    /// The licences of the software this app is made with, one text file each.
    static func licenceTexts(in bundle: Bundle) -> URL? { bundle.url(forResource: "licences", withExtension: nil) }
}

/// Decides who gets a key when two commands want it: the standard menu first, then the person's own choices,
/// then the defaults, each in list order. The loser has no shortcut until one of them changes.
public enum ShortcutMap {
    /// Keys of the standard menu items. Commands can't take them.
    public static let reserved: Set<KeyShortcut> = Set(StandardItem.all.compactMap(\.shortcut))

    public static func resolve(_ commands: [ShellCommand], custom: [String: KeyShortcut?]) -> [String: KeyShortcut] {
        var taken = reserved, result: [String: KeyShortcut] = [:]
        func claim(_ id: String, _ shortcut: KeyShortcut?) {
            if let shortcut, taken.insert(shortcut).inserted { result[id] = shortcut }
        }
        for command in commands { if let own = custom[command.id] { claim(command.id, own) } }
        for command in commands where custom[command.id] == nil { claim(command.id, command.shortcut) }
        return result
    }
}

/// How well a title answers what was typed. Every word has to be there; lower is better.
enum SearchMatch {
    static func rank(_ title: String, _ query: String) -> Int? {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard words.allSatisfy({ title.localizedStandardContains($0) }) else { return nil }
        guard let first = words.first else { return 0 }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        if title.range(of: first, options: options.union(.anchored)) != nil { return 0 }
        return title.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .contains { $0.range(of: first, options: options.union(.anchored)) != nil } ? 1 : 2
    }

    static func filter<T>(_ items: [T], _ query: String, title: (T) -> String) -> [T] {
        items.enumerated().compactMap { i, item in rank(title(item), query).map { (item, $0, i) } }
            .sorted { ($0.1, $0.2) < ($1.1, $1.2) }.map(\.0)
    }
}
