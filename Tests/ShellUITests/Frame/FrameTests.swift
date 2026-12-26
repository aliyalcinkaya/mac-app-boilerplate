import AppKit
import CoreSpotlight
import ShellCore
import ShellSidebar
import ShellTesting
import SwiftUI
import Testing
@testable import ShellUI

@MainActor @Suite(.serialized) struct FrameTests {
    init() { _ = NSApplication.shared }

    private func command(_ id: String, _ key: String?, menu: ShellMenu? = nil) -> ShellCommand {
        ShellCommand(id, title: "\(id)", symbol: "star", menu: menu, shortcut: key.map { KeyShortcut($0) }) { _, _ in }
    }

    // MARK: Shortcuts and commands

    @Test func shortcutClashesHaveOneWinner() {
        let commands = [command("a", "1"), command("b", "1"), command("c", "2"), command("d", "q")]
        #expect(ShortcutMap.resolve(commands, custom: [:]) == ["a": KeyShortcut("1"), "c": KeyShortcut("2")])
        // The person's choice beats a default, wherever it is in the list.
        #expect(ShortcutMap.resolve(commands, custom: ["c": KeyShortcut("1")]) == ["c": KeyShortcut("1")])
        // Cleared stays cleared, and frees the keys.
        #expect(ShortcutMap.resolve(commands, custom: ["a": KeyShortcut?.none]) == ["b": KeyShortcut("1"), "c": KeyShortcut("2")])
    }

    @Test func defaultShortcutsDoNotClash() {
        let app = frameApp()
        for command in app.commands { #expect(app.activeShortcuts[command.id] == command.shortcut, "\(command.id)") }
    }

    @Test func commandsFollowTheApp() {
        #expect(!frameApp(capture: false).commands.contains { $0.id == ShellCommandID.capture })
        #expect(!frameApp().commands.contains { $0.id == ShellCommandID.checkForUpdates })
        let app = frameApp(commands: [command(ShellCommandID.newTab, "n", menu: .file)])
        #expect(app.commands.filter { $0.id == ShellCommandID.newTab }.map(\.shortcut) == [KeyShortcut("n")])
        #expect(app.commands.filter { $0.id.hasPrefix("page.") }.map(\.id) == ["page.home", "page.projects", "page.notes"])
    }

    @Test func anAppWithoutAgentsHasNoChatPane() {
        for (app, hasChat) in [(frameApp(), false), (frameApp { $0.runtimes = [ChatTestRuntime()] }, true)] {
            #expect(app.hasChat == hasChat && app.commands.contains { $0.id == ShellCommandID.chat } == hasChat)
        }
    }

    @Test func setupBlocksCommands() throws {
        let app = frameApp(firstRunDone: false)
        let settings = try #require(app.commands.first { $0.id == ShellCommandID.settings })
        let about = try #require(app.commands.first { $0.id == ShellCommandID.about })
        #expect(!app.canRun(settings, in: nil) && app.canRun(about, in: nil))
        app.settings.firstRunDone = true
        #expect(app.canRun(settings, in: nil))
    }

    @Test func anEndedTrialStopsQuickCapture() throws {
        let licence = FakeLicence(), app = frameApp { $0.licence = licence }
        app.refreshLicence()
        let capture = try #require(app.commands.first { $0.id == ShellCommandID.capture }), settings = try #require(app.commands.first { $0.id == ShellCommandID.settings })
        #expect(app.canRun(capture, in: nil))
        try licence.deactivate()
        app.refreshLicence()
        #expect(!app.canRun(capture, in: nil) && app.canRun(settings, in: nil), "a sheet stops the others")
    }

    // MARK: Menu bar

    private func leaves(_ menu: NSMenu) -> [NSMenuItem] { menu.items.flatMap { $0.submenu.map(leaves) ?? [$0] } }

    @Test func menuBarIsInApplesOrderAndFollowsShortcuts() throws {
        let app = frameApp(commands: [command("hidden", "9"), command("export-all", "8", menu: .file)], whatsNew: "New")
        let menu = MainMenu(app: app) { nil }
        #expect(menu.menu.items.map(\.title) == ["Example", "File", "Edit", "View", "Window", "Help"])
        let all = leaves(menu.menu)
        for title in ["About Example", "Settings…", "Hide Example", "Quit Example", "New Tab", "Close Tab", "Undo", "Redo", "Cut", "Copy", "Paste",
                      "Select All", "Find…", "Enter Full Screen", "Minimize", "Zoom", "Send Feedback…", "Release Notes"] {
            #expect(all.count { $0.title == title } == 1, "\(title)")
        }
        let keys = all.filter { !$0.keyEquivalent.isEmpty }.map { "\($0.keyEquivalentModifierMask.rawValue) \($0.keyEquivalent)" }
        #expect(Set(keys).count == keys.count)
        // A command without a menu is out of sight, but its shortcut works.
        let hidden = try #require(all.first { $0.title == "hidden" })
        #expect(hidden.isHidden && hidden.allowsKeyEquivalentWhenHidden && hidden.keyEquivalent == "9")

        let settings = try #require(all.first { $0.title == "Settings…" })
        app.settings.shortcuts[ShellCommandID.settings] = KeyShortcut("p", shift: true)
        menu.applyShortcuts()
        #expect(settings.keyEquivalent == "p" && settings.keyEquivalentModifierMask == [.command, .shift])
        app.settings.shortcuts.updateValue(nil, forKey: ShellCommandID.settings)
        menu.applyShortcuts()
        #expect(settings.keyEquivalent.isEmpty)
    }

    @Test func editHasWritingTools() throws {
        let edit = try #require(MainMenu(app: frameApp()) { nil }.menu.items.first { $0.title == "Edit" }?.submenu)
        for item in NSMenuItem.writingToolsItems { #expect(edit.items.contains { $0.title == item.title }) }
    }

    /// The menu finds the notes editor by these names only.
    @Test func formatMenuReachesTheNotesEditor() throws {
        let items = leaves(MainMenu(app: frameApp()) { nil }.menu).filter { ["Bold", "Italic", "Underline"].contains($0.title) }
        #expect(items.map(\.keyEquivalent) == ["b", "i", "u"])
        let editor = try #require(NSClassFromString("ShellWeb.PanelWebView") as? NSObject.Type)
        for item in items { #expect(editor.instancesRespond(to: item.action!), "\(item.title)") }
    }

    // MARK: Palette

    @Test func searchPutsTheBestTitleFirst() {
        let titles = ["Import records", "Go to Reports", "Reports", "Éxport", "Data"]
        #expect(SearchMatch.filter(titles, "rep", title: \.self) == ["Reports", "Go to Reports"])
        #expect(SearchMatch.filter(titles, "reports go", title: \.self) == ["Go to Reports"])
        #expect(SearchMatch.filter(titles, "export", title: \.self) == ["Éxport"])
        #expect(SearchMatch.filter(titles, "", title: \.self) == titles)
    }

    @Test func paletteOpensPagesAndSettings() throws {
        let app = frameApp(), window = WindowModel()
        app.openRoute = { route, _ in window.go(route) }
        let page = try #require(CommandPalette.commandRows(app, window, query: "projects").first)
        #expect(page.title == "Go to Projects")
        page.run()
        #expect(window.route == Route("projects"))
        let section = try #require(CommandPalette.commandRows(app, window, query: "ai settings").first)
        section.run()
        #expect(window.route == Route("settings", item: "ai"))
    }

    /// Return would otherwise open a record that belongs to what was typed before.
    @Test func recordsOfOtherWordsAreNotShown() {
        let found = CommandPalette.Found(words: "spr", records: [SearchResult(id: "1", title: "Spring", subtitle: "", symbol: "folder", route: Route("projects"))])
        #expect(found.answer(to: "spr")?.count == 1)
        #expect(found.answer(to: "sprint") == nil, "still searching")
        #expect(found.answer(to: "")?.isEmpty == true)
    }

    // MARK: Quick capture

    @Test(arguments: [true, false]) func aNoteThatWasNotSavedStaysInTheBox(saves: Bool) async throws {
        var caught: [String] = []
        let host = NSHostingView(rootView: QuickCaptureView(save: { caught.append($0); return saves }, cancel: {}))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 480, height: 140), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        host.layoutSubtreeIfNeeded()
        func field(_ view: NSView) -> NSTextField? { (view as? NSTextField).flatMap { $0.isEditable ? $0 : nil } ?? view.subviews.lazy.compactMap(field).first }
        let input = try #require(field(host)), before = host.fittingSize.height
        window.makeFirstResponder(input)
        let editor = try #require(window.fieldEditor(false, for: input) as? NSTextView)
        editor.insertText("  Call Ada  ", replacementRange: editor.selectedRange())
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        #expect(await eventually { caught == ["Call Ada"] })
        try await Task.sleep(for: .milliseconds(100))
        #expect(input.stringValue.contains("Call Ada"))
        #expect((host.fittingSize.height > before) == !saves, "a line says that it was not saved")
    }

    // MARK: Sidebar and room

    @Test func narrowWindowKeepsTheSavedChoice() {
        var saved = false
        let state = SidebarState(saved: { saved }, save: { saved = $0 })
        state.setNarrow(true)
        #expect(state.compact)
        state.toggle()
        #expect(!state.compact && !saved)
        state.setNarrow(false)
        state.toggle()
        #expect(state.compact && saved)
        #expect(WindowFrame.isNarrow(window: 760, chat: 0) && !WindowFrame.isNarrow(window: 1200, chat: 340))
        #expect(ResizeHandle.clamp(500, to: ShellSettings.sidebarWidths) == 400)
        // A drag in a narrow window opens it there and nowhere else.
        saved = true
        state.setNarrow(true)
        state.setCompact(false)
        #expect(!state.compact && saved)
    }

    @Test func theEdgeClosesHoldsSnapsAndOpens() {
        func drag(_ position: Double, compact: Bool = false) -> SidebarEdge {
            .dragged(to: position, compact: compact, in: ShellSettings.sidebarWidths, standard: SidebarStyle.expanded)
        }
        #expect(drag(99) == .icons && drag(100) == .open(160) && drag(150) == .open(160))
        #expect(drag(110, compact: true) == .icons && drag(116, compact: true) == .open(160), "no flicker between closing and opening")
        #expect(drag(185) == .open(190) && drag(196) == .open(190) && drag(197) == .open(197) && drag(900) == .open(400))
        #expect(SidebarEdge.dragged(to: 190, compact: false, in: 160...160, standard: 190) == .open(160), "a small window has the last word")
    }

    @Test func aWideSidebarStaysOpenAndKeepsItsWidth() {
        let app = frameApp(), frame = WindowFrame(app: app)
        app.settings.sidebarWidth = 400
        frame.makeRoom(window: 1200, chat: 340)
        #expect(!frame.sidebar.compact && frame.sidebarWidth == 400)
        frame.makeRoom(window: 1130, chat: 340)
        #expect(!frame.sidebar.compact && frame.sidebarWidth == 370)
        frame.makeRoom(window: 760, chat: 340)
        #expect(frame.sidebar.compact && frame.sidebarWidth == 160 && app.settings.sidebarWidth == 400)
        frame.makeRoom(window: 1200, chat: 340)
        #expect(!frame.sidebar.compact && frame.sidebarWidth == 400)
    }

    @Test func theKeyboardMovesTheEdge() throws {
        let app = frameApp(), frame = WindowFrame(app: app)
        frame.makeRoom(window: 1200, chat: 0)
        frame.moveSidebarEdge(by: 20)
        #expect(app.settings.sidebarWidth == 210)
        for _ in 1...3 { frame.moveSidebarEdge(by: -20) }
        #expect(!frame.sidebar.compact && app.settings.sidebarWidth == 160)
        frame.moveSidebarEdge(by: -20)
        #expect(frame.sidebar.compact && app.settings.sidebarWidth == 160)
        frame.moveSidebarEdge(by: 20)
        #expect(!frame.sidebar.compact && app.settings.sidebarWidth == 160, "opens as wide as it was")
    }

    /// SwiftUI follows a drag only in a window that is open and has the keyboard. This one is clear and only says that it has it.
    private final class DragWindow: NSWindow { override var isKeyWindow: Bool { true }; override var canBecomeKey: Bool { false } }

    /// The edge follows one drag past the point where the sidebar closes, and back.
    @Test func oneDragClosesAndOpensTheSidebar() async throws {
        let app = frameApp(), frame = WindowFrame(app: app)
        app.settings.chatVisible = false
        app.settings.sidebarWidth = 240
        let window = DragWindow(contentRect: CGRect(x: 0, y: 0, width: 1200, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ShellRootView(frame: frame).environment(app).environment(WindowModel()))
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        func mouse(_ type: NSEvent.EventType, _ x: Double) async throws {
            window.sendEvent(try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 250), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                             windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)))
            try await Task.sleep(for: .milliseconds(60))
        }
        // The sidebar takes a moment to open or close, and longer on a busy Mac. Until it has stopped, its edge is not under the pointer:
        // let go and try again.
        func drag(from start: Double, through way: [Double], until followed: () -> Bool) async throws {
            for _ in 0..<25 {
                try await mouse(.leftMouseDown, start)
                for x in way { try await mouse(.leftMouseDragged, x) }
                if followed() { return }
                try await mouse(.leftMouseUp, way.last ?? start)
            }
            Issue.record("The edge at \(start) does not follow the pointer.")
        }
        try await drag(from: 240, through: [230, 180, 120, 90, 60]) { frame.sidebar.compact }
        for x in [110.0, 130, 200, 300] { try await mouse(.leftMouseDragged, x) }
        #expect(!frame.sidebar.compact && app.settings.sidebarWidth == 240, "saved only at the end")
        try await mouse(.leftMouseUp, 300)
        #expect(app.settings.sidebarWidth == 300)
        try await drag(from: 300, through: [200, 100, 50]) { frame.sidebar.compact }
        try await mouse(.leftMouseUp, 50)
        #expect(frame.sidebar.compact && app.settings.sidebarWidth == 300, "it opens as wide as it was")
        // From icons, by the same handle.
        try await drag(from: 56, through: [80, 150, 220]) { !frame.sidebar.compact }
        try await mouse(.leftMouseUp, 220)
        #expect(!frame.sidebar.compact && app.settings.sidebarWidth == 220)
    }

    /// A view that reads the sidebar's state has to redraw when the setting changes elsewhere.
    @Test func sidebarFollowsTheSetting() {
        final class Flag: @unchecked Sendable { var changed = false }
        let app = frameApp(), frame = WindowFrame(app: app), flag = Flag()
        withObservationTracking { _ = frame.sidebar.compact } onChange: { flag.changed = true }
        app.settings.sidebarCompact = true
        #expect(flag.changed && frame.sidebar.compact)
    }

    // MARK: Quitting

    @Test func cleanupRunsBeforeAnOrdinaryQuit() async {
        var steps: [String] = []
        let quit = QuitSequence(answer: { steps.append("answer \($0)") }, quitAgain: { steps.append("again") })
        #expect(quit.begin { steps.append("cleaned") } == .terminateLater)
        #expect(await eventually { steps.count == 2 })
        #expect(steps == ["cleaned", "answer true"])
        #expect(quit.begin { steps.append("twice") } == .terminateNow)
    }

    /// AppKit waits for the answer in a loop of its own, where no task runs when the quit itself came from one. This does the same.
    @Test func cleanupRunsWhenATaskQuits() async {
        var steps: [String] = []
        let quit = QuitSequence(answer: { steps.append("answer \($0)") }, quitAgain: { steps.append("again") })
        #expect(quit.begin { try? await Task.sleep(for: .milliseconds(50)); steps.append("cleaned") } == .terminateLater)
        let end = Date.now.addingTimeInterval(2)
        func turn() { RunLoop.main.run(mode: .modalPanel, before: .now.addingTimeInterval(0.05)) }
        while steps.isEmpty, .now < end { turn() }
        #expect(steps == ["answer false"], "takes the quit back, so that tasks run again")
        #expect(await eventually { steps.count == 3 })
        #expect(steps == ["answer false", "cleaned", "again"])
        #expect(quit.begin {} == .terminateNow)
    }

    @Test func aSlowCleanupIsCutOff() async {
        var steps: [String] = []
        let quit = QuitSequence(answer: { steps.append("answer \($0)") }, quitAgain: {})
        _ = quit.begin(limit: 0.1) { try? await Task.sleep(for: .seconds(2)); steps.append("late") }
        #expect(await eventually { !steps.isEmpty })
        #expect(steps == ["answer true"])
    }

    @Test func theAppStaysOpenWhileTheVaultWorks() async {
        let app = frameApp(), delegate = ShellAppDelegate(app)
        await app.whileVaultWorks { #expect(delegate.applicationShouldTerminate(NSApplication.shared) == .terminateCancel) }
        #expect(!app.vaultIsBusy)
    }

    // MARK: Pages asked for again

    @Test func theSameLinkCountsAsANewVisit() {
        let window = WindowModel()
        window.go(Route("data", item: "a"))
        let visits = window.visits
        window.go(Route("data", item: "a"))
        #expect(window.visits == visits + 1 && window.backStack.count == 1)
        window.back()
        #expect(window.visits == visits + 2)
    }

    // MARK: Windows

    @Test func savedWindowsDropWhatIsGone() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        #expect(SavedWindows.reachable(CGRect(x: 100, y: 100, width: 800, height: 600), on: [screen]) != nil)
        #expect(SavedWindows.reachable(CGRect(x: 2000, y: 100, width: 800, height: 600), on: [screen]) == nil)
        // The header is above the screen, so nobody could move it back.
        #expect(SavedWindows.reachable(CGRect(x: 100, y: 500, width: 800, height: 600), on: [screen]) == nil)

        let saved = SavedWindows(windows: [
            .init(frame: screen, tabs: [.init(route: Route("gone")), .init(route: Route("home")), .init(route: Route("notes"))], selected: 2),
            .init(frame: screen, tabs: [.init(route: Route("gone"))], selected: 0),
        ]).keeping { $0.page != "gone" }
        #expect(saved.windows == [.init(frame: screen, tabs: [.init(route: Route("home")), .init(route: Route("notes"))], selected: 1)])
    }

    /// Builds real windows but never puts one on screen.
    @Test func windowsAndTabsComeBack() async throws {
        let telemetry = FakeTelemetry(), store = InMemoryStore(), app = frameApp(store: store) { $0.telemetry = telemetry }
        let screen = try #require(NSScreen.main).visibleFrame
        let frame = CGRect(x: screen.minX + 40, y: screen.maxY - 640, width: 900, height: 600)
        try store.setValue(SavedWindows(windows: [
            .init(frame: frame, tabs: [.init(route: Route("projects", item: "2"), threadID: "t"), .init(route: Route("notes"))], selected: 1),
            .init(frame: frame, tabs: [.init(route: Route("home"))], selected: 0),
        ]), forKey: SavedWindows.key)
        let delegate = ShellAppDelegate(app)
        let windows = delegate.restoreWindows()
        defer { for controller in delegate.controllers { controller.window?.delegate = nil; controller.close() } }
        #expect(windows.map(\.title) == ["Notes", "Home"])
        #expect(windows.first?.tabGroup?.windows.map(\.title) == ["Projects", "Notes"])
        #expect(windows.first?.frame == frame)
        #expect(delegate.controllers.first?.model.threadID == "t")
        #expect(windows.allSatisfy { !$0.isVisible })

        delegate.controllers[0].model.go(Route("home"))
        #expect(await eventually { telemetry.events.map(\.name) == ["page_opened"] })
        #expect(telemetry.events.first?.properties == ["page": "home"])
        delegate.saveWindows()
        let saved = try #require(try store.value(SavedWindows.self, forKey: SavedWindows.key))
        let first = try #require(saved.windows.first { $0.tabs.count == 2 })
        #expect(first.tabs.map(\.route) == [Route("home"), Route("notes")] && first.frame == frame)
    }

    /// AppKit adds its tab bar as an accessory below the toolbar.
    @Test func theTabBarGoesInTheToolbarsRow() {
        let window = ShellTabWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled, .resizable, .fullSizeContentView],
                                    backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.tabsStart = 200
        window.addButtons(NSHostingView(rootView: Color.clear.frame(width: 79, height: 40)))
        let bar = NSTitlebarAccessoryViewController()
        bar.view = NSView(frame: CGRect(x: 0, y: 0, width: 900, height: 36))
        bar.layoutAttribute = .bottom
        window.addTitlebarAccessoryViewController(bar)
        #expect(bar.layoutAttribute == .trailing)
        // What the window has left after the 200 before the tabs and the 79 of the buttons.
        #expect(bar.view.frame.width == 621)
        window.setFrame(CGRect(x: 0, y: 0, width: 1100, height: 600), display: false)
        #expect(bar.view.frame.width == 821)
        window.tabsStart = 300
        #expect(bar.view.frame.width == 721)
        // Wider than what is left, so that the tabs can still be used.
        window.setFrame(CGRect(x: 0, y: 0, width: 400, height: 600), display: false)
        #expect(bar.view.frame.width == 120)
        window.close()
    }

    @Test func spotlightResultsAndLinksWaitForLaunch() throws {
        let app = frameApp(), delegate = ShellAppDelegate(app)
        let activity = NSUserActivity(activityType: CSSearchableItemActionType)
        activity.userInfo = [CSSearchableItemActivityIdentifier: "example://projects/2"]
        #expect(delegate.application(NSApplication.shared, continue: activity) { _ in })
        activity.userInfo = [CSSearchableItemActivityIdentifier: "example://nowhere"]
        #expect(!delegate.application(NSApplication.shared, continue: activity) { _ in })
        // Nothing opened yet: launch has not finished.
        #expect(delegate.controllers.isEmpty)
        #expect(!delegate.open(URL(string: "https://example.com")!))
    }

    @Test func licencesAreOnlyOfferedWhenTheyAreThere() throws {
        #expect(!frameApp().commands.contains { $0.id == ShellCommandID.acknowledgments })
        let folder = FileManager.default.temporaryDirectory.appending(path: "licences-\(UUID().uuidString).bundle")
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appending(path: "Contents/Resources/licences"), withIntermediateDirectories: true)
        #expect(AppModel.licenceTexts(in: try #require(Bundle(url: folder)))?.lastPathComponent == "licences")
    }

    @Test func aboutLinksToTheNotes() throws {
        let options = AboutPanel.options(frameApp(whatsNew: "- Faster"))
        let credits = try #require(options[.credits] as? NSAttributedString)
        #expect(credits.attribute(.link, at: 0, effectiveRange: nil) as? URL == URL(string: "example://release-notes"))
        #expect((AboutPanel.options(frameApp())[.credits] as? NSAttributedString)?.length == 0)
    }

    @Test func menuBarIconMenuIsSmall() {
        let menu = NSMenu()
        MenuBarIcon.fill(menu, app: frameApp(), target: nil)
        #expect(menu.items.map(\.title) == ["Example is running", "", "Open Example", "Settings…", "Quick Capture", "", "Quit Example"])
        #expect(MenuBarIcon.waiting(1) == "1 change waits for you" && MenuBarIcon.waiting(2) == "2 changes wait for you")
    }
}
