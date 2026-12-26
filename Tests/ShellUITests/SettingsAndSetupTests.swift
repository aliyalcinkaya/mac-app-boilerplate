import AppKit
import Foundation
import ShellCore
import ShellSidebar
import ShellTesting
import SwiftUI
import Synchronization
import Testing
@testable import ShellUI

@MainActor struct SettingsAndSetupTests {
    let store = InMemoryStore()

    private func model(commands: [ShellCommand] = [], whatsNew: String = "", telemetryURL: URL? = nil, edit: (inout ShellServices) -> Void = { _ in }) -> AppModel {
        var identity = Sample.identity
        identity.telemetryURL = telemetryURL
        return testApp(store, identity: identity, configuration: ShellConfiguration(pages: [], commands: commands, whatsNew: whatsNew), edit: edit)
    }

    // MARK: Sections

    @Test func aRouteOpensItsSectionAndAnUnknownOneOpensGeneral() {
        let groups = SettingsSection.groups(for: self.model())
        #expect(SettingsSection.selected(in: groups, item: "privacy").id == "privacy")
        #expect(SettingsSection.selected(in: groups, item: "gone").id == "general")
        #expect(SettingsSection.selected(in: groups, item: nil).id == "general")
        // It was a section once, so there are links to it.
        #expect(!groups.joined().contains { $0.id == "appearance" } && SettingsSection.selected(in: groups, item: "appearance").id == "general")
    }

    // MARK: Looks

    /// A symbol can be tinted by the menu around it, so each dot is a drawing with a color of its own.
    @Test func everyAccentDotShowsItsColor() throws {
        func center(_ choice: AccentChoice, _ appearance: NSAppearance.Name) throws -> NSColor {
            let image = choice.dot
            #expect(!image.isTemplate && image.representations.allSatisfy { $0 is NSCustomImageRep })
            let picture = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 12, pixelsHigh: 12, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                        isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: picture)
            NSAppearance(named: appearance)?.performAsCurrentDrawingAppearance { image.draw(in: NSRect(x: 0, y: 0, width: 12, height: 12)) }
            return try #require(picture.colorAt(x: 6, y: 6))
        }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            let own = try AccentChoice.allCases.filter { $0 != .system }.map { try center($0, appearance) }
            for (i, color) in own.enumerated() {
                #expect(color.alphaComponent == 1)
                for other in own[(i + 1)...] {
                    let apart = abs(color.redComponent - other.redComponent) + abs(color.greenComponent - other.greenComponent) + abs(color.blueComponent - other.blueComponent)
                    #expect(apart > 0.1)
                }
            }
        }
    }

    @Test func theSliderMovesInStepsOfFivePercent() {
        #expect(TransparencySlider.step(0.52) == 0.5 && TransparencySlider.step(0.53) == 0.55)
        #expect(TransparencySlider.step(0) == 0 && TransparencySlider.step(1) == 1)
    }

    @Test func thePageGetsAShareOfTheTransparency() {
        #expect(SidebarStyle.pageOpacity(transparency: 0) == 1 && abs(SidebarStyle.pageOpacity(transparency: 1) - 0.7) < 0.001)
        #expect(abs(SidebarStyle.pageOpacity(transparency: 0.5) - 0.85) < 0.001 && SidebarStyle.pageOpacity(transparency: 9) >= 0.69)
    }

    @Test func anAppSetsItsOwnTransparency() throws {
        let model = testApp(store, configuration: ShellConfiguration(pages: [], sidebarTransparency: 0.4))
        #expect(model.settings.sidebarTransparency == 0.4)
        model.settings.sidebarTransparency = 0.8
        #expect(testApp(store, configuration: ShellConfiguration(pages: [], sidebarTransparency: 0.4)).settings.sidebarTransparency == 0.8)
        #expect(testApp().settings.sidebarTransparency == 1)
    }

    /// They left General and stay reachable: in the View menu, by shortcut and in the command palette.
    @Test func sidebarAndChatHaveACommand() throws {
        let commands = self.model { $0.runtimes = [ChatTestRuntime()] }.commands
        for id in [ShellCommandID.sidebar, ShellCommandID.chat] {
            let command = try #require(commands.first { $0.id == id })
            #expect(command.menu == .view && command.shortcut != nil)
        }
    }

    @Test func licenceShowsOnlyWithItsModule() {
        #expect(!SettingsSection.groups(for: self.model()).joined().contains { $0.id == "licence" })
        #expect(SettingsSection.groups(for: self.model { $0.licence = FakeLicence() }).joined().contains { $0.id == "licence" })
    }

    @Test func aTrialThatEndsWhileTheAppIsOpenAsksForAKey() throws {
        let licence = FakeLicence(), model = self.model { $0.licence = licence }, window = WindowModel()
        model.checkLicence(in: window)
        #expect(window.sheet == nil)
        try licence.deactivate()
        window.sheet = .feedback
        model.checkLicence(in: window)
        #expect(window.sheet == .feedback && !model.licence.allowsUse, "keeps what the person is writing")
        window.sheet = nil
        model.checkLicence(in: window)
        #expect(window.sheet == .licenceNeeded)
    }

    // MARK: Shortcuts

    private func command(_ id: String, _ shortcut: KeyShortcut?) -> ShellCommand {
        ShellCommand(id, title: "\(id)", symbol: "star", menu: nil, shortcut: shortcut) { _, _ in }
    }

    @Test func aTakenShortcutNamesTheOtherCommand() throws {
        let one = command("one", KeyShortcut("1", option: true)), two = command("two", KeyShortcut("2", option: true))
        let model = self.model(commands: [one, two])
        guard case .command(_, let other) = model.refusal(of: KeyShortcut("1", option: true), for: two) else { Issue.record("not refused"); return }
        #expect(other.id == "one")
        #expect(model.refusal(of: KeyShortcut("2", option: true), for: two) == nil)

        // Once the first command gives it up, the second can have it.
        model.setShortcut(nil, for: one)
        #expect(model.refusal(of: KeyShortcut("1", option: true), for: two) == nil)
    }

    @Test func standardMenuKeysAndBareKeysAreRefused() {
        let one = command("one", nil), model = self.model(commands: [one])
        guard case .menuItem(_, "Quit") = model.refusal(of: KeyShortcut("q"), for: one) else { Issue.record("⌘Q was allowed"); return }
        guard case .noModifier = model.refusal(of: KeyShortcut("k", command: false, shift: true), for: one) else { Issue.record("⇧K was allowed"); return }
    }

    @Test func clearedAndChangedShortcutsSurviveARelaunch() {
        let one = command("one", KeyShortcut("1", option: true)), two = command("two", nil)
        let model = self.model(commands: [one, two])
        model.setShortcut(nil, for: one)
        model.setShortcut(KeyShortcut("9", option: true), for: two)
        let later = self.model(commands: [one, two])
        #expect(later.shortcut(for: one) == nil)
        #expect(later.shortcut(for: two) == KeyShortcut("9", option: true))
        later.setShortcut(one.shortcut, for: one)
        #expect(later.settings.shortcuts["one"] == nil, "the default needs no entry")
    }

    @Test func keyPressesBecomeShortcuts() {
        #expect(KeyShortcut(keyCode: 49, characters: " ", flags: [.control, .option]) == KeyShortcut("space", command: false, option: true, control: true))
        #expect(KeyShortcut(keyCode: 40, characters: "k", flags: [.command, .shift, .capsLock]) == KeyShortcut("k", shift: true))
        #expect(KeyShortcut(keyCode: 96, characters: "\u{F708}", flags: []) == nil, "function keys have no name here")
        #expect(KeyShortcut(keyCode: 33, characters: "", flags: .command) == nil, "dead key")
    }

    // MARK: First run and what’s new

    @Test func firstRunShowsOnlyWhatIsNeeded() {
        #expect(FirstRunStep.needed(offersMove: false, hasAITool: false, licence: nil) == [.welcome])
        #expect(FirstRunStep.needed(offersMove: true, hasAITool: true, licence: .notNeeded) == [.move, .welcome, .aiTool, .licence])
        #expect(FirstRunStep.needed(offersMove: false, hasAITool: false, licence: .licensed(name: "A", updatesUntil: nil)) == [.welcome])
    }

    @Test func whatsNewShowsOncePerVersionAndNotOnANewInstall() {
        let model = self.model(whatsNew: "- Faster")
        #expect(!model.shouldShowWhatsNew)
        model.settings.firstRunDone = true
        model.settings.lastSeenVersion = "0.9"
        #expect(model.shouldShowWhatsNew)
        model.settings.lastSeenVersion = model.identity.version
        #expect(!model.shouldShowWhatsNew)
    }

    @Test func escapeClosesSheetsWithOneButton() throws {
        let model = self.model(whatsNew: "- Faster") { $0.updates = FakeUpdates(state: .idle(lastChecked: nil)) }
        func takesEscape(_ view: some View) throws -> Bool {
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 440, height: 420), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: view.environment(model).environment(WindowModel()))
            window.contentView?.layoutSubtreeIfNeeded()
            let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                       characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53))
            return window.performKeyEquivalent(with: escape)
        }
        #expect(try takesEscape(WhatsNewSheet()))
        #expect(try takesEscape(UpdateSheet()))
        #expect(try !takesEscape(Button("OK") {}.keyboardShortcut(.defaultAction)))
    }

    @Test func reportsAreOnlySentWithAnAddressAndASender() {
        #expect(!self.model().sendsReports)
        #expect(!self.model(telemetryURL: URL(string: "https://example.com")).sendsReports)
    }

    // MARK: Data

    @Test func deleteNeedsTheTypedWord() {
        #expect(!DeleteEverythingSheet.confirms(""))
        #expect(!DeleteEverythingSheet.confirms("delet"))
        #expect(DeleteEverythingSheet.confirms(" Delete "))
    }

    @Test func deleteStopsJobsAndChatsEmptiesTheScreenAndReturnsToFirstRun() async throws {
        try store.save(Sample.connections[0])
        let vault = WatchedVault(store), agent = ChatTestRuntime()
        let model = self.model { $0.vault = vault; $0.runtimes = [agent] }
        model.start()
        model.settings.firstRunDone = true
        model.settings.theme = .dark
        model.chat.send("Go", in: "t")
        model.jobs.run("Long job") { _ in try await Task.sleep(for: .seconds(60)); return "" }
        #expect(await eventually { agent.turns.count == 1 })
        #expect(model.connections.count == 1)
        try await model.deleteEverything()
        #expect(model.jobs.jobs.isEmpty)
        #expect(model.chat.running.isEmpty && model.chat.threads.isEmpty)
        #expect(vault.jobsRunningAtDelete.withLock { $0 } == false)
        #expect(model.connections.isEmpty)
        #expect(!model.settings.firstRunDone)
        #expect(model.settings.theme == .system)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(try store.threads().isEmpty && store.jobs(limit: 9).isEmpty, "nothing is written into the new store")
        model.stop()
    }

    @Test func aFailedDeleteKeepsTheAppAsItWas() async throws {
        try store.save(Sample.connections[0])
        let model = self.model { $0.vault = WatchedVault(store, fails: true) }
        model.settings.firstRunDone = true
        await #expect(throws: ShellError.self) { try await model.deleteEverything() }
        #expect(model.settings.firstRunDone && model.connections.count == 1)
    }

    @Test func restoreBringsBackTheOldRecordsAndSettings() async throws {
        let vault = WatchedVault(store), model = self.model { $0.vault = vault }
        try store.save(Sample.connections[0])
        model.settings.accent = .pink
        _ = try await vault.backUp(reason: "")
        try store.deleteConnection(id: Sample.connections[0].id)
        model.settings.accent = .green
        try await model.restore(try #require(vault.backups().first))
        #expect(model.settings.accent == .pink)
        #expect(model.connections.map(\.id) == [Sample.connections[0].id])
    }

    @Test func theVaultIsBusyWhileItReplacesData() async throws {
        let vault = WatchedVault(store), model = self.model { $0.vault = vault }
        vault.during.withLock { $0 = { await MainActor.run { model.vaultIsBusy } } }
        try await model.deleteEverything()
        #expect(vault.wasBusy.withLock { $0 } == true && !model.vaultIsBusy)
    }

    /// An old Undo would write the old record into the restored data.
    @Test func replacedDataTakesUndoWithIt() async throws {
        let model = self.model(), delegate = ShellAppDelegate(model)
        _ = delegate.restoreWindows()
        defer { for controller in delegate.controllers { controller.window?.delegate = nil; controller.close() } }
        let window = try #require(delegate.controllers.first).model, undo = try #require(window.undoManager)
        final class Target {}
        let target = Target()
        undo.registerUndo(withTarget: target) { _ in }
        window.toast = Toast("Deleted", actionTitle: "Undo") {}
        #expect(undo.canUndo)
        try await model.deleteEverything()
        #expect(!undo.canUndo && window.toast == nil)
    }

    // MARK: Approvals and notifications

    @Test func anExpiredRequestLeavesTheBadgeByItself() async throws {
        var approval = Sample.approval(id: "old")
        approval.createdAt = .now.addingTimeInterval(0.6 - Approval.lifetime)
        try store.save(approval)
        let model = self.model()
        model.start()
        defer { model.stop() }
        #expect(model.pendingApprovals.count == 1)
        #expect(await eventually { model.pendingApprovals.isEmpty })
    }

    @Test func aBannerApprovesOnlyWhatItShowsInFull() async throws {
        let center = FakeNotifications(), model = self.model { $0.notifications = center }
        model.start()
        defer { model.stop() }
        var short = Sample.approval(id: "short"), long = Sample.approval(id: "long")
        short.threadID = "t"; short.createdAt = .now
        long.summary = String(repeating: "Delete a project. ", count: 20); long.threadID = nil; long.createdAt = .now
        try store.save(short); try store.save(long)
        #expect(await eventually { center.delivered.count == 2 })
        let notices = Dictionary(center.delivered.map { ($0.approvalID, $0) }) { $1 }
        #expect(notices["short"]?.approvesFromBanner == true && notices["short"]?.route == Route("chat", item: "t"))
        #expect(notices["long"]?.approvesFromBanner == false)

        // Too late: the person hears that nothing happened.
        center.onDecision?("gone", true)
        #expect(center.delivered.count == 3 && center.delivered.last?.approvalID == nil)
        #expect(center.whileInFront?(center.delivered[2]) == .banner)
    }

    @Test func everyLaunchUsesTheSameNoticeForARequest() async throws {
        var approval = Sample.approval(id: "a"); approval.createdAt = .now
        try store.save(approval)
        let center = FakeNotifications()
        for _ in 1...2 { let model = self.model { $0.notifications = center }; model.start(); model.stop() }
        #expect(center.delivered.map(\.id) == ["approval-a"] && center.delivered[0].group == "approvals")
        #expect(center.badge == 1)
        // Answered in another process.
        let model = self.model { $0.notifications = center }
        model.start(); defer { model.stop() }
        try store.decide(approvalID: "a", approve: false)
        #expect(await eventually { center.delivered.isEmpty && center.badge == 0 })
    }

    @Test func jobsAreQuietInFrontAndFailuresStay() async throws {
        let center = FakeNotifications(), permissions = FakePermissions(), model = self.model { $0.notifications = center; $0.permissions = permissions }
        model.start(); defer { model.stop() }
        func sync(fails: Bool) { model.jobs.run("Sync", request: "sync:c1", route: Route("apps")) { _ in if fails { throw ShellError(.failed, "No answer") }; return "3 rows" } }
        sync(fails: true)
        #expect(await eventually { model.failedJobs.map(\.detail) == ["No answer"] })
        let failed = try #require(center.delivered.first)
        #expect(failed.id == "job-sync:c1" && failed.group == "connection:c1" && failed.route == Route("apps") && center.whileInFront?(failed) == .list)
        sync(fails: false)
        #expect(await eventually { model.failedJobs.isEmpty && center.delivered.map(\.body) == ["3 rows"] })
        model.jobs.run("Import") { _ in throw ShellError(.failed, "Bad file") }
        #expect(await eventually { model.failedJobs.count == 1 })
        model.dismissFailure(model.failedJobs[0].id)
        #expect(model.failedJobs.isEmpty)
        #expect(permissions.statuses.isEmpty, "the end of a job never asks for the permission")
    }

    @Test func thePermissionIsAskedOnceAndNeverAfterARefusal() async {
        let permissions = FakePermissions(), model = self.model { $0.permissions = permissions }
        model.askToNotify()
        #expect(await eventually { permissions.statuses[.notifications] == .granted })
        permissions.statuses[.notifications] = .denied
        model.askToNotify()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(permissions.statuses[.notifications] == .denied && permissions.openedSettings.isEmpty)
    }

    @Test func aClickOnARequestFromAChatOpensThatChat() throws {
        let chat = ShellPage("chat", title: "Chat", symbol: "bubble.left") { _ in EmptyView() }
        let center = FakeNotifications(), model = testApp(store, configuration: ShellConfiguration(pages: [chat])) { $0.notifications = center }
        var opened: [Route] = []
        model.openRoute = { route, _ in opened.append(route) }
        model.start(); defer { model.stop() }
        center.onOpen?(AppNotice(title: "", route: Route("chat", item: "t"), approvalID: "a"))
        #expect(opened == [Route("chat", item: "t")])
    }

    @Test func requestsFromOutsideOpenInASheet() async throws {
        var approval = Sample.approval(id: "a"); approval.createdAt = .now; approval.threadID = nil
        let model = self.model { $0.runtimes = [ChatTestRuntime()] }, window = WindowModel(threadID: "t")
        model.settings.chatVisible = false
        model.start(); defer { model.stop() }
        model.showApprovals(in: window)
        #expect(window.sheet == nil && window.toast != nil)
        try store.save(approval)
        #expect(await eventually { model.pendingApprovals.count == 1 })
        #expect(!model.shows(approvalID: "a", in: window))
        model.settings.chatVisible = true
        #expect(model.shows(approvalID: "a", in: window), "the chat pane has its card")
        window.sheet = .feedback
        model.showApprovals(in: window)
        #expect(window.sheet == .feedback, "keeps what the person is writing")
        window.sheet = nil
        model.showApprovals(in: window)
        #expect(window.sheet == .approvals && model.shows(approvalID: "a", in: window))
    }

    // MARK: Usage events and quitting

    @Test func quittingRunsTheAppsOwnCleanup() async {
        var cleaned = false
        await testApp(store, configuration: ShellConfiguration(pages: [], beforeQuitting: { await Task.yield(); cleaned = true })).finishBeforeQuitting()
        #expect(cleaned)
    }

    @Test func usageEventsAreNamesOnly() {
        let telemetry = FakeTelemetry(), one = command("one", nil)
        let model = self.model(commands: [one]) { $0.telemetry = telemetry }
        model.start()
        model.run(one, in: nil)
        #expect(telemetry.events.map(\.name) == ["app_opened", "command_run"])
        #expect(telemetry.events.last?.properties == ["command": "one"])
        model.stop()
    }

    @Test func quittingCallsOffAWaitingUpdate() async {
        let updates = FakeUpdates(state: .waitingForJobs(1))
        await model { $0.updates = updates }.finishBeforeQuitting()
        guard case .idle = updates.state else { Issue.record("the update still waits"); return }
    }

    @Test func sizesCountTheFilesBesideTheDatabase() async throws {
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), isIsolated: true)
        try paths.createDirectories()
        defer { try? FileManager.default.removeItem(at: paths.root) }
        try Data(count: 100).write(to: paths.database)
        try Data(count: 20).write(to: paths.root.appending(path: "app.sqlite-wal"))
        try Data(count: 7).write(to: paths.backups.appending(path: "a.zip"))
        #expect(await DataSizes.measure(paths) == DataSizes(records: 120, warehouse: 0, backups: 7))
    }
}

/// The vault in memory, which also keeps the accent, can fail, and notes whether a job was still running.
private final class WatchedVault: DataVault {
    let jobsRunningAtDelete = Mutex<Bool?>(nil)
    /// Asked in the middle of a delete.
    let during = Mutex<(@Sendable () async -> Bool)?>(nil), wasBusy = Mutex<Bool?>(nil)
    private let accent = Mutex<Data?>(nil)
    private let store: InMemoryStore, inner: InMemoryVault, fails: Bool
    init(_ store: InMemoryStore, fails: Bool = false) { self.store = store; inner = InMemoryVault(store: store); self.fails = fails }
    func backUp(reason: String) async throws -> URL {
        let now = try store.data(forKey: "accent")
        accent.withLock { $0 = now }
        return try await inner.backUp(reason: reason)
    }
    func backups() throws -> [BackupInfo] { try inner.backups() }
    func restore(_ backup: BackupInfo) async throws { try await inner.restore(backup); try store.set(accent.withLock { $0 }, forKey: "accent") }
    func exportAll(to folder: URL) async throws -> URL { try await inner.exportAll(to: folder) }
    func deleteEverything() async throws {
        if fails { throw ShellError(.failed, "No room") }
        let running = try store.jobs(limit: 99).contains { $0.state == .running }
        jobsRunningAtDelete.withLock { $0 = running }
        if let ask = during.withLock({ $0 }) { let busy = await ask(); wasBusy.withLock { $0 = busy } }
        try await inner.deleteEverything()
    }
}
