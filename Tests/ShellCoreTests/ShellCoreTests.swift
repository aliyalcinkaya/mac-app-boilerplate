import Foundation
import ShellTesting
import Synchronization
import Testing
@testable import ShellCore

struct RouteTests {
    @Test(arguments: [Route("projects"), Route("projects", item: "2"), Route("files", item: "a b/ü?#%.txt")])
    func roundTrips(route: Route) throws {
        let url = try #require(route.url(scheme: "starter"))
        #expect(Route(url: url, scheme: "starter") == route, "\(url)")
        #expect(Route(url: url, scheme: "STARTER") == route)
        #expect(Route(url: url, scheme: "other") == nil)
    }

    @Test func looksAsDocumented() {
        #expect(Route("projects", item: "2").url(scheme: "starter")?.absoluteString == "starter://projects/2")
    }

    @Test(arguments: ["starter:", "starter:///2", "starter:projects"])
    func refusesALinkWithoutAPage(link: String) throws {
        #expect(Route(url: try #require(URL(string: link)), scheme: "starter") == nil)
    }
}

@Test func canonicalJSONIgnoresKeyOrder() throws {
    #expect(try JSONValue(parsing: #"{"b":1,"a":[true,null]}"#).canonicalText == #"{"a":[true,null],"b":1}"#)
    #expect(try JSONValue(parsing: "1.0") == JSONValue(parsing: "1"))
    #expect(try JSONValue(parsing: "true") != JSONValue(parsing: "1"))
}

struct ToolRunnerTests {
    let store = InMemoryStore()
    let ran = Counter()
    let caller = ToolCaller(name: "Codex")
    final class Counter: Sendable { let calls = Mutex<[JSONValue]>([]); var count: Int { calls.withLock { $0.count } } }

    private var runner: ToolRunner {
        ToolRunner(tools: [
            AgentTool(name: "list_things", description: "Lists", inputSchema: [:], changesData: false) { [ran] arguments, _ in
                ran.calls.withLock { $0.append(arguments) }; return "list"
            },
            AgentTool(name: "delete_thing", description: "Deletes a thing", inputSchema: [:], changesData: true,
                      summary: { $0["id"]?.stringValue.map { "Delete thing \($0)" } ?? "" }) { [ran] arguments, _ in
                ran.calls.withLock { $0.append(arguments) }; return "deleted"
            },
        ], store: store)
    }

    private func ask(_ arguments: JSONValue = ["id": "1"]) async throws -> Approval {
        guard case .needsApproval(let approval) = try await runner.call("delete_thing", arguments: arguments, caller: caller) else {
            throw ShellError(.failed, "It ran without approval")
        }
        return approval
    }
    private func retry(_ approval: Approval, id: JSONValue = "1", tool: String = "delete_thing") async throws -> ToolOutcome {
        try await runner.call(tool, arguments: ["id": id, "decision_id": .string(approval.id)], caller: caller)
    }

    @Test func readingNeedsNoApproval() async throws {
        #expect(try await runner.call("list_things", arguments: [:], caller: caller) == .result("list"))
        #expect(try store.approvals(state: nil).isEmpty)
        await #expect(throws: ShellError.self) { try await runner.call("nothing", arguments: [:], caller: caller) }
    }

    @Test func aChangeWaitsThenRunsOnce() async throws {
        let approval = try await ask()
        #expect(approval.summary == "Delete thing 1" && approval.requestedBy == "Codex")
        let bare = try await ask([:])
        #expect(bare.summary == "Deletes a thing\n{}" && !bare.fitsBanner)
        await #expect(throws: ShellError(.notAllowed, "This change is still waiting for approval in the app.")) { try await retry(approval) }
        #expect(ran.count == 0)
        _ = try store.decide(approvalID: approval.id, approve: true)
        #expect(try await retry(approval) == .result("deleted"))
        #expect(ran.calls.withLock { $0 } == [["id": "1"]], "the tool does not see decision_id")
        await #expect(throws: ShellError.self) { try await retry(approval) }
        #expect(ran.count == 1)
    }

    @Test func approvalCoversOnlyTheExactRequest() async throws {
        let approval = try await ask()
        _ = try store.decide(approvalID: approval.id, approve: true)
        await #expect(throws: ShellError.self) { try await retry(approval, id: "2") }
        await #expect(throws: ShellError.self) { try await retry(approval, id: 1) }
        await #expect(throws: ShellError.self) {
            try await runner.call("delete_thing", arguments: ["id": "1", "force": true, "decision_id": .string(approval.id)], caller: caller)
        }
        await #expect(throws: ShellError.self) {
            try await runner.call("delete_thing", arguments: ["id": "1", "decision_id": "made up"], caller: caller)
        }
        #expect(ran.count == 0)
        #expect(try await retry(approval) == .result("deleted"), "a wrong try does not use it up")
    }

    @Test func rejectedAndExpiredNeverRun() async throws {
        let rejected = try await ask()
        _ = try store.decide(approvalID: rejected.id, approve: false)
        let error = await #expect(throws: ShellError.self) { try await retry(rejected) }
        #expect(error?.message.contains("rejected") == true)

        let old = Approval(tool: "delete_thing", summary: "", arguments: ["id": "1"], requestedBy: "Codex", state: .approved,
                           createdAt: .now - Approval.lifetime - 1)
        try store.save(old)
        await #expect(throws: ShellError.self) { try await retry(old) }
        #expect(ran.count == 0)
    }

    @Test func aToolThatWritesToAServiceAlwaysWaits() async throws {
        let tool = AgentTool(name: "add_contact", description: "Adds a contact", inputSchema: [:], changesData: false, writesToService: true) { _, _ in "added" }
        #expect(tool.writesToService && tool.changesData)
        guard case .needsApproval = try await ToolRunner(tools: [tool], store: store).call("add_contact", arguments: [:], caller: caller) else {
            Issue.record("It ran without approval"); return
        }
    }

    @Test func onlyAShortSummaryFitsABanner() {
        func fits(_ summary: String) -> Bool { Approval(tool: "t", summary: summary, arguments: [:], requestedBy: "Chat").fitsBanner }
        #expect(fits("Sync “Example CRM” now") && fits(String(repeating: "a", count: 150)))
        #expect(!fits(String(repeating: "a", count: 151)) && !fits("Save this note\n\n\n\nand more"))
    }

    // MARK: Waiting for the answer

    private func wait(_ arguments: JSONValue = ["id": "1"], limit: Duration = .seconds(30)) -> Task<ToolOutcome, any Error> {
        Task { [runner] in try await runner.callAndWait("delete_thing", arguments: arguments, caller: ToolCaller(name: "Chat", threadID: "t1"), limit: limit) }
    }
    /// The request, once it is there.
    private func asked() async throws -> Approval {
        for await _ in store.changes([.approvals]) { if let approval = try store.approvals(state: .pending).first { return approval } }
        throw CancellationError()
    }

    @Test(.timeLimit(.minutes(1))) func waitingRunsOnceApproved() async throws {
        #expect(try await runner.callAndWait("list_things", arguments: [:], caller: caller, limit: .zero) == .result("list"))
        let call = wait(), approval = try await asked()
        #expect(approval.threadID == "t1" && approval.arguments == ["id": "1"] && ran.count == 1)
        try store.decide(approvalID: approval.id, approve: true)
        #expect(try await call.value == .result("deleted"))
        #expect(ran.calls.withLock { $0 } == [[:], ["id": "1"]], "the tool does not see decision_id")
        #expect(try store.approval(id: approval.id)?.state == .used)
    }

    @Test(.timeLimit(.minutes(1))) func waitingEndsWhenRejected() async throws {
        let call = wait(), approval = try await asked()
        try store.decide(approvalID: approval.id, approve: false)
        let error = await #expect(throws: ShellError.self) { try await call.value }
        #expect(error?.message.contains("rejected") == true && ran.count == 0)
    }

    @Test func waitingTooLongLeavesTheRequestOpen() async throws {
        guard case .needsApproval(let approval) = try await wait(limit: .milliseconds(10)).value else { Issue.record("It ran without approval"); return }
        let again: JSONValue = ["id": "1", "decision_id": .string(approval.id)]
        #expect(try await wait(again, limit: .milliseconds(10)).value == .needsApproval(approval))
        #expect(try store.approvals(state: nil).count == 1, "waiting again does not ask again")
        try store.decide(approvalID: approval.id, approve: true)
        #expect(try await wait(again).value == .result("deleted") && ran.count == 1)
    }

    @Test(.timeLimit(.minutes(1))) func aCallerThatLeavesWithdrawsTheRequest() async throws {
        let call = wait(), approval = try await asked()
        call.cancel()
        await #expect(throws: CancellationError.self) { try await call.value }
        #expect(try store.approval(id: approval.id)?.state == .expired)
        #expect(throws: ShellError.self) { try store.decide(approvalID: approval.id, approve: true) }
        #expect(ran.count == 0)
    }
}

@MainActor struct JobCenterTests {
    let store = InMemoryStore()

    @Test func finishesFailsAndCancels() async throws {
        let center = JobCenter(store: store)
        var ended: [String: Job.State] = [:]
        center.onEnd = { ended[$0.id] = $0.state }
        center.run("ok", id: "ok") { progress in progress(0.5, "half"); return "3 rows" }
        center.run("bad", id: "bad") { _ in throw ShellError(.offline, "You’re offline.", recovery: "Try again later.") }
        center.run("long", id: "long") { _ in try await Task.sleep(for: .seconds(60)); return "" }
        #expect(center.running.count == 3)
        center.cancel("long")
        await center.waitUntilIdle()
        #expect(ended == ["ok": .finished, "bad": .failed, "long": .cancelled])
        let saved = Dictionary(uniqueKeysWithValues: try store.jobs(limit: 10).map { ($0.id, $0) })
        #expect(saved["ok"]?.detail == "3 rows" && saved["ok"]?.progress == 1 && saved["ok"]?.endedAt != nil)
        #expect(saved["bad"]?.detail == "You’re offline. Try again later.")
        #expect(saved["long"]?.state == .cancelled)
        await center.waitUntilIdle() // returns at once
    }

    @Test func aJobCutOffByAQuitIsMarkedFailed() throws {
        try store.save(Job(id: "cut", title: "Import", state: .running))
        try store.save(Job(id: "waiting", title: "Sync", state: .queued, request: "sync:1"))
        let center = JobCenter(store: store)
        #expect(center.running.isEmpty)
        #expect(try store.jobs(limit: 5).first { $0.id == "cut" }?.state == .failed)
        #expect(try store.jobs(limit: 5).first { $0.id == "waiting" }?.state == .queued)
    }

    @Test func everyJobCutOffIsMarkedFailedHoweverOld() throws {
        try store.save(Job(id: "old", title: "Import", state: .running, startedAt: .now - 86_400))
        for i in 0..<60 { try store.save(Job(id: "\(i)", title: "Later", state: .finished)) }
        let center = JobCenter(store: store)
        #expect(center.jobs.count == 50)
        let old = try store.jobs(limit: 100).first { $0.id == "old" }
        #expect(old?.state == .failed && old?.endedAt != nil)
    }

    @Test(.timeLimit(.minutes(1))) func aJobCarriesItsPage() async throws {
        let center = JobCenter(store: store)
        var ended: Route?
        center.onEnd = { ended = $0.route }
        center.run("Import", id: "i", route: Route("data", item: "orders")) { _ in "" }
        await center.waitUntilIdle()
        #expect(try ended == Route("data", item: "orders") && store.jobs(limit: 1).first?.route == ended)
    }

    @Test(.timeLimit(.minutes(1))) func aRequestIsKeptAndClearLeavesWhatStillRuns() async throws {
        let center = JobCenter(store: store)
        center.run("Sync", id: "done", request: "sync:1") { _ in "" }
        await center.waitUntilIdle()
        #expect(try store.jobs(limit: 1).first?.request == "sync:1")
        center.run("Long", id: "long") { _ in try await Task.sleep(for: .seconds(60)); return "" }
        center.clear()
        #expect(center.jobs.map(\.id) == ["long"])
        center.cancel("long")
        await center.waitUntilIdle()
        center.clear()
        #expect(center.jobs.isEmpty)
    }
}

@MainActor struct ShellSettingsTests {
    private final class Keys: KeyValueStore {
        let saved = Mutex<Set<String>>([])
        func data(forKey key: String) -> Data? { nil }
        func set(_ data: Data?, forKey key: String) { _ = saved.withLock { $0.insert(key) } }
    }

    /// `reload` assigns every setting, so each one is saved once.
    @Test func everySettingIsListed() {
        let keys = Keys()
        ShellSettings(store: keys).reload()
        #expect(keys.saved.withLock { $0 }.union([SettingKey.checksForUpdates]) == Set(SettingKey.all))
        #expect(SettingKey.all.count == Set(SettingKey.all).count)
    }

    @Test func reloadTakesOverTheStore() throws {
        let store = InMemoryStore(), settings = ShellSettings(store: store)
        settings.usageStatistics = false; settings.firstRunDone = true
        try store.set(nil, forKey: SettingKey.usageStatistics); try store.setValue(false, forKey: "first-run.done")
        settings.reload()
        #expect(settings.usageStatistics && !settings.firstRunDone && settings.saveError == nil)
    }

    @Test func transparencyIsSavedAndFallsBackToTheApps() throws {
        let store = InMemoryStore(), settings = ShellSettings(store: store, sidebarTransparency: 0.6)
        #expect(settings.sidebarTransparency == 0.6 && ShellSettings(store: store).sidebarTransparency == 1)
        settings.sidebarTransparency = 0.25
        #expect(try store.value(Double.self, forKey: SettingKey.sidebarTransparency) == 0.25)
        // All data deleted.
        try store.set(nil, forKey: SettingKey.sidebarTransparency)
        settings.reload()
        #expect(settings.sidebarTransparency == 0.6)
        try store.setValue(7.0, forKey: SettingKey.sidebarTransparency)
        #expect(ShellSettings(store: store).sidebarTransparency == 1)
    }
}

struct KeyShortcutTests {
    @Test func displaysInAppleOrder() {
        #expect(KeyShortcut("K").display == "⌘K")
        #expect(KeyShortcut("space", command: true, option: true, control: true, shift: true).display == "⌃⌥⇧⌘Space")
        #expect(KeyShortcut("left", command: false, option: true).display == "⌥←")
    }

    @Test @MainActor func aRemovedShortcutStaysRemoved() throws {
        let store = InMemoryStore()
        let settings = ShellSettings(store: store)
        settings.shortcuts = ["search": KeyShortcut?.none, "new": KeyShortcut("n", shift: true)]
        let again = ShellSettings(store: store)
        #expect(again.shortcuts == settings.shortcuts)
        #expect(again.shortcuts["search"] == .some(nil))
        #expect(again.shortcuts["other"] == nil)
    }
}

struct AppPathsTests {
    let identity = AppIdentity(name: "Test", bundleID: "com.example.test", urlScheme: "t", version: "1", build: "1")

    @Test func aDataFolderMovesEverything() {
        let paths = AppPaths(identity: identity, environment: ["SHELL_DATA_DIR": "/tmp/preview"])
        #expect(paths.isIsolated)
        for url in [paths.database, paths.warehouse, paths.backups, paths.crashReports, paths.engineSocket, paths.agentSocket, paths.telemetry,
                    paths.presenceLock] {
            #expect(url.path.hasPrefix("/tmp/preview/"))
        }
    }

    @Test(arguments: [[:], ["SHELL_DATA_DIR": ""]]) func otherwiseItIsTheAppsOwnFolder(environment: [String: String]) {
        let paths = AppPaths(identity: identity, environment: environment)
        #expect(!paths.isIsolated)
        #expect(paths.root.path.hasSuffix("/Application Support/com.example.test"))
    }

    @Test func theEnginesSocketAlwaysFits() {
        func socket(_ root: String) -> URL { AppPaths(root: URL(filePath: root, directoryHint: .isDirectory)).engineSocket }
        let longest = "/" + String(repeating: "a", count: 90) // and "/engine.sock" makes 103
        #expect(socket(longest).path == longest + "/engine.sock" && socket(longest).path.utf8.count == 103)
        let short = socket(longest + "a")
        #expect(short.path.utf8.count <= 103 && !short.path.hasPrefix(longest))
        #expect(short == socket(longest + "a") && short != socket(longest + "b"), "each data folder has its own, the same every time")
    }

    @Test func claimingWaitsForAHelperButNotForAnotherCopy() throws {
        // It makes the folder too: this comes before the store.
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory))
        defer { try? FileManager.default.removeItem(at: paths.root) }
        var app = try AppPresence.claim(paths: paths)
        #expect(app != nil)
        #expect(try AppPresence.claim(paths: paths, patience: .milliseconds(100)) == nil)
        app = nil
        // What `isAppOpen` does in the helper, only longer.
        let helper = open(paths.presenceLock.path, O_RDWR | O_CLOEXEC)
        #expect(flock(helper, LOCK_SH | LOCK_NB) == 0)
        Thread.detachNewThread { Thread.sleep(forTimeInterval: 0.2); close(helper) }
        #expect(AppPresence(paths: paths) == nil)
        app = try AppPresence.claim(paths: paths, patience: .seconds(10))
        #expect(app != nil && AppPresence.isAppOpen(paths: paths))
    }

    @Test func aLockThatCannotBeMadeIsNotAnotherCopy() throws {
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory))
        defer { try? FileManager.default.removeItem(at: paths.root) }
        try FileManager.default.createDirectory(at: paths.presenceLock, withIntermediateDirectories: true)
        #expect(throws: POSIXError.self) { try AppPresence.claim(paths: paths) }
    }

    @Test func presenceSaysWhetherTheAppIsOpen() throws {
        let paths = AppPaths(root: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory))
        try paths.createDirectories()
        defer { try? FileManager.default.removeItem(at: paths.root) }
        #expect(!AppPresence.isAppOpen(paths: paths))
        var app = AppPresence(paths: paths)
        #expect(app != nil && AppPresence.isAppOpen(paths: paths))
        #expect(AppPresence(paths: paths) == nil, "only one copy holds it")
        app = nil
        #expect(!AppPresence.isAppOpen(paths: paths))
    }
}
