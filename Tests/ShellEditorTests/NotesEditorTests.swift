import AppKit
import ImageIO
import ShellCore
import ShellWeb
import SwiftUI
import Testing
import WebKit
@testable import ShellEditor

/// What an app does with the editor: it keeps texts, and shows one of them.
@Observable @MainActor private final class Desk {
    var texts: [String: EditorText]
    var shown: String
    var canSave = true
    var saves = 0
    /// A note asks for the keyboard when it appears, as a new one does.
    var takesKeyboard = false
    init(_ texts: [String: String]) { self.texts = texts.mapValues { EditorText($0) }; shown = texts.keys.sorted()[0] }
}

private struct DeskView: View {
    let desk: Desk, editor: NotesEditorModel
    var body: some View {
        let id = desk.shown
        // As on a page, where each note has an identity of its own.
        NotesEditor(editor, id: id, text: desk.texts[id] ?? EditorText()) { text in
            guard desk.canSave else { return false }
            desk.saves += 1; desk.texts[id] = text
            return true
        }
        .onAppear { if desk.takesKeyboard { editor.focus() } }
        .id(id)
    }
}

/// The real page in a window that is not on screen.
@MainActor private final class Stage {
    let desk: Desk, editor: NotesEditorModel, window: NSWindow
    let folder = FileManager.default.temporaryDirectory.appending(path: "shell-editor-\(UUID().uuidString)", directoryHint: .isDirectory)
    var photos: PhotoFolder { PhotoFolder(folder) }

    init(_ texts: [String: String]) async throws {
        desk = Desk(texts)
        editor = NotesEditorModel(photos: PhotoFolder(folder))
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 700, height: 500), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: DeskView(desk: desk, editor: editor))
        window.contentView?.layoutSubtreeIfNeeded()
        try await until("the page opens") { self.editor.state.id.hasPrefix(self.desk.shown) }
    }
    isolated deinit { try? FileManager.default.removeItem(at: folder) }

    var web: WKWebView {
        get throws {
            func find(_ view: NSView) -> WKWebView? { view as? WKWebView ?? view.subviews.lazy.compactMap(find).first }
            return try #require(window.contentView.flatMap(find))
        }
    }
    var text: String { desk.texts[desk.shown]?.markdown ?? "" }

    @discardableResult func run(_ script: String) async throws -> String { "\(try await web.callAsyncJavaScript(script, contentWorld: .page) ?? "")" }
    /// Through the system's text input, as from the keyboard.
    func type(_ text: String) throws { (try web as? any NSTextInputClient)?.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0)) }
    func write(_ words: String, at end: String = "end") async throws {
        editor.panel.focus()
        try editor.panel.send("command", ["name": "focus", "value": end])
        try await run("return new Promise(done => setTimeout(done, 30))")
        try type(words)
        try await until("the words are on the page") { try await self.run("return document.body.innerText").contains(words) }
    }

    /// As the menu does: asks whoever has the keyboard, then those behind it.
    func menu(_ action: String, tag: Int = 0, perform: Bool = true) throws -> Bool {
        let item = NSMenuItem(title: "", action: Selector(action), keyEquivalent: "")
        item.tag = tag
        let target = try #require(sequence(first: window.firstResponder, next: { $0?.nextResponder }).compactMap(\.self).first { $0.responds(to: item.action!) } as? NSView)
        #expect(try target === web)
        let can = (target as? any NSUserInterfaceValidations)?.validateUserInterfaceItem(item) == true
        if can, perform { target.perform(item.action!, with: item) }
        return can && (perform || item.state == .on || tag >= 0)
    }

    func until(_ what: String, _ isTrue: () async throws -> Bool) async throws {
        for _ in 0..<500 { if try await isTrue() { return }; try await Task.sleep(for: .milliseconds(20)) }
        Issue.record("Not in time: \(what)")
        throw CancellationError()
    }
}

@MainActor @Suite(.serialized) struct NotesEditorTests {
    @Test func whatIsTypedIsSavedAndTheRestStays() async throws {
        let before = "# Plan\n\n* one\n* two\n\n> A quote\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nLast"
        let stage = try await Stage(["a": before])
        try await Task.sleep(for: .milliseconds(500))
        #expect(stage.desk.saves == 0, "looking at a note does not change it")
        try await stage.write(" words")
        try await stage.until("it is saved") { stage.text != before }
        #expect(stage.text == before + " words")
        #expect(stage.desk.texts["a"]?.document?.contains("\"format\":1") == true)
    }

    @Test func flushSavesAtOnceAndNotesDoNotMix() async throws {
        let stage = try await Stage(["a": "First", "b": "Second"])
        try await stage.write(" note")
        await stage.editor.flush()
        #expect(stage.text == "First note")
        // Typed, and gone to another note before the page has said so.
        try await stage.write(" again")
        stage.desk.shown = "b"
        try await stage.until("b is shown") { stage.editor.state.id.hasPrefix("b") }
        try await stage.until("a is saved") { stage.desk.texts["a"]?.markdown == "First note again" }
        #expect(stage.desk.texts["b"]?.markdown == "Second")
        #expect(try await stage.run("return document.body.innerText").contains("Second"))
        for id in ["a", "b", "a", "b", "a"] { stage.desk.shown = id; try await Task.sleep(for: .milliseconds(5)) }
        try await stage.until("a is shown") { try await stage.run("return document.body.innerText").contains("First note again") }
        try await stage.write("!")
        await stage.editor.flush()
        #expect(stage.desk.texts.mapValues(\.markdown) == ["a": "First note again!", "b": "Second"])
    }

    @Test func aNoteCanTakeTheKeyboardWhenItAppears() async throws {
        let stage = try await Stage(["a": "First note", "b": ""])
        #expect(!stage.editor.panel.hasFocus)
        stage.desk.takesKeyboard = true
        stage.desk.shown = "b"
        try await stage.until("b has the keyboard") { stage.editor.panel.hasFocus }
        try await stage.until("the cursor is in the text") { try await stage.run("return getSelection().rangeCount") == "1" }
        try stage.type("Written at once")
        try await stage.until("the words are on the page") { try await stage.run("return document.body.innerText").contains("Written at once") }
        await stage.editor.flush()
        #expect(stage.desk.texts.mapValues(\.markdown) == ["a": "First note", "b": "Written at once"])
    }

    @Test func menusActOnceAndOnlyWhenTheyCan() async throws {
        let stage = try await Stage(["a": "Words"])
        stage.editor.panel.focus()
        #expect(try !stage.menu("undo:") && !stage.menu("redo:"))
        stage.window.undoManager?.registerUndo(withTarget: stage.desk) { desk in MainActor.assumeIsolated { desk.saves = -1 } }
        #expect(try stage.menu("undo:") && stage.desk.saves == -1, "the page has no steps, so the window's come next")
        try await stage.write(" more")
        try await stage.until("undo is there") { stage.editor.state.canUndo }
        #expect(try stage.menu("undo:"))
        await stage.editor.flush()
        #expect(stage.text == "Words", "one Undo, one step")
        try await stage.until("redo is there") { stage.editor.state.canRedo }
        #expect(try stage.menu("redo:"))
        await stage.editor.flush()
        #expect(stage.text == "Words more")

        try stage.editor.panel.send("command", ["name": "selectAll"])
        try await stage.until("all is selected") { stage.editor.state.hasSelection }
        for (action, mark) in [("toggleBoldface:", "**"), ("toggleItalics:", "*")] {
            #expect(try stage.menu(action))
            await stage.editor.flush()
            #expect(stage.text == "\(mark)Words more\(mark)")
            #expect(try stage.menu(action))
        }
        #expect(try stage.menu("underline:"))
        try await stage.until("the menu can show a check mark") { stage.editor.state.underline }
        await stage.editor.flush()
        #expect(stage.text == "<u>Words more</u>")
    }

    @Test func findAnswersTheMenuAndItsFieldHasItsOwnUndo() async throws {
        let stage = try await Stage(["a": "One two one"])
        try await stage.write(" three")
        await stage.editor.flush()
        #expect(try stage.menu("performTextFinderAction:", tag: NSTextFinder.Action.showFindInterface.rawValue))
        try await stage.until("the cursor is in the field") { stage.editor.state.place == .field }
        #expect(try !stage.menu("toggleBoldface:"))
        try stage.type("one")
        try await stage.until("it finds") { try await stage.run("return document.body.innerText").contains("of 2") }
        #expect(try stage.menu("undo:"))
        try await stage.until("the field is empty") { try await stage.run("return document.querySelector('.find input').value") == "" }
        await stage.editor.flush()
        #expect(stage.text == "One two one three", "the note keeps what was typed")
        #expect(try !stage.menu("performTextFinderAction:", tag: NSTextFinder.Action.replaceAll.rawValue), "the page cannot replace")
    }

    @Test func aNewerTextFromElsewhereCanBeUndone() async throws {
        let stage = try await Stage(["a": "Mine"])
        try await stage.write(" typed")
        await stage.editor.flush()
        stage.desk.texts["a"] = EditorText("From a tool")
        try await stage.until("it is shown") { try await stage.run("return document.body.innerText").contains("From a tool") }
        await stage.editor.flush()
        #expect(stage.text == "From a tool")
        stage.editor.panel.focus()
        try await stage.until("undo is there") { stage.editor.state.canUndo }
        #expect(try stage.menu("undo:"))
        await stage.editor.flush()
        #expect(stage.text == "Mine typed")
    }

    @Test func anOldDocumentGivesWayToTheMarkdown() async throws {
        let stage = try await Stage(["a": "Old"])
        try await stage.write(" words")
        await stage.editor.flush()
        let document = try #require(stage.desk.texts["a"]?.document)
        stage.desk.texts["b"] = EditorText("New words", document: document)
        stage.desk.shown = "b"
        try await stage.until("the Markdown is shown") { try await stage.run("return document.body.innerText").contains("New words") }
    }

    @Test func aTextThatCouldNotBeSavedIsTriedAgain() async throws {
        let stage = try await Stage(["a": "A", "b": "B"])
        stage.desk.canSave = false
        try await stage.write(" kept")
        await stage.editor.flush()
        #expect(stage.desk.texts["a"]?.markdown == "A")
        stage.desk.shown = "b"
        try await stage.until("b is shown") { stage.editor.state.id.hasPrefix("b") }
        stage.desk.shown = "a"
        try await stage.until("the words are still there") { try await stage.run("return document.body.innerText").contains("A kept") }
        stage.desk.canSave = true
        await stage.editor.flush()
        #expect(stage.desk.texts["a"]?.markdown == "A kept")
    }

    @Test func aCrashLosesNothingThatWasSaved() async throws {
        let stage = try await Stage(["a": "Before"])
        try await stage.write(" the crash")
        await stage.editor.flush()
        let web = try stage.web
        web.navigationDelegate?.webViewWebContentProcessDidTerminate?(web)
        #expect(stage.editor.state.id == "")
        try await stage.until("the page is back") { stage.editor.panel.state == .ready && stage.editor.state.id.hasPrefix("a") }
        try await stage.write(" and after")
        await stage.editor.flush()
        #expect(stage.text == "Before the crash and after")
    }

    @Test func aPageThatDoesNotAnswerDoesNotHoldUpQuitting() async throws {
        let stage = try await Stage(["a": "A"])
        _ = try? await stage.web.evaluateJavaScript("shell.receive = () => {}; 1")
        let start = ContinuousClock.now
        await NotesEditorModel.flushAll()
        #expect(ContinuousClock.now - start < .seconds(3.5))
    }

    @Test func theAppSendsEveryText() throws {
        let file = try #require(Bundle.module.url(forResource: "editor", withExtension: nil)).appending(path: "texts.json")
        let texts = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))
        #expect(EditorTexts.all == texts, "change EditorTexts.swift together with web/editor/texts.json")
    }

    // MARK: Photos and export

    private func picture(_ type: String, alpha: Bool = false) throws -> Data {
        let canvas = try #require(CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        canvas.setFillColor(.init(red: 1, green: 0, blue: 0, alpha: 1)); canvas.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        let data = NSMutableData()
        let made = try #require(CGImageDestinationCreateWithData(data, type as CFString, 1, nil))
        CGImageDestinationAddImage(made, try #require(canvas.makeImage()), nil)
        #expect(CGImageDestinationFinalize(made))
        return data as Data
    }

    @Test func aPastedPhotoIsKeptShownAndExported() async throws {
        let stage = try await Stage(["a": "Look"])
        try await stage.write(" here")
        let data = try picture("public.png").base64EncodedString()
        try await stage.run("""
            const bytes = Uint8Array.from(atob("\(data)"), letter => letter.charCodeAt(0)), items = new DataTransfer();
            items.items.add(new File([bytes], "Red.png", { type: "image/png" }));
            document.querySelector("[contenteditable]").dispatchEvent(new ClipboardEvent("paste", { clipboardData: items, bubbles: true, cancelable: true }));
            """)
        try await stage.until("the photo is in the note") { await stage.editor.flush(); return stage.text.contains("![Red](files/") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: stage.folder.path).count == 1)
        try await stage.until("it is drawn") { try await stage.run("return document.querySelector('figure img')?.naturalWidth ?? 0") == "40" }

        let file = stage.folder.appending(path: "out")
        try await stage.editor.write(.markdown, title: "Look", to: file)
        var text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.contains("![Red](data:image/png;base64,\(data))") && !text.contains("files/"))
        #expect(stage.photos.takingIn(text).contains("(files/"))
        try await stage.editor.write(.html, title: "A <b>", to: file)
        text = try String(contentsOf: file, encoding: .utf8)
        #expect(text.contains("<title>A &lt;b></title>") && text.contains("<p>Look here</p>") && text.contains("data:image/png;base64,"))
        try await stage.editor.write(.pdf, title: "Look", to: file)
        #expect(try Data(contentsOf: file).starts(with: Data("%PDF".utf8)) && (CGPDFDocument(file as CFURL)?.numberOfPages ?? 0) == 1)
    }

    @Test func photosAreCheckedAndTidied() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "photos-\(UUID().uuidString)"), photos = PhotoFolder(folder)
        defer { try? FileManager.default.removeItem(at: folder) }
        let jpeg = try await photos.add(try picture("public.jpeg"), name: "image.jpeg"), tiff = try await photos.add(try picture("public.tiff"), name: "Scan.tiff")
        #expect(jpeg.src.hasSuffix(".jpeg") && jpeg.alt == "" && tiff.src.hasSuffix(".png") && tiff.alt == "Scan")
        for wrong in ["<svg xmlns='http://www.w3.org/2000/svg'/>", "<html>", ""] {
            await #expect(throws: ShellError.self) { try await photos.add(Data(wrong.utf8), name: "x.png") }
        }
        let png = try picture("public.png")
        await #expect(throws: ShellError.self, "half a file") { try await photos.add(png.prefix(png.count / 2), name: "x.png") }
        let text = "![a](\(tiff.src)) files/../secret.png files/other.png data:image/png;base64,AAAA) end"
        #expect(photos.takingIn(photos.embedding(text)).hasSuffix("files/../secret.png files/other.png data:image/png;base64,AAAA) end"))
        try Data().write(to: folder.appending(path: "mine.txt"))
        await photos.removeUnused(in: [text])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 4, "new ones stay for a day")
        await photos.removeUnused(in: [text], olderThan: -1)
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: folder.path)) == ["mine.txt", tiff.src.replacing("files/", with: "")])
    }

    // MARK: Films, sounds and web videos

    /// A tenth of a second of silence.
    private func sound() -> Data {
        func bytes(_ number: some FixedWidthInteger) -> Data { withUnsafeBytes(of: number.littleEndian) { Data($0) } }
        let samples = Data(count: 1600), numbers: [any FixedWidthInteger] = [UInt32(16), UInt16(1), UInt16(1), UInt32(8000), UInt32(16_000), UInt16(2), UInt16(16)]
        var file = Data("RIFF".utf8)
        file += bytes(UInt32(36 + samples.count))
        file += Data("WAVEfmt ".utf8)
        for number in numbers { file += bytes(number) }
        file += Data("data".utf8)
        file += bytes(UInt32(samples.count))
        return file + samples
    }

    @Test func aSoundIsCopiedCarriedAlongAndTakenInAgain() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "shell-films-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "Morning birds.wav"), old = Date(timeIntervalSinceNow: -400 * 86_400)
        try sound().write(to: file)
        try FileManager.default.setAttributes([.creationDate: old], ofItemAtPath: file.path)
        let photos = PhotoFolder(folder.appending(path: "files"))
        let added = try await photos.add(contentsOf: file)
        #expect(added.alt == "Morning birds")
        #expect(added.src.wholeMatch(of: /files\/[0-9A-F-]{36}\.wav/) != nil)
        // The original is years old, and its copy came just now.
        await photos.removeUnused(in: [])
        let text = "![Morning birds](\(added.src))"
        let carried = photos.embedding(text)
        #expect(carried.hasPrefix("![Morning birds](data:audio/"))
        #expect(photos.leftOut(of: text) == 0)
        let back = photos.takingIn(carried)
        #expect(back != text)
        #expect(photos.embedding(back) == carried)
    }

    @Test func whatCannotBePlayedIsNotAdded() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "shell-films-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let photos = PhotoFolder(folder.appending(path: "files"))
        for name in ["words.mp4", "old.avi"] {
            let file = folder.appending(path: name)
            try Data("Only words".utf8).write(to: file)
            await #expect(throws: ShellError.self) { try await photos.add(contentsOf: file) }
        }
        #expect(photos.takingIn("![](data:video/mp4;base64,!!)") == "![](data:video/mp4;base64,!!)")
        #expect(!FileManager.default.fileExists(atPath: photos.folder.path))
    }

    @Test func aPastedSoundIsFoundOnThePasteboard() async throws {
        let stage = try await Stage(["a": "Listen"])
        let file = FileManager.default.temporaryDirectory.appending(path: "Birds-\(UUID().uuidString).wav"), board = NSPasteboard.withUniqueName()
        defer { try? FileManager.default.removeItem(at: file); board.releaseGlobally() }
        try sound().write(to: file)
        board.writeObjects([file as NSURL])
        stage.editor.pasteboard = board
        // As the page does when a file is pasted, and then with a name that is not there.
        #expect(try await stage.run("return (await shell.send('saveFiles', { from: 'paste', names: ['\(file.lastPathComponent)'] }))[0].src").hasSuffix(".wav"))
        await #expect(throws: (any Error).self) { try await stage.run("return await shell.send('saveFiles', { from: 'paste', names: ['other.wav'] })") }
    }

    @Test(arguments: [
        ("https://www.youtube-nocookie.com/embed/abcdefghijk?autoplay=1", true), ("https://player.vimeo.com/video/1", true), ("https://www.loom.com/embed/1", true),
        ("http://player.vimeo.com/video/1", false), ("https://example.com/", false), ("https://player.vimeo.com.example.com/", false),
        ("https://player.vimeo.com@example.com/", false), ("file:///etc/hosts", false), ("javascript:1", false),
    ]) func onlyThePlayersOfKnownSitesOpen(_ address: String, _ mayPlay: Bool) throws {
        #expect(VideoWindow.mayPlay(try #require(URL(string: address))) == mayPlay)
    }

    @Test func aNoteLinksToWhatTheAppHas() async throws {
        let stage = try await Stage(["a": "See"])
        var asked: [String] = [], opened: [URL] = []
        let target = NotesEditorModel.Links.Target(url: try #require(URL(string: "stage://notes/1")), title: "Paper prices", detail: "Note")
        stage.editor.links = NotesEditorModel.Links(scheme: "stage", find: { asked.append($0); return [target] }, open: { opened.append($0) })
        try await stage.write(" [[pap")
        try await stage.until("the menu shows the note") { try await stage.run("return document.querySelectorAll('[role=option]').length") == "1" }
        #expect(asked.last == "pap")
        try await stage.run("document.querySelector('[role=option]').click()")
        try await stage.until("the link is saved") { stage.text == "See [Paper prices](stage://notes/1)" }
        try await stage.run("document.querySelector('.page a').dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, metaKey: true }))")
        try await stage.until("the link opens") { opened == [target.url] }
    }
}
