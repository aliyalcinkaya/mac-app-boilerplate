import AppKit
import Foundation
import ShellChatUI
import ShellCore
import ShellTesting
import Testing
@testable import ShellUI

@MainActor @Suite struct ChatControllerTests {
    let store = InMemoryStore()
    let agent = ChatTestRuntime()

    private func roles(_ chat: ChatController, _ id: String) -> [ChatMessage.Role] { chat.messages(in: id).map(\.role) }

    @Test func aTurnStreamsAndIsSaved() async throws {
        let model = chatApp(store, [agent]), chat = model.chat
        #expect(model.chat === chat)
        chat.setDraft("  What changed?\nTell me all  ", for: "t")
        chat.sendDraft(in: "t")
        #expect(chat.draft(for: "t").isEmpty)
        #expect(await eventually { agent.turns.count == 1 })
        let turn = agent.turns[0]
        #expect(turn.request.prompt == "What changed?\nTell me all")
        #expect(turn.request.systemPrompt == "Be brief." && turn.request.threadID == "t")
        for event: AgentEvent in [.session("s1"), .text("Let me "), .text("look."), .toolStarted(name: "mcp__starter__list_projects"),
                                  .toolFinished(name: "mcp__starter__list_projects", failed: true), .text("\n\nThree moved."), .finished] { turn.out.yield(event) }
        #expect(await eventually { chat.running.isEmpty })

        #expect(chat.messages(in: "t").map(\.text) == ["What changed?\nTell me all", "Let me look.", "mcp__starter__list_projects", "Three moved."])
        #expect(chat.messages(in: "t").map(\.failed) == [false, false, true, false])
        #expect(try store.messages(threadID: "t") == chat.messages(in: "t"))
        #expect(chat.thread("t")?.title == "What changed?")

        // A second turn, after a relaunch, continues the agent's session and knows the earlier words.
        let later = chatApp(store, [agent]).chat
        later.send("And now?", in: "t")
        #expect(await eventually { agent.turns.count == 2 })
        #expect(agent.turns[1].request.session == "s1")
        #expect(agent.turns[1].request.history.map(\.role) == [.user, .assistant, .assistant])
        #expect(agent.turns[1].request.prompt == "And now?")
    }

    @Test func stopKeepsWhatWasWrittenAndEndsTheAgent() async throws {
        let chat = chatApp(store, [agent]).chat
        chat.send("Go", in: "t")
        #expect(await eventually { agent.turns.count == 1 })
        agent.turns[0].out.yield(.text("Half a"))
        #expect(await eventually { chat.messages(in: "t").last?.text == "Half a" })
        chat.stop("t")
        #expect(chat.running.isEmpty)
        #expect(await eventually { agent.cancelled == 1 })
        #expect(try store.messages(threadID: "t").last?.text == "Half a")

        chat.send("Again", in: "t")
        #expect(await eventually { agent.turns.count == 2 })
        agent.turns[0].out.yield(.text("late"))
        try? await Task.sleep(for: .milliseconds(100))
        #expect(chat.messages(in: "t").map(\.text) == ["Go", "Half a", "Again"])
        #expect(chat.running == ["t"])
    }

    @Test func anErrorIsShownAndTryAgainReplacesIt() async throws {
        let chat = chatApp(store, [agent]).chat
        chat.send("Go", in: "t")
        #expect(await eventually { agent.turns.count == 1 })
        agent.turns[0].out.finish(throwing: ShellError(.signInExpired, "Signed out.", recovery: "Sign in again."))
        #expect(await eventually { chat.running.isEmpty })
        #expect(chat.messages(in: "t").last?.text == "Signed out. Sign in again.")
        #expect(chat.messages(in: "t").last?.errorKind == .signInExpired)

        chat.retry("t")
        #expect(await eventually { agent.turns.count == 2 })
        #expect(agent.turns[1].request.prompt == "Go")
        #expect(agent.turns[1].request.history.isEmpty)
        agent.turns[1].out.yield(.text("Done")); agent.turns[1].out.finish()
        #expect(await eventually { chat.running.isEmpty })
        #expect(roles(chat, "t") == [.user, .assistant])
        #expect(try store.messages(threadID: "t").map(\.role) == [.user, .assistant], "the error is really gone")
    }

    @Test func draftsStayWithTheirChatAndSurviveARelaunch() async throws {
        let chat = chatApp(store, [agent]).chat
        chat.setDraft("one", for: "a"); chat.setDraft("two", for: "b")
        #expect(chat.draft(for: "a") == "one")
        #expect(await eventually { (try? store.data(forKey: "chat.drafts")) ?? nil != nil })
        let later = chatApp(store, [agent]).chat
        #expect(later.draft(for: "b") == "two")
        // A window without a chat picks up an unsent one.
        let window = WindowModel()
        later.open(in: window)
        #expect(["a", "b"].contains(window.threadID))
    }

    @Test func anotherAgentTakesOverWithTheEarlierMessages() async throws {
        let codex = ChatTestRuntime("codex", name: "Codex"), missing = ChatTestRuntime("key", state: .notInstalled)
        try store.save(ChatThread(id: "t", title: "T", runtimeID: "claude", runtimeSession: "s1"))
        try store.save(ChatMessage(threadID: "t", role: .user, text: "Hello"))
        let model = chatApp(store, [agent, codex, missing]), chat = model.chat
        chat.choose("codex", for: "t")
        #expect(model.settings.agentRuntime == "codex")
        chat.send("Go on", in: "t")
        #expect(await eventually { codex.turns.count == 1 })
        #expect(codex.turns[0].request.session == nil)
        #expect(codex.turns[0].request.history.map(\.text) == ["Hello"])

        chat.setDraft("x", for: "new")
        chat.choose("key", for: "new")
        await chat.refreshStatuses()
        #expect(!chat.canSend("new"), "not installed")
        #expect(chat.runtime(for: "t")?.id == "codex")
    }

    @Test func anUnavailableAgentBlocksSend() async throws {
        let off = ChatTestRuntime("apple", name: "Apple Intelligence", state: .unavailable(reason: "It is turned off."))
        let chat = chatApp(store, [agent, off]).chat
        chat.setDraft("x", for: "t")
        await chat.refreshStatuses()
        #expect(chat.canSend("t"), "the other agent works as before")
        chat.choose("apple", for: "t")
        #expect(!chat.canSend("t"))
    }

    /// The title of a chat whose first turn just ended.
    private func title(_ assistant: FakeAssistant?, on: Bool = true, rename: String? = nil) async throws -> String? {
        let agent = ChatTestRuntime(), model = testApp { $0.runtimes = [agent]; $0.textAssistant = assistant }, chat = model.chat
        model.settings.assistantOn = on
        chat.send("Which of my projects are waiting?", in: "t")
        #expect(await eventually { agent.turns.count == 1 })
        if let rename { chat.rename("t", to: rename) }
        agent.turns[0].out.yield(.text("Two.")); agent.turns[0].out.finish()
        #expect(await eventually { chat.running.isEmpty })
        try await Task.sleep(for: .milliseconds(100))
        return chat.thread("t")?.title
    }

    @Test func theFirstAnswerGivesTheChatAName() async throws {
        let asked = "Which of my projects are waiting?"
        #expect(try await title(FakeAssistant(title: "Waiting projects")) == "Waiting projects")
        #expect(try await title(FakeAssistant(title: "Waiting projects"), rename: "Mine") == "Mine")
        #expect(try await title(FakeAssistant(title: "Waiting projects"), on: false) == asked)
        #expect(try await title(FakeAssistant(title: nil)) == asked)
        #expect(try await title(nil) == asked)
    }

    @Test func deleteCanBeUndoneAndRenameSticks() async throws {
        try store.save(ChatThread(id: "t", title: "Old", runtimeID: "claude"))
        try store.save(ChatMessage(threadID: "t", role: .user, text: "The budget question"))
        let chat = chatApp(store, [agent]).chat, window = WindowModel(threadID: "t")
        chat.rename("t", to: "  New  "); chat.rename("t", to: "  ")
        #expect(try store.threads().first?.title == "New")
        #expect(await chat.search("BUDGET") == ["t"])
        #expect(await chat.search("nothing like it").isEmpty)

        chat.delete("t", in: window)
        #expect(try store.threads().isEmpty && chat.threads.isEmpty && window.threadID != "t")
        window.toast?.action?()
        #expect(chat.thread("t")?.title == "New")
        #expect(chat.messages(in: "t").map(\.text) == ["The budget question"])
        #expect(window.threadID == "t")
    }

    @Test func undoInTheMessageLeavesNoStepBehind() throws {
        try store.save(ChatThread(id: "t", title: "Plan", runtimeID: "claude"))
        let chat = chatApp(store, [agent]).chat, window = WindowModel(threadID: "t")
        let host = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false; window.window = host
        let undo = try #require(window.undoManager)
        undo.groupsByEvent = false
        func act(_ work: () -> Void) { undo.beginUndoGrouping(); work(); undo.endUndoGrouping() }
        act { chat.delete("t", in: window) }
        #expect(undo.canUndo && chat.thread("t") == nil)
        window.toast?.action?()
        #expect(chat.thread("t") != nil && !undo.canUndo)
        undo.redo()
        #expect(chat.thread("t") == nil)

        // With another step on top the chat still comes back, and its old step then does nothing.
        act { undo.registerUndo(withTarget: host) { _ in } }
        window.toast?.action?()
        chat.rename("t", to: "Newer")
        undo.undo(); undo.undo()
        #expect(chat.thread("t")?.title == "Newer" && !undo.canUndo)
    }

    @Test func deletingAllDataEndsRunningChats() async throws {
        let chat = chatApp(store, [agent]).chat
        chat.send("Go", in: "t")
        #expect(await eventually { agent.turns.count == 1 })
        try store.deleteThread(id: "t")
        #expect(await eventually { chat.running.isEmpty && chat.threads.isEmpty })
        #expect(await eventually { agent.cancelled == 1 })
    }

    // MARK: Approvals

    private func ask(_ id: String, in threadID: String? = "t") throws {
        try store.save(Approval(id: id, tool: "sync_connection", summary: "Sync Example CRM.", arguments: ["full": false],
                                requestedBy: threadID == nil ? "Codex" : "Chat", threadID: threadID))
    }

    /// Runs one turn that asks for a change and ends while it still waits.
    private func turnThatAsks(_ chat: ChatController, _ id: String) async throws {
        chat.send("Sync it", in: "t")
        #expect(await eventually { agent.turns.count == 1 })
        agent.turns[0].out.yield(.toolStarted(name: "mcp__starter__sync_connection"))
        try ask(id)
        agent.turns[0].out.yield(.toolFinished(name: "mcp__starter__sync_connection", failed: false))
        agent.turns[0].out.yield(.text("Waiting for you.")); agent.turns[0].out.finish()
        #expect(await eventually { chat.running.isEmpty })
    }

    @Test(arguments: [true, false]) func aLateDecisionContinuesTheChatOnce(approve: Bool) async throws {
        let model = chatApp(store, [agent]), chat = model.chat
        try await turnThatAsks(chat, "D1")
        #expect(chat.approvals(for: "t").map(\.id) == ["D1"])
        #expect(chat.approvals(for: "other").isEmpty)

        #expect(model.decide("D1", approve: approve))
        #expect(await eventually { agent.turns.count == 2 })
        #expect(agent.turns[1].request.prompt.contains("D1"))
        #expect(agent.turns[1].request.prompt.contains(approve ? "approved" : "rejected"))
        // The agent needs the tool and the id; the chat shows only what a person would say.
        #expect(agent.turns[1].request.prompt.contains("sync_connection") == approve)
        let shown = try #require(chat.messages(in: "t").last { $0.role == .user }).text
        #expect(!shown.contains("D1") && !shown.contains("sync_connection") && shown.contains(approve ? "approved" : "rejected"))
        if approve { #expect(try store.consume(approvalID: "D1", tool: "sync_connection", arguments: ["full": false])) }
        agent.turns[1].out.finish()
        #expect(await eventually { chat.running.isEmpty })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(agent.turns.count == 2)

        // Nor after a relaunch.
        let later = chatApp(store, [agent]).chat
        try store.save(Approval(id: "X", tool: "x", summary: "", arguments: [:], requestedBy: "Codex"))
        try? await Task.sleep(for: .milliseconds(100))
        #expect(agent.turns.count == 2 && later.running.isEmpty)
    }

    /// Asking again after the approved change was made must not make it twice, also when an earlier request read the same.
    @Test func tryAgainSaysThatTheChangeWasAlreadyMade() async throws {
        let model = chatApp(store, [agent]), chat = model.chat
        try await turnThatAsks(chat, "D1")
        #expect(model.decide("D1", approve: true))
        #expect(await eventually { agent.turns.count == 2 })
        #expect(try store.consume(approvalID: "D1", tool: "sync_connection", arguments: ["full": false]))
        agent.turns[1].out.finish(throwing: ShellError(.offline, "Offline."))
        #expect(await eventually { chat.running.isEmpty })
        #expect(await eventually { chat.approvals(for: "t").first?.state == .used })
        chat.retry("t")
        #expect(await eventually { agent.turns.count == 3 })
        let again = agent.turns[2].request.prompt
        #expect(again.contains("D1 was already made") && !again.contains("Call sync_connection"))

        // A new request with the same words gets its own decision, not that of the old one.
        try ask("D2")
        agent.turns[2].out.finish()
        #expect(await eventually { chat.running.isEmpty && chat.approvals(for: "t").contains { $0.id == "D2" } })
        #expect(model.decide("D2", approve: true))
        #expect(await eventually { agent.turns.count == 4 })
        let next = agent.turns[3].request
        #expect(next.prompt.contains("decision_id D2") && !next.prompt.contains("D1"))
        agent.turns[3].out.finish()
    }

    @Test func aDecisionTheAgentUsedInItsTurnNeedsNoMessage() async throws {
        let model = chatApp(store, [agent]), chat = model.chat
        chat.send("Sync it", in: "t")
        #expect(await eventually { agent.turns.count == 1 })
        try ask("D1")
        #expect(await eventually { !chat.approvals(for: "t").isEmpty })
        model.decide("D1", approve: true)
        #expect(try store.consume(approvalID: "D1", tool: "sync_connection", arguments: ["full": false]))
        agent.turns[0].out.finish()
        #expect(await eventually { chat.running.isEmpty })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(agent.turns.count == 1)
        #expect(chat.approvals(for: "t").first?.state == .used)
    }

    @Test func aRejectionTheWaitingAgentHeardIsNotRepeated() async throws {
        let model = chatApp(store, [agent]), chat = model.chat
        chat.send("Sync it", in: "t")
        #expect(await eventually { agent.turns.count == 1 })
        agent.turns[0].out.yield(.toolStarted(name: "sync_connection"))
        try ask("D1")
        #expect(await eventually { !chat.approvals(for: "t").isEmpty && !chat.runningTools.isEmpty })
        model.decide("D1", approve: false)
        agent.turns[0].out.yield(.toolFinished(name: "sync_connection", failed: true))
        agent.turns[0].out.yield(.text("Understood.")); agent.turns[0].out.finish()
        #expect(await eventually { chat.running.isEmpty })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(agent.turns.count == 1)
    }

    @Test(arguments: [true, false]) func stopEndsItsRequestsAndDoesNotStartAgain(decidedBefore: Bool) async throws {
        let model = chatApp(store, [agent]), chat = model.chat
        chat.send("Sync it", in: "t")
        #expect(await eventually { agent.turns.count == 1 })
        try ask("D1")
        #expect(await eventually { !chat.approvals(for: "t").isEmpty })
        if decidedBefore { model.decide("D1", approve: true) }
        chat.stop("t")
        try? await Task.sleep(for: .milliseconds(100))
        #expect(agent.turns.count == 1 && chat.running.isEmpty)
        #expect(try store.approval(id: "D1")?.state == (decidedBefore ? .approved : .expired))
    }

    @Test func aRequestFromAnotherToolShowsButStartsNothing() async throws {
        let model = chatApp(store, [agent]), chat = model.chat
        model.start()
        try ask("E1", in: nil)
        #expect(await eventually { model.pendingApprovals.count == 1 })
        #expect(chat.approvals(for: "t").map(\.id) == ["E1"])
        model.decide("E1", approve: true)
        try? await Task.sleep(for: .milliseconds(100))
        #expect(chat.approvals(for: "t").isEmpty && agent.turns.isEmpty)
        model.stop()
    }

    @Test func eachRequestShowsInTheChatThatAsked() async throws {
        let chat = chatApp(store, [agent]).chat
        chat.send("One", in: "t"); chat.send("Two", in: "u")
        #expect(await eventually { agent.turns.count == 2 })
        try ask("D1", in: "u"); try ask("D2")
        #expect(await eventually { chat.approvals(for: "u").map(\.id) == ["D1"] && chat.approvals(for: "t").map(\.id) == ["D2"] })
    }

    /// The agent stopped waiting: nobody rejected anything, so nobody is told so.
    @Test func aWithdrawnRequestIsNotCalledRejected() async throws {
        let chat = chatApp(store, [agent]).chat
        try await turnThatAsks(chat, "D1")
        try store.withdraw(approvalID: "D1")
        #expect(await eventually { chat.approvals(for: "t").first?.wasWithdrawn == true })
        try? await Task.sleep(for: .milliseconds(100))
        #expect(agent.turns.count == 1 && chat.running.isEmpty)
    }

    // MARK: Small rules

    @Test func toolNamesReadAsWords() {
        #expect(ToolLine("mcp__starter__list_projects").title == "List projects")
        #expect(ToolLine("starter.run_query").name == "run_query")
        #expect(ToolLine("Bash").title == "Bash")
    }

    @Test func titlesAreShort() {
        let title = ChatController.title(from: String(repeating: "word ", count: 30))
        #expect(title.count <= 49 && title.hasSuffix("word…"))
    }

    @Test func scrollingUpStopsFollowing() {
        let end = ChatScrollPosition(contentHeight: 1000, containerHeight: 400, offset: 600)
        var grown = end; grown.contentHeight = 1300
        #expect(grown.follows(after: end, wasFollowing: true), "a long addition keeps following")
        var up = end; up.offset = 400
        #expect(!up.follows(after: end, wasFollowing: true))
        var upGrown = up; upGrown.contentHeight = 1500
        #expect(!upGrown.follows(after: up, wasFollowing: false))
        #expect(end.follows(after: up, wasFollowing: false), "back at the end")
    }

    @Test func onlySafeLinksCanBeClicked() {
        let text = ChatMarkdownView.inline("[a](https://example.com) [b](file:///etc/passwd) [c](starter://home)", linkSchemes: ["https", "starter"])
        #expect(text.runs.compactMap(\.link).map(\.scheme) == ["https", "starter"])
    }

    // MARK: Connections

    @Test func syncAsksTheManagerAndAnErrorIsShown() async throws {
        let secrets = InMemorySecrets(), manager = FakeConnections(store: store, secrets: secrets)
        let good = try await manager.connect(connectorID: "example", token: "good")
        let model = chatApp(store, [], connections: manager), window = WindowModel()
        model.syncNow(good, in: window)
        #expect(await eventually { (try? store.connections())?.first?.lastSyncedAt != nil })
        try secrets.set(FakeConnector.badToken, for: SecretKey.connection(good.id))
        model.syncNow(good, in: window)
        #expect(await eventually { window.toast?.text == "Example CRM did not accept this key." })
    }

    @Test func aCardFindsItsOwnSync() async {
        let model = chatApp(store, [])
        model.jobs.run("Sync Example CRM", request: "sync:shop") { _ in try await Task.sleep(for: .seconds(60)); return "" }
        #expect(await eventually { model.syncJob(Sample.connections[1]) != nil })
        #expect(model.syncJob(Sample.connections[0]) == nil)
        model.jobs.running.forEach { model.jobs.cancel($0.id) }
    }

    @Test func readAndWriteIsOfferedOnlyWhenAToolCanWrite() {
        let reads = chatApp(store, []), writer = AgentTool(name: "send", description: "", inputSchema: [:], changesData: true, writesToService: true) { _, _ in .null }
        let writes = testApp(store) { $0.tools = ToolRunner(tools: [writer], store: InMemoryStore()) }
        var crm = Sample.connections[0]
        crm.agentAccess = .readWrite
        #expect(!reads.canWriteToServices && reads.shownAccess(crm) == .read)
        #expect(writes.canWriteToServices && writes.shownAccess(crm) == .readWrite)
        crm.agentAccess = .off
        #expect(reads.shownAccess(crm) == .off)
    }

    /// The manager holds a lock against a sync that ends at the same moment, so the page never saves the connection itself.
    @Test func agentAccessIsChangedByTheManager() async throws {
        let managed = InMemoryStore(), manager = FakeConnections(store: managed), crm = try await manager.connect(connectorID: "example", token: "good")
        let model = chatApp(store, [], connections: manager), window = WindowModel()
        model.setAccess(.off, for: crm, in: window)
        #expect(try managed.connections().map(\.agentAccess) == [.off] && store.connections().isEmpty && window.toast == nil)
        var off = crm
        off.agentAccess = .off
        model.disconnect(off, name: "Example CRM", in: window)
        #expect(window.toast?.text.contains("hidden from AI tools") == true)
        window.toast = nil
        await model.finishBeforeQuitting()
        model.setAccess(.read, for: crm, in: window)
        #expect(try window.toast != nil && managed.connections().isEmpty)
    }

    @Test func disconnectingIsAStepOfEditUndo() async throws {
        let manager = FakeConnections(store: store), crm = try await manager.connect(connectorID: "example", token: "good")
        let model = chatApp(store, [], connections: manager), window = WindowModel()
        let host = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false; window.window = host
        let undo = try #require(window.undoManager)
        undo.groupsByEvent = false
        func disconnect() { undo.beginUndoGrouping(); model.disconnect(crm, name: "Example CRM", in: window); undo.endUndoGrouping() }
        model.start()
        defer { model.stop() }
        disconnect()
        #expect(undo.canUndo && undo.undoActionName == "Disconnect")
        undo.undo()
        #expect(window.toast == nil && model.connections.map(\.id) == [crm.id] && !undo.canUndo && !undo.canRedo)
        await model.finishBeforeQuitting()
        #expect(try store.connections().count == 1)

        // Once it is carried out, there is nothing left to undo.
        disconnect()
        window.toast = nil
        await model.finishBeforeQuitting()
        #expect(try !undo.canUndo && store.connections().isEmpty)
    }

    @Test func disconnectingCanBeUndoneUntilTheToastGoes() async throws {
        let manager = FakeConnections(store: store), crm = try await manager.connect(connectorID: "example", token: "good")
        let model = chatApp(store, [], connections: manager), window = WindowModel()
        model.start()
        model.disconnect(crm, name: "Example CRM", in: window)
        #expect(try model.connections.isEmpty && store.connections().count == 1, "off the screen, not deleted")
        window.toast?.action?(); window.toast = nil
        #expect(model.connections.map(\.id) == [crm.id])
        await model.finishBeforeQuitting()
        #expect(try store.connections().count == 1)

        // Closing the window or quitting ends the toast, and quitting waits for the rest.
        model.disconnect(crm, name: "Example CRM", in: window)
        window.toast = nil
        await model.finishBeforeQuitting()
        #expect(try store.connections().isEmpty && model.connections.isEmpty && model.leaving.isEmpty)
        model.stop()
    }
}
