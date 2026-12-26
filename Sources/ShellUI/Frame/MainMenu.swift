import AppKit
import ShellCore

/// The menu items macOS itself answers. Their keys are fixed.
struct StandardItem {
    var title: String
    var action: Selector
    var shortcut: KeyShortcut?
    var tag = 0

    static let all = appItems + undo + editing + find + format + viewItems + windowItems

    static let appItems = [
        StandardItem(title: String(localized: "Hide Others"), action: #selector(NSApplication.hideOtherApplications(_:)), shortcut: KeyShortcut("h", option: true)),
        StandardItem(title: String(localized: "Show All"), action: #selector(NSApplication.unhideAllApplications(_:))),
        hide(""), quit(""),
    ]
    static func hide(_ name: String) -> StandardItem {
        StandardItem(title: String(localized: "Hide \(name)"), action: #selector(NSApplication.hide(_:)), shortcut: KeyShortcut("h"))
    }
    static func quit(_ name: String) -> StandardItem {
        StandardItem(title: String(localized: "Quit \(name)"), action: #selector(NSApplication.terminate(_:)), shortcut: KeyShortcut("q"))
    }
    // The window answers these with the undo manager in use, and adds the change's name to the title.
    static let undo = [
        StandardItem(title: String(localized: "Undo"), action: Selector(("undo:")), shortcut: KeyShortcut("z")),
        StandardItem(title: String(localized: "Redo"), action: Selector(("redo:")), shortcut: KeyShortcut("z", shift: true)),
    ]
    static let editing = [
        StandardItem(title: String(localized: "Cut"), action: #selector(NSText.cut(_:)), shortcut: KeyShortcut("x")),
        StandardItem(title: String(localized: "Copy"), action: #selector(NSText.copy(_:)), shortcut: KeyShortcut("c")),
        StandardItem(title: String(localized: "Paste"), action: #selector(NSText.paste(_:)), shortcut: KeyShortcut("v")),
        StandardItem(title: String(localized: "Paste and Match Style"), action: #selector(NSTextView.pasteAsPlainText(_:)), shortcut: KeyShortcut("v", option: true, shift: true)),
        StandardItem(title: String(localized: "Delete"), action: #selector(NSText.delete(_:))),
        StandardItem(title: String(localized: "Select All"), action: #selector(NSText.selectAll(_:)), shortcut: KeyShortcut("a")),
    ]
    static let find = [
        StandardItem(title: String(localized: "Find…"), action: #selector(NSResponder.performTextFinderAction(_:)), shortcut: KeyShortcut("f"), tag: NSTextFinder.Action.showFindInterface.rawValue),
        StandardItem(title: String(localized: "Find Next"), action: #selector(NSResponder.performTextFinderAction(_:)), shortcut: KeyShortcut("g"), tag: NSTextFinder.Action.nextMatch.rawValue),
        StandardItem(title: String(localized: "Find Previous"), action: #selector(NSResponder.performTextFinderAction(_:)), shortcut: KeyShortcut("g", shift: true), tag: NSTextFinder.Action.previousMatch.rawValue),
        StandardItem(title: String(localized: "Use Selection for Find"), action: #selector(NSResponder.performTextFinderAction(_:)), shortcut: KeyShortcut("e"), tag: NSTextFinder.Action.setSearchString.rawValue),
    ]
    // The notes editor answers these; without one in focus they are off.
    static let format = [
        StandardItem(title: String(localized: "Bold"), action: Selector(("toggleBoldface:")), shortcut: KeyShortcut("b")),
        StandardItem(title: String(localized: "Italic"), action: Selector(("toggleItalics:")), shortcut: KeyShortcut("i")),
        StandardItem(title: String(localized: "Underline"), action: #selector(NSText.underline(_:)), shortcut: KeyShortcut("u")),
    ]
    static let viewItems = [
        StandardItem(title: String(localized: "Show Tab Bar"), action: #selector(NSWindow.toggleTabBar(_:))),
        StandardItem(title: String(localized: "Show All Tabs"), action: #selector(NSWindow.toggleTabOverview(_:))),
        StandardItem(title: String(localized: "Enter Full Screen"), action: #selector(NSWindow.toggleFullScreen(_:)), shortcut: KeyShortcut("f", control: true)),
    ]
    static let windowItems = [
        StandardItem(title: String(localized: "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), shortcut: KeyShortcut("m")),
        StandardItem(title: String(localized: "Zoom"), action: #selector(NSWindow.performZoom(_:))),
        StandardItem(title: String(localized: "Show Previous Tab"), action: #selector(NSWindow.selectPreviousTab(_:)), shortcut: KeyShortcut("tab", command: false, control: true, shift: true)),
        StandardItem(title: String(localized: "Show Next Tab"), action: #selector(NSWindow.selectNextTab(_:)), shortcut: KeyShortcut("tab", command: false, control: true)),
        StandardItem(title: String(localized: "Move Tab to New Window"), action: #selector(NSWindow.moveTabToNewWindow(_:))),
        StandardItem(title: String(localized: "Merge All Windows"), action: #selector(NSWindow.mergeAllWindows(_:))),
        StandardItem(title: String(localized: "Bring All to Front"), action: #selector(NSApplication.arrangeInFront(_:))),
    ]

    var menuItem: NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.tag = tag
        item.set(shortcut)
        return item
    }
}

/// The menu bar, built once from the commands. Shortcuts change in place.
final class MainMenu: NSObject, NSMenuItemValidation {
    let menu = NSMenu()
    let windowsMenu = NSMenu(title: String(localized: "Window"))
    let helpMenu = NSMenu(title: String(localized: "Help"))
    let servicesMenu = NSMenu(title: String(localized: "Services"))
    private let app: AppModel
    private let commands: [String: ShellCommand]
    private var items: [String: NSMenuItem] = [:]
    private let frontWindow: () -> WindowModel?

    init(app: AppModel, frontWindow: @escaping () -> WindowModel?) {
        self.app = app
        self.frontWindow = frontWindow
        let all = app.commands
        commands = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        super.init()
        typealias ID = ShellCommandID
        let shell = Set([ID.about, ID.settings, ID.checkForUpdates, ID.newTab, ID.closeTab, ID.capture, ID.export, ID.back, ID.forward, ID.sidebar,
                         ID.widenSidebar, ID.narrowSidebar, ID.chat, ID.palette, ID.help, ID.shortcuts, ID.feedback, ID.releaseNotes, ID.acknowledgments])
        /// The app's own commands for a menu.
        func own(_ menu: ShellMenu) -> [NSMenuItem] { all.filter { $0.menu == menu && !shell.contains($0.id) }.map(item) }
        func named(_ ids: String...) -> [NSMenuItem] { ids.compactMap { commands[$0] }.filter { $0.menu != nil }.map(item) }
        func standard(_ list: [StandardItem]) -> [NSMenuItem] { list.map(\.menuItem) }

        let services = NSMenuItem(title: servicesMenu.title, action: nil, keyEquivalent: "")
        services.submenu = servicesMenu
        add(NSMenu(title: app.identity.name), [
            named(ID.about), named(ID.settings, ID.checkForUpdates) + own(.app), [services],
            standard([.hide(app.identity.name)] + StandardItem.appItems.prefix(2)), standard([.quit(app.identity.name)]),
        ])
        add(NSMenu(title: String(localized: "File")), [named(ID.newTab, ID.capture) + own(.file), named(ID.closeTab), named(ID.export)])
        func submenu(_ title: String, _ list: [NSMenuItem]) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = NSMenu(title: title)
            list.forEach { item.submenu?.addItem($0) }
            return item
        }
        add(NSMenu(title: String(localized: "Edit")), [standard(StandardItem.undo), standard(StandardItem.editing),
            [submenu(String(localized: "Find"), standard(StandardItem.find)), submenu(String(localized: "Format"), standard(StandardItem.format))],
            // macOS names them, and turns them on for the text in focus.
            NSMenuItem.writingToolsItems, own(.edit)])
        // Commands without a menu still need a place for their shortcut to work from.
        let hidden = all.filter { $0.menu == nil }.map(item)
        for item in hidden { item.isHidden = true; item.allowsKeyEquivalentWhenHidden = true }
        add(NSMenu(title: String(localized: "View")), [
            named(ID.sidebar, ID.widenSidebar, ID.narrowSidebar, ID.chat) + own(.view), named(ID.back, ID.forward), named(ID.palette) + hidden, standard(StandardItem.viewItems),
        ])
        add(windowsMenu, [standard(Array(StandardItem.windowItems.prefix(2))), standard(Array(StandardItem.windowItems[2..<6])),
                          own(.window), standard(StandardItem.windowItems.suffix(1))])
        add(helpMenu, [named(ID.help, ID.shortcuts) + own(.help), named(ID.feedback, ID.releaseNotes, ID.acknowledgments)])
        applyShortcuts()
    }

    func applyShortcuts() {
        let active = app.activeShortcuts
        for (id, item) in items { item.set(active[id]) }
    }

    private func item(_ command: ShellCommand) -> NSMenuItem {
        let item = NSMenuItem(title: String(localized: command.title), action: #selector(run(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = command.id
        items[command.id] = item
        return item
    }

    private func add(_ submenu: NSMenu, _ groups: [[NSMenuItem]]) {
        for group in groups where !group.isEmpty {
            if submenu.numberOfItems > 0 { submenu.addItem(.separator()) }
            group.forEach(submenu.addItem)
        }
        let item = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
        item.submenu = submenu
        menu.addItem(item)
    }

    private func command(_ item: NSMenuItem) -> ShellCommand? { (item.representedObject as? String).flatMap { commands[$0] } }

    @objc private func run(_ item: NSMenuItem) { if let command = command(item) { app.run(command, in: frontWindow()) } }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let command = command(item) else { return false }
        let window = frontWindow()
        item.state = command.isOn?(app, window) == true ? .on : .off
        return app.canRun(command, in: window)
    }
}

extension NSMenuItem {
    func set(_ shortcut: KeyShortcut?) {
        keyEquivalent = shortcut?.menuKey ?? ""
        keyEquivalentModifierMask = shortcut?.modifiers ?? []
    }
}

extension KeyShortcut {
    var menuKey: String {
        func function(_ code: Int) -> String { String(UnicodeScalar(UInt16(code))!) }
        return switch key {
        case "space": " "
        case "return": "\r"
        case "delete": "\u{8}"
        case "escape": "\u{1b}"
        case "tab": "\t"
        case "up": function(NSUpArrowFunctionKey)
        case "down": function(NSDownArrowFunctionKey)
        case "left": function(NSLeftArrowFunctionKey)
        case "right": function(NSRightArrowFunctionKey)
        default: key
        }
    }

    var modifiers: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if command { flags.insert(.command) }
        if option { flags.insert(.option) }
        if control { flags.insert(.control) }
        if shift { flags.insert(.shift) }
        return flags
    }
}
