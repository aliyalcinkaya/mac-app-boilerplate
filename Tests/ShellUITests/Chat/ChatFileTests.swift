import AppKit
import ShellCore
import ShellTesting
import Testing
@testable import ShellUI

@MainActor @Suite struct ChatFileTests {
    let store = InMemoryStore(), agent = ChatTestRuntime("claude", seesPictures: true)
    let folder = FileManager.default.temporaryDirectory.appending(path: "chat-files-\(UUID().uuidString)", directoryHint: .isDirectory)
    init() throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }

    private func file(_ name: String, _ data: Data) throws -> URL { let url = folder.appending(path: name); try data.write(to: url); return url }
    private func file(_ name: String, _ text: String) throws -> URL { try file(name, Data(text.utf8)) }
    private func image(_ width: Int, _ height: Int, _ type: NSBitmapImageRep.FileType) throws -> Data {
        let picture = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try #require(picture.representation(using: type, properties: [:]))
    }

    // MARK: Reading

    @Test func aLargePictureIsMadeSmaller() async throws {
        let file = try await ChatFileReader.read(file("Wide.tiff", image(4000, 1000, .tiff)))
        let small = try #require(NSBitmapImageRep(data: file.data))
        #expect(small.pixelsWide == 1568 && small.pixelsHigh == 392)
        #expect(file.attachment.kind == .image && ["Wide.png", "Wide.jpg"].contains(file.attachment.name))
        #expect(file.attachment.type == (file.attachment.name.hasSuffix("png") ? "image/png" : "image/jpeg"))
    }

    @Test func textComesOutOfDocuments() async throws {
        let words = NSAttributedString(string: "Quarterly plan")
        let rtf = try words.data(from: NSRange(location: 0, length: words.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        for url in [try file("Plan.rtf", rtf), try file("Makefile", "Quarterly plan"), try file("plan.csv", "Quarterly plan")] {
            let read = try await ChatFileReader.read(url)
            #expect(String(decoding: read.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "Quarterly plan")
            #expect(read.attachment.kind == .text && read.attachment.name == url.lastPathComponent)
        }
    }

    @Test func whatCannotBeUsedSaysWhy() async throws {
        let chat = chatApp(store, [agent]).chat
        let bad = [try file("tool.bin", Data([1, 0, 0, 7])), folder, try file("long.txt", String(repeating: "a", count: 300_000)), try file("empty.txt", " \n"),
                   try file("broken.png", "not a picture"), folder.appending(path: "gone.txt")]
        let problems = await chat.add(.files(bad), to: "t")
        #expect(problems.count == bad.count && zip(problems, bad).allSatisfy { $0.contains($1.lastPathComponent) })
        #expect(chat.files(for: "t").isEmpty)
        let many = await chat.add(.files(Array(repeating: try file("a.txt", "a"), count: 12)), to: "t")
        #expect(chat.files(for: "t").count == 10 && many.count == 1)
    }

    // MARK: Sending

    @Test func anAgentGetsTheFilesAndTheChatKeepsThem() async throws {
        let model = chatApp(store, [agent]), chat = model.chat, notes = try file("notes.txt", "Ship on Friday")
        _ = await chat.add(.files([notes, try file("a.png", image(20, 20, .png))]), to: "t")
        try FileManager.default.removeItem(at: notes)
        // Files alone are enough of a message.
        chat.sendDraft(in: "t")
        #expect(chat.files(for: "t").isEmpty)
        #expect(await eventually { agent.turns.count == 1 })
        #expect(agent.turns[0].request.prompt.contains("<file name=\"notes.txt\">\nShip on Friday\n</file>"))
        #expect(agent.turns[0].request.images.map(\.attachment.name) == ["a.png"])
        #expect(chat.thread("t")?.title == "notes.txt")
        #expect(chat.messages(in: "t").first?.text == "", "the person sees what they wrote, not what the agent gets")
        agent.turns[0].out.yield(.text("Friday.")); agent.turns[0].out.finish()
        #expect(await eventually { chat.running.isEmpty })

        // After a relaunch the next turn still has both.
        let later = chatApp(store, [agent]).chat
        later.send("Sure?", in: "t")
        #expect(await eventually { agent.turns.count == 2 })
        let request = agent.turns[1].request
        #expect(request.images.isEmpty && request.history.first?.text.contains("Ship on Friday") == true)
        #expect(request.earlierImages[try #require(request.history.first).id]?.count == 1)
    }

    @Test func undoBringsTheFilesOfAChatBack() async throws {
        let model = chatApp(store, [agent]), window = WindowModel(threadID: "t")
        _ = await model.chat.add(.files([try file("notes.txt", "Ship on Friday")]), to: "t")
        model.chat.sendDraft(in: "t")
        let id = try #require(model.chat.messages(in: "t").first?.attachments.first?.id)
        model.chat.delete("t", in: window)
        #expect(try store.attachment(id: id) == nil)
        window.toast?.action?()
        #expect(try store.attachment(id: id) == Data("Ship on Friday".utf8))
    }

    @Test func anAgentWithoutEyesIsNotSentAPicture() async throws {
        let blind = ChatTestRuntime("apple", name: "Apple Intelligence"), chat = chatApp(store, [blind]).chat
        _ = await chat.add(.picture(try image(20, 20, .png)), to: "t")
        chat.setDraft("What is this?", for: "t")
        chat.sendDraft(in: "t")
        #expect(chat.cannotSeePictures("t") && chat.messages(in: "t").isEmpty)
        #expect(chat.draft(for: "t") == "What is this?" && chat.files(for: "t").count == 1, "nothing is lost")
        chat.removeFile(chat.files(for: "t")[0].id, from: "t")
        chat.sendDraft(in: "t")
        #expect(chat.messages(in: "t").map(\.text) == ["What is this?"])
    }

    // MARK: Clipboard

    @Test func pastedTextStaysText() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents(); board.setString("words", forType: .string); board.setData(try image(5, 5, .png), forType: .png)
        #expect(board.chatFiles == nil)
        board.clearContents(); board.setData(try image(5, 5, .png), forType: .png)
        guard case .picture = board.chatFiles else { Issue.record("a picture"); return }
        let url = try file("a.txt", "a")
        board.clearContents(); board.writeObjects([url as NSURL]); board.setString("a.txt", forType: .string)
        guard case .files(let urls) = board.chatFiles else { Issue.record("a file"); return }
        #expect(urls.map(\.lastPathComponent) == ["a.txt"])
    }

    // MARK: Steps and models

    @Test func toolsInARowFoldIntoOneLine() {
        let start = Date.now
        func step(_ name: String, _ i: Double, failed: Bool = false) -> ChatMessage {
            ChatMessage(id: "\(i)", threadID: "t", role: .tool, text: "mcp__starter__\(name)", failed: failed, createdAt: start.addingTimeInterval(i))
        }
        let steps = [step("list_notes", 1), step("get_note", 2, failed: true), step("get_note", 3)]
        let answer = ChatMessage(threadID: "t", role: .assistant, text: "Done", createdAt: start.addingTimeInterval(4))
        let items = ChatItem.merge(steps + [answer, step("save_note", 5)], [])
        #expect(items == [.steps(steps), .message(answer), .message(step("save_note", 5))])
        let names = [ToolLine("list_notes").title, ToolLine("get_note").title]
        let done = ChatSteps.summary(steps, running: [])
        #expect(done.hasPrefix("3 steps, 1 did not work") && names.allSatisfy(done.contains))
        #expect(ChatSteps.summary(steps, running: ["3.0"]) == names[1])
        // An approval between two tools keeps its place.
        let approval = Approval(tool: "save_note", summary: "Save", arguments: [:], requestedBy: "Chat", threadID: "t", createdAt: start.addingTimeInterval(1.5))
        #expect(ChatItem.merge(steps, [approval]).count == 3)
    }

    @Test func eachAgentKeepsItsOwnModel() async throws {
        let models = [AgentModel(id: "big", name: "Big"), AgentModel(id: "small", name: "Small")]
        let one = ChatTestRuntime("claude", offers: models), two = ChatTestRuntime("codex", name: "Codex")
        let model = chatApp(store, [one, two]), chat = model.chat
        await chat.refreshStatuses()
        #expect(chat.models["claude"] == models && chat.model(for: "claude") == nil)
        chat.chooseModel("small", for: "claude")
        let later = chatApp(store, [one, two])
        #expect(later.settings.agentModels == ["claude": "small"])
        later.chat.send("Hi", in: "t")
        #expect(await eventually { one.turns.count == 1 })
        #expect(one.turns[0].request.model == "small")
        // A model that is no longer offered is not asked for.
        later.chat.chooseModel("gone", for: "claude")
        await later.chat.refreshStatuses()
        #expect(later.chat.model(for: "claude") == nil && later.chat.model(for: "codex") == nil)
    }
}
