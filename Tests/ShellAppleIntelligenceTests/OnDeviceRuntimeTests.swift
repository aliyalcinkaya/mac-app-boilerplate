import Foundation
import FoundationModels
import ShellCore
import ShellTesting
import Synchronization
import Testing
@testable import ShellAppleIntelligence

private let tooLong = LanguageModelSession.GenerationError.exceededContextWindowSize(.init(debugDescription: "too long"))

@Suite(.enabled("needs Apple Intelligence") { SystemModel().problem == nil }, .timeLimit(.minutes(2))) struct OnDeviceRuntimeTests {
    let store = InMemoryStore()
    let saved = Counter()
    let pages = Shared(["Short": "Two words", "Long": String(repeating: "word ", count: 2000), "Fits": String(repeating: "word ", count: 100)])

    final class Shared: Sendable {
        private let value: Mutex<[String: String]>
        init(_ value: [String: String]) { self.value = Mutex(value) }
        func withLock<R: Sendable>(_ body: (inout sending [String: String]) -> sending R) -> R { value.withLock(body) }
    }

    final class Counter: Sendable {
        private let count = Mutex(0)
        func add() { count.withLock { $0 += 1 } }
        var value: Int { count.withLock { $0 } }
    }

    private var tools: [AgentTool] {
        [
            AgentTool(name: "list_items", description: "Lists items.", inputSchema: ["type": "object", "properties": ["search": ["type": "string"]]], changesData: false) { arguments, _ in
                ["total": 300, "search": arguments["search"] ?? "none", "items": .array((1...100).map { ["id": .number(Double($0)), "name": .string("Item \($0)")] })]
            },
            AgentTool(name: "save_item", description: "Saves an item.", inputSchema: ["type": "object", "properties": ["name": ["type": "string"]], "required": ["name"]],
                      changesData: true, summary: { "Add “\($0["name"]?.stringValue ?? "")”" }) { [saved] _, _ in saved.add(); return ["ok": true] },
            // Another app's words: a "page" with a "body", found by its name.
            AgentTool(name: "read_page", description: "Reads a page.", inputSchema: ["type": "object", "properties": ["name": ["type": "string"]]], changesData: false) { [pages] arguments, _ in
                let name = arguments["name"]?.stringValue ?? ""
                return ["page": ["uuid": .string("id of \(name)"), "title": .string(name), "stage": "open", "body": .string(pages.withLock { $0[name] ?? "" })]]
            },
            AgentTool(name: "write_page", description: "Writes a page.", inputSchema: ["type": "object", "properties": [
                "page_id": ["type": "string"], "content": ["type": "string"], "title": ["type": "string"], "stage": ["type": "string", "enum": ["open", "closed"]],
            ]], changesData: true) { [saved] _, _ in saved.add(); return ["ok": true] },
            AgentTool(name: "fail", description: "Fails.", inputSchema: ["type": "object", "properties": [:]], changesData: false) { _, _ in
                throw ShellError(.notFound, "There is no item with this id.", recovery: "List them first.")
            },
        ]
    }

    private func runtime(_ model: FakeModel, only: [String]? = nil) -> OnDeviceRuntime {
        OnDeviceRuntime(tools: ToolRunner(tools: tools, store: store), store: store, only: only, model: model)
    }

    private func send(_ model: FakeModel, _ prompt: String = "Hello", history: [ChatMessage] = []) async -> (events: [AgentEvent], error: ShellError?) {
        var events: [AgentEvent] = []
        do {
            for try await event in runtime(model).send(AgentRequest(prompt: prompt, history: history, systemPrompt: "Help with items.", threadID: "t")) { events.append(event) }
            return (events, nil)
        } catch { return (events, error as? ShellError ?? ShellError(.failed, "\(error)")) }
    }

    /// Answers the next request, as the person would on its card.
    private func decide(_ approve: Bool) async throws {
        for _ in 0..<2000 {
            if let waiting = try store.approvals(state: .pending).first { try store.decide(approvalID: waiting.id, approve: approve); return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Nothing asked for approval.")
    }

    @Test func sendsOnlyWhatIsNew() async {
        let model = FakeModel({ _, say in say("Hel"); say("Hello"); say("Hello Sam") })
        #expect(await send(model).events == [.text("Hel"), .text("lo"), .text(" Sam"), .finished])
    }

    @Test func offersNoToolsWhenNoneAreWanted() async throws {
        let model = FakeModel({ _, say in say("SELECT 1") })
        for try await _ in runtime(model).send(AgentRequest(prompt: "One", systemPrompt: "Only SQL.", usesTools: false)) {}
        #expect(model.requests.count == 1 && model.requests[0].tools.isEmpty)
    }

    @Test func waitsWhenTheModelTakesTextBack() async {
        let again = FakeModel({ _, say in say("One two"); say("One"); say("One two three") })
        #expect(await send(again).events == [.text("One two"), .text(" three"), .finished])
        let changed = FakeModel({ _, say in say("One two"); say("Three four") })
        #expect(await send(changed).events == [.text("One two"), .text("\n\nThree four"), .finished])
    }

    @Test(arguments: [["Careful ⚠", "Careful ⚠️", "Careful ⚠️ it rains"], ["To 🇫", "To 🇫🇷", "To 🇫🇷!"], ["Hi 👋", "Hi 👋🏽", "Hi 👋🏽 Sam"], ["1", "1️⃣", "1️⃣ first"], ["Caf\u{FFFD}", "Café", "Café au lait"]])
    func aCharacterCanGrow(_ snapshots: [String]) {
        var reply = GrowingText(), text = ""
        for snapshot in snapshots { text += reply.add(snapshot) }
        text += reply.finish()
        #expect(text.unicodeScalars.elementsEqual(snapshots.last!.unicodeScalars))
    }

    @Test func whatWasHeldBackIsShownBeforeAnError() async {
        let model = FakeModel({ _, say in say("One"); say("Two three"); throw tooLong })
        let (events, error) = await send(model)
        #expect(events == [.text("One"), .text("\n\nTwo three")] && error?.message.hasPrefix("The answer got too long") == true)
        #expect(model.requests.count == 1)
    }

    @Test func aToolRunsAndItsResultSaysWhatWasLeftOut() async {
        let model = FakeModel({ request, say in
            let result = try await request.call("list_items", #"{"search":null}"#)
            #expect(result.contains("Item 10") && !result.contains("Item 11"))
            #expect(result.contains("Left out: 90 of the 100 items."))
            #expect(result.contains(#""search":"none""#))
            say("You have 300 items.")
        })
        #expect(await send(model).events == [.toolStarted(name: "list_items"), .toolFinished(name: "list_items", failed: false), .text("You have 300 items."), .finished])
    }

    @Test func aProblemInAToolIsTextForTheModel() async {
        let model = FakeModel({ request, say in say(try await request.call("fail")) })
        #expect(await send(model).events == [.toolStarted(name: "fail"), .toolFinished(name: "fail", failed: true),
                                             .text("There is no item with this id. List them first."), .finished])
    }

    @Test func aChangeWaitsForApproval() async throws {
        let model = FakeModel({ request, say in say(try await request.call("save_item", #"{"name":"Tea"}"#)) })
        async let result = send(model)
        try await decide(true)
        #expect(await result.events == [.toolStarted(name: "save_item"), .toolFinished(name: "save_item", failed: false), .text(#"{"ok":true}"#), .finished])
        #expect(saved.value == 1)
        let approval = try #require(try store.approvals(state: nil).first)
        #expect(approval.state == .used && approval.summary == "Add “Tea”" && approval.threadID == "t" && approval.requestedBy == "Chat")
    }

    @Test func aRefusedChangeIsNotMade() async throws {
        let model = FakeModel({ request, say in say(try await request.call("save_item", #"{"name":"Tea"}"#)) })
        async let result = send(model)
        try await decide(false)
        let (events, _) = await result
        #expect(events.contains(.toolFinished(name: "save_item", failed: true)) && events.contains { if case .text(let text) = $0 { text.contains("rejected") } else { false } })
        #expect(saved.value == 0)
    }

    @Test func stopDuringAnApprovalClosesTheRequest() async throws {
        let model = FakeModel({ request, say in say(try await request.call("save_item", #"{"name":"Tea"}"#)) })
        let task = Task { await send(model) }
        while try store.approvals(state: .pending).isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        task.cancel()
        _ = await task.value
        while try !store.approvals(state: .pending).isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        #expect(try store.approvals(state: nil).map(\.state) == [.expired])
        #expect(saved.value == 0)
    }

    @Test func anApprovalFromAnEndedTurnRunsExactlyWhatWasApproved() async throws {
        var approval = Approval(tool: "save_item", summary: "Add “Tea”", arguments: ["name": "Tea"], requestedBy: "Chat", threadID: "t")
        try store.save(approval); approval = try store.decide(approvalID: approval.id, approve: true)
        let prompt = "I approved this change: Add “Tea”\n\nCall save_item again with the same arguments and decision_id \(approval.id)."
        let model = FakeModel({ _, say in say("Done.") }, { _, say in say("Done.") })
        #expect(await send(model, prompt).events == [.toolStarted(name: "save_item"), .toolFinished(name: "save_item", failed: false), .text("Done."), .finished])
        #expect(saved.value == 1)
        #expect(model.requests[0].prompt == "I approved this change: Add “Tea”\n\nThe change is made. The result: {\"ok\":true}")
        // Once only.
        _ = await send(model, prompt)
        #expect(saved.value == 1)
        #expect(model.requests[1].prompt == "I approved this change: Add “Tea”\n\nThis change was already made. Do not make it again.")
        // Also when the model asks for it once more.
        let again = FakeModel({ request, say in say(try await request.call("save_item", #"{"name":"Tea"}"#)) })
        #expect(await send(again, prompt).events.contains(.text("You called this before and have its result. Answer now.")))
        #expect(try store.approvals(state: nil).count == 1)
        // Another chat's approval is none of this one's business.
        let other = Approval(tool: "save_item", summary: "Add “Milk”", arguments: ["name": "Milk"], requestedBy: "Chat", threadID: "other")
        try store.save(other); try store.decide(approvalID: other.id, approve: true)
        _ = await send(FakeModel({ _, say in say("No.") }), "Call save_item again with the same arguments and decision_id \(other.id).")
        #expect(saved.value == 1)
    }

    @Test func aRejectedChangeSaysSo() async throws {
        let approval = Approval(tool: "save_item", summary: "Add “Tea”", arguments: ["name": "Tea"], requestedBy: "Chat", threadID: "t")
        try store.save(approval); try store.decide(approvalID: approval.id, approve: false)
        let model = FakeModel({ _, say in say("All right.") })
        _ = await send(model, "I rejected this change: Add “Tea”\n\nDo not make the change with decision_id \(approval.id).")
        #expect(model.requests[0].prompt == "I rejected this change: Add “Tea”\n\nThe person rejected it. Do not make it.")
    }

    @Test func stopHoldsBetweenApprovedChanges() async throws {
        let first = Approval(tool: "stop", summary: "Stop", arguments: [:], requestedBy: "Chat", threadID: "t")
        let second = Approval(tool: "save_item", summary: "Add “Tea”", arguments: ["name": "Tea"], requestedBy: "Chat", threadID: "t")
        for approval in [first, second] { try store.save(approval); try store.decide(approvalID: approval.id, approve: true) }
        let stop = AgentTool(name: "stop", description: "The person presses Stop.", inputSchema: ["type": "object"], changesData: true) { _, _ in
            withUnsafeCurrentTask { $0?.cancel() }
            return ["ok": true]
        }
        let model = FakeModel({ _, say in say("Done.") }), runner = ToolRunner(tools: tools + [stop], store: store)
        let prompt = [first, second].map { "Call \($0.tool) again with the same arguments and decision_id \($0.id)." }.joined(separator: "\n\n")
        await #expect(throws: CancellationError.self) {
            for try await _ in OnDeviceRuntime(tools: runner, store: store, model: model).send(AgentRequest(prompt: prompt, threadID: "t")) {}
        }
        #expect(saved.value == 0 && model.requests.isEmpty)
        #expect(try store.approval(id: second.id)?.state == .approved)
    }

    // MARK: Texts the model has only in part

    @Test func aTextSeenInPartIsNeverWrittenBack() async throws {
        let model = FakeModel({ request, say in
            let long = try await request.call("read_page", #"{"name":"Long"}"#)
            #expect(long.contains("left out"))
            for change in [#"{"page_id":"id of Long","content":"word word and a line"}"#, #"{"page_id":"id of Long","content":""}"#, #"{"page_id":"id of Long","content":"x","stage":"closed"}"#] {
                let answer = try await request.call("write_page", change)
                #expect(answer.hasPrefix("Nothing was changed."))
            }
            say("It is too long.")
        }, { request, say in
            // The next answer can still quote the cut text.
            say(try await request.call("write_page", #"{"page_id":"id of Long","content":"word word"}"#))
        })
        #expect(await send(model).events.contains(.toolFinished(name: "write_page", failed: true)))
        #expect(await send(model).events.contains { if case .text(let text) = $0 { text.hasPrefix("Nothing was changed.") } else { false } })
        #expect(try store.approvals(state: nil).isEmpty && saved.value == 0)
        // Another chat never saw it.
        #expect(try PartlySeenStore(store).load("other") == PartlySeen())
    }

    @Test func otherFieldsAndOtherRecordsCanStillChange() async throws {
        let model = FakeModel({ request, say in
            _ = try await request.call("read_page", #"{"name":"Long"}"#)
            let closed = try await request.call("write_page", #"{"page_id":"id of Long","stage":"closed","title":"Longer"}"#)
            #expect(closed == #"{"ok":true}"#)
            let new = try await request.call("write_page", #"{"title":"Long","content":"A new page"}"#)
            #expect(new == #"{"ok":true}"#)
            _ = try await request.call("read_page", #"{"name":"Short"}"#)
            let short = try await request.call("write_page", #"{"page_id":"id of Short","content":"Three words now"}"#)
            #expect(short == #"{"ok":true}"#)
            say("Done.")
        })
        async let result = send(model)
        for _ in 0..<3 { try await decide(true) }
        #expect(await result.error == nil)
        #expect(saved.value == 3)
    }

    /// Asked for by its id and inside a wrapper, or as it is: the same fields may change, now and in the next answer.
    @Test func aWrapperIsNotARecord() throws {
        let write = try #require(tools.first { $0.name == "write_page" }), page: JSONValue = ["uuid": "p", "title": "Long", "body": "one two", "stage": "open"]
        let cut: JSONValue = ["uuid": "p", "title": "Long", "body": "one", "stage": "open"]
        for (value, shown) in [(["page": page], ["page": cut]), (page, cut)] as [(JSONValue, JSONValue)] {
            let records = PartlySeen.records(in: value, shown: shown, arguments: ["page_id": "p"])
            for records in [records, records.map { PartlySeen.later($0, in: value) }] {
                var seen = PartlySeen(); seen.add(records)
                #expect(!seen.forbids(["page_id": "p", "title": "Longer"], of: write))
                #expect(seen.forbids(["page_id": "p", "content": "one"], of: write))
            }
        }
    }

    @Test func aLongTextIsReadAgainBeforeItIsReplacedInALaterAnswer() async throws {
        let change = #"{"page_id":"id of Fits","content":"All of it, and a line"}"#
        let model = FakeModel({ request, say in
            let fits = try await request.call("read_page", #"{"name":"Fits"}"#)
            #expect(!fits.contains("left out"))
            say("Here it is.")
        }, { request, say in
            #expect(try await request.call("write_page", change).contains("Read it first"))
            _ = try await request.call("read_page", #"{"name":"Fits"}"#)
            say(try await request.call("write_page", change))
        })
        _ = await send(model)
        async let result = send(model)
        try await decide(true)
        #expect(await result.events.contains(.text(#"{"ok":true}"#)))
        #expect(saved.value == 1)
    }

    // MARK: The small context

    private func turn(_ role: ChatMessage.Role, _ text: String) -> ChatMessage { ChatMessage(threadID: "t", role: role, text: text) }

    @Test func aShortChatIsSentWhole() async {
        let model = FakeModel({ _, say in say("Sam.") })
        _ = await send(model, "What is my name?", history: [turn(.user, "I am Sam"), turn(.tool, "list_items"), turn(.assistant, "Hello Sam"), turn(.error, "Offline")])
        #expect(model.requests[0].turns == ["user: I am Sam", "assistant: Hello Sam"])
        #expect(model.requests[0].system.hasPrefix("Help with items.\nToday is ") && !model.requests[0].system.contains("left out"))
    }

    @Test func aLongChatKeepsItsNewestTurns() async {
        let model = FakeModel({ _, say in say("Yes.") })
        let history = (0..<40).map { turn($0.isMultiple(of: 2) ? .user : .assistant, "\($0) " + String(repeating: "word ", count: 80)) }
        #expect(await send(model, history: history).error == nil)
        let request = model.requests[0]
        #expect(request.turns.last?.hasPrefix("assistant: 39 ") == true && request.turns.count > 5 && request.turns.count < 40)
        #expect(request.system.contains("Earlier parts of this chat were left out."))
        let all = request.turns.reduce(0) { $0 + $1.count / 4 } + request.system.count / 4 + 3 * 90
        #expect(all < 4096 - ContextBudget.answer - ContextBudget.results)
    }

    @Test func aLongAnswerKeepsItsQuestion() async {
        let model = FakeModel({ _, say in say("Yes.") })
        _ = await send(model, history: [turn(.user, "Tell me about rivers"), turn(.assistant, String(repeating: "word ", count: 5000))])
        #expect(model.requests[0].turns.first == "user: Tell me about rivers" && model.requests[0].turns.last?.hasSuffix("…") == true)
        #expect(model.requests[0].system.contains("left out"))
    }

    @Test func aMessageThatCannotFitIsRefusedBeforeItIsSent() async {
        let model = FakeModel()
        #expect(await send(model, String(repeating: "word ", count: 4000)).error?.message == "This message is too long for Apple Intelligence.")
        #expect(model.requests.isEmpty)
    }

    @Test func toolsThatDoNotFitAreLeftOutFromTheEnd() async throws {
        let model = FakeModel(contextSize: 1500 + 200, { _, say in say("Yes.") }), small = FakeModel(contextSize: 600, { _, say in say("Yes.") })
        _ = await send(model)
        #expect(model.requests[0].tools.map(\.name) == ["list_items", "save_item", "read_page", "write_page", "fail"])
        #expect(await send(small).error != nil)
        let chosen = FakeModel({ _, say in say("Yes.") })
        for try await _ in runtime(chosen, only: ["fail", "list_items", "no_such_tool"]).send(AgentRequest(prompt: "Hello")) {}
        #expect(chosen.requests[0].tools.map(\.name) == ["fail", "list_items"])
    }

    @Test func resultsShareTheRoomThatIsLeft() async {
        let model = FakeModel(contextSize: 1700, { request, say in
            var sizes: [Int] = []
            for i in 0..<10 { sizes.append(try await request.call("list_items", #"{"search":"\#(i)"}"#).count / 4) }
            #expect(sizes.reduce(0, +) < 1700 - ContextBudget.answer)
            #expect(sizes[0] > sizes[9])
            #expect(try await request.call("list_items").hasPrefix("No more tools"))
            #expect(try await request.call("list_items").hasPrefix("No more tools"), "a call that was refused has no result to point to")
            say("Yes.")
        })
        #expect(await send(model).error == nil)
    }

    @Test func callsAtTheSameTimeShareTheRoomToo() async {
        let model = FakeModel({ request, say in
            let sizes = try await withThrowingTaskGroup(of: Int.self) { group in
                for i in 0..<4 { group.addTask { try await request.call("read_page", #"{"name":"Long","n":\#(i)}"#).count / 4 } }
                return try await group.reduce(into: []) { $0.append($1) }
            }
            let sent = (request.system.count + request.prompt.count) / 4 + request.tools.count * 90
            #expect(sizes.reduce(sent, +) < 4096 - ContextBudget.answer, "\(sizes)")
            say("Yes.")
        })
        #expect(await send(model).error == nil)
    }

    @Test func whatWasReadBeforeAChangeCanBeReadAgain() async throws {
        let model = FakeModel({ request, say in
            _ = try await request.call("list_items")
            _ = try await request.call("save_item", #"{"name":"Tea"}"#)
            #expect(try await request.call("list_items").contains("Item 1"))
            #expect(try await request.call("save_item", #"{"name":"Tea"}"#).hasPrefix("You called this before"))
            for _ in 0..<2 { #expect(try await request.call("fail").hasPrefix("There is no item")) }
            say("Yes.")
        })
        async let result = send(model)
        try await decide(true)
        #expect(await result.error == nil)
        #expect(saved.value == 1)
    }

    @Test func theSameCallRunsOnceAndCallsWithoutEndStop() async throws {
        let model = FakeModel({ request, say in
            _ = try await request.call("list_items")
            #expect(try await request.call("list_items").hasPrefix("You called this before"))
            say("Yes.")
        })
        #expect(await send(model).events == [.toolStarted(name: "list_items"), .toolFinished(name: "list_items", failed: false), .text("Yes."), .finished])
        let endless = FakeModel({ request, _ in while true { _ = try await request.call("list_items") } })
        #expect(await send(endless).error?.message == "Apple Intelligence did not get to an answer.")
    }

    @Test func aToolThatKeepsFailingIsLeftAlone() async {
        let model = FakeModel({ request, say async throws in
            for guess in 0..<3 { #expect(try await request.call("fail", #"{"guess":\#(guess)}"#).hasPrefix("There is no item")) }
            #expect(try await request.call("fail", #"{"guess":3}"#).hasPrefix("fail did not work for this."))
            #expect(try await request.call("list_items").contains("Item 1"))
            say("Yes.")
        })
        #expect(await send(model).events.count { $0 == .toolStarted(name: "fail") } == 3)
    }

    @Test func triesOnceMoreWithTheLastQuestionOnly() async {
        let history = [turn(.user, "I am Sam"), turn(.assistant, "Hello Sam")]
        let model = FakeModel({ _, _ in throw tooLong }, { _, say in say("Yes.") })
        #expect(await send(model, history: history).events == [.text("Yes."), .finished])
        #expect(model.requests.map(\.turns.count) == [2, 0])
        let never = FakeModel({ _, _ in throw tooLong }, { _, _ in throw tooLong }, { _, say in say("Third.") })
        let error = await send(never, history: history).error
        #expect(error?.message == "This chat is too long for Apple Intelligence." && error?.recovery == "Start a new chat or choose another agent.")
        #expect(never.requests.count == 2)
    }

    @Test func neverTriesAgainAfterAChange() async throws {
        let model = FakeModel({ request, _ in _ = try await request.call("save_item", #"{"name":"Tea"}"#); throw tooLong }, { _, say in say("Second.") })
        async let result = send(model)
        try await decide(true)
        #expect(await result.error?.message == "This was done: Add “Tea”. Then the answer stopped. This chat is too long for Apple Intelligence.")
        #expect(model.requests.count == 1 && saved.value == 1)
    }

    // MARK: Problems

    @Test(arguments: [(ModelProblem.notSupported, "This Mac does not support Apple Intelligence. Choose another agent."), (.turnedOff, "Apple Intelligence is turned off. Turn it on in System Settings."),
                      (.downloading, "macOS is still getting the model ready. Try again later."), (.language, "Apple Intelligence does not support this language yet. Choose another agent.")])
    func saysWhyItCannotBeUsed(_ problem: ModelProblem, _ text: String) async {
        let model = FakeModel(problem: problem)
        guard case .unavailable(text, let settings) = await runtime(model).status() else { Issue.record("should be unavailable"); return }
        #expect((settings != nil) == (problem == .turnedOff))
        let error = await send(model).error
        #expect(error?.kind == .unavailable && error?.inFull == text && model.requests.isEmpty)
    }

    @Test func everyErrorHasItsOwnWords() async {
        typealias Old = LanguageModelSession.GenerationError
        var cases: [(any Error, String)] = [
            (tooLong, "The answer got too long"), (Old.guardrailViolation(.init(debugDescription: "")), "declined"), (Old.rateLimited(.init(debugDescription: "")), "busy"),
            (Old.concurrentRequests(.init(debugDescription: "")), "busy"), (Old.unsupportedLanguageOrLocale(.init(debugDescription: "")), "language"),
            (Old.assetsUnavailable(.init(debugDescription: "")), "getting the model ready"), (Old.decodingFailure(.init(debugDescription: "")), "could not finish"),
            (URLError(.badURL), "could not finish"),
        ]
        #if compiler(>=6.4)
        if #available(macOS 27, *) {
            cases += [
                (LanguageModelError.contextSizeExceeded(.init(contextSize: 1, tokenCount: 2, debugDescription: "")), "The answer got too long"),
                (LanguageModelError.guardrailViolation(.init(debugDescription: "")), "declined"),
                (LanguageModelError.refusal(.init(explanation: "", debugDescription: "")), "declined"), (LanguageModelError.rateLimited(.init(resetDate: nil, debugDescription: "")), "busy"),
                (LanguageModelError.timeout(.init(debugDescription: "")), "busy"), (LanguageModelError.unsupportedLanguageOrLocale(.init(languageCode: .english, debugDescription: "")), "language"),
                (LanguageModelSession.Error.concurrentRequests, "busy"), (SystemLanguageModel.Error.assetsUnavailable(.init(debugDescription: "")), "getting the model ready"),
            ]
        }
        #endif
        for (error, words) in cases {
            let failed = await send(FakeModel({ _, say in say("One"); throw error })).error
            #expect(failed?.message.contains(words) == true, "\(error) gave \(failed?.message ?? "nothing")")
        }
        #expect(await send(FakeModel({ _, _ in })).error?.message == "Apple Intelligence gave no answer.")
    }
}

struct ResultLimitTests {
    let limit = ResultLimit()

    @Test func smallResultsStayAsTheyAre() {
        let value: JSONValue = ["columns": .array((1...40).map { .string("c\($0)") }), "rows": [[1, "a"]], "truncated": false]
        #expect(limit.text(value, room: 2000) == value.canonicalText)
        #expect(limit.text("Plain", room: 2000) == "Plain")
    }

    @Test func rowsAndRecordsAreCounted() {
        let rows = limit.text(["columns": ["n"], "rows": .array((1...1000).map { [.number(Double($0))] })], room: 4000)
        #expect(rows.contains("[20]") && !rows.contains("[21]") && rows.contains("Left out: 980 of the 1000 rows."))
        let list = limit.text(.array((1...30).map { ["n": .number(Double($0))] }), room: 4000)
        #expect(list.contains("Left out: 20 of the 30 items."))
    }

    @Test func longTextSaysHowMuchIsMissing() throws {
        let text = limit.text(["name": "Trip", "text": .string(String(repeating: "a", count: 5000))], room: 1000)
        let kept = text.count { $0 == "a" } - 2 // The keys and "name" have two of their own.
        let left = try #require(text.firstMatch(of: /(\d+) more letters left out/)).1
        #expect(text.count <= 1000 && text.count > 600 && abs(5000 - kept - Int(left)!) <= 4)
    }

    @Test(arguments: [40, 100, 300, 1000, 3000]) func alwaysFits(_ room: Int) {
        let wide: JSONValue = ["rows": .array((1...50).map { row in .array((1...30).map { .string("value \(row) \($0) " + String(repeating: "é", count: 90)) }) })]
        let text = limit.text(wide, room: room)
        #expect(text.count <= max(room, 60) && text.lowercased().contains("left out"))
    }
}
