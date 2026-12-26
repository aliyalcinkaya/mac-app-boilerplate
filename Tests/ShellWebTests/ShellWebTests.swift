import AppKit
import Foundation
import ShellCore
import SwiftUI
import Testing
import WebKit
@testable import ShellWeb

/// A folder with `site` inside it and a file next to it that no page may reach.
@MainActor final class Site {
    let root = FileManager.default.temporaryDirectory.appending(path: "shell-web-\(UUID().uuidString)", directoryHint: .isDirectory)
    var folder: URL { root.appending(path: "site", directoryHint: .isDirectory) }

    init(_ files: [String: String]) throws {
        for (name, text) in files.merging(["../secret.txt": "secret", "../site-2/secret.txt": "secret"], uniquingKeysWith: { $1 }) {
            let file = folder.appending(path: name).standardizedFileURL
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
    }
    isolated deinit { try? FileManager.default.removeItem(at: root) }

    func link(_ name: String, to target: String) throws {
        try FileManager.default.createSymbolicLink(at: folder.appending(path: name), withDestinationURL: root.appending(path: target))
    }
}

@MainActor struct FolderTests {
    private func handler(_ site: Site) -> FolderSchemeHandler { FolderSchemeHandler(folder: site.folder, allowedHosts: []) }

    @Test(arguments: ["index.html", "a/b%20c.js", "a/../index.html"]) func servesItsOwnFiles(path: String) throws {
        let site = try Site(["index.html": "", "a/b c.js": ""])
        #expect(handler(site).file(for: try #require(URL(string: "shell-web://local/\(path)"))) != nil)
    }

    @Test(arguments: ["../secret.txt", "%2e%2e/secret.txt", "..%2Fsecret.txt", "a/..%2F..%2Fsecret.txt", "../site-2/secret.txt", "%2Fetc%2Fhosts",
                      "a", "", "missing.html"])
    func refusesEverythingElse(path: String) throws {
        let site = try Site(["index.html": "", "a/b.js": ""])
        #expect(handler(site).file(for: try #require(URL(string: "shell-web://local/\(path)"))) == nil)
        #expect(handler(site).file(for: try #require(URL(string: "shell-web://other/index.html"))) == nil)
    }

    @Test func aLinkMayNotLeaveTheFolder() throws {
        let site = try Site(["index.html": ""])
        try site.link("inside.html", to: "site/index.html"); try site.link("outside.txt", to: "secret.txt"); try site.link("up", to: ".")
        func file(_ path: String) throws -> URL? { handler(site).file(for: try #require(URL(string: "shell-web://local/\(path)"))) }
        #expect(try file("inside.html") != nil)
        #expect(try file("outside.txt") == nil)
        #expect(try file("up/secret.txt") == nil)
    }

    @Test func aLinkToTheFolderItselfWorks() throws {
        let site = try Site(["index.html": ""])
        try site.link("../link", to: "site")
        let handler = FolderSchemeHandler(folder: site.root.appending(path: "link"), allowedHosts: [])
        #expect(handler.file(for: try #require(URL(string: "shell-web://local/index.html"))) != nil)
    }

    @Test(arguments: [("bytes=0-1", 0..<2), ("bytes=5-", 5..<10), ("bytes=8-99", 8..<10), ("bytes=-3", 7..<10), ("bytes=-99", 0..<10), ("bytes=9-9", 9..<10),
                      ("bytes=10-", nil), ("bytes=4-2", nil), ("bytes=-0", nil), ("bytes=-", nil), ("bytes=0-1,4-5", nil), ("0-1", nil)] as [(String, Range<Int>?)])
    func readsWhichPartOfAFilmIsWanted(header: String, part: Range<Int>?) { #expect(FolderSchemeHandler.part(header, of: 10) == part) }

    @Test func theAppsMediaIsServedAndNothingElseOfThatFolder() throws {
        let site = try Site(["index.html": "", "files/own.js": "", "../media/a.png": "", "../media/b.mov": "", "../media/page.html": "", "../media/run.js": "", "../media/none": "", "../media/drawing.svg": ""])
        try site.link("../media/link.png", to: "secret.txt")
        let media = FolderSchemeHandler(folder: site.folder, media: site.root.appending(path: "media"), allowedHosts: [])
        func isServed(_ path: String) throws -> Bool { media.file(for: try #require(URL(string: "shell-web://local/files/\(path)"))) != nil }
        for path in ["a.png", "b.mov"] { #expect(try isServed(path), "\(path)") }
        for path in ["page.html", "run.js", "none", "drawing.svg", "own.js", "link.png", "../secret.txt", "..%2Fsecret.txt", "..%2Fmedia-2%2Fa.png", "missing.png", ""] { #expect(try !isServed(path), "\(path)") }
        #expect(handler(site).file(for: try #require(URL(string: "shell-web://local/files/own.js"))) != nil, "without media it is a folder like any other")
    }

    @Test func thePolicyNamesOnlyAllowedHosts() {
        #expect(!FolderSchemeHandler.policy([]).contains("http"))
        #expect(FolderSchemeHandler.policy(["api.example.com"]).contains("https://api.example.com"))
    }
}

/// Real pages in a web view that is in no window.
@MainActor @Suite(.serialized) struct PageTests {
    private func open(_ model: WebPanelModel, accent: Color = .red) async throws {
        model.apply(WebTheme(accent: accent, in: EnvironmentValues()))
        try await until { model.state != .loading }
    }
    private func until(_ what: () throws -> Bool) async throws {
        for _ in 0..<1000 { if try what() { return }; try await Task.sleep(for: .milliseconds(20)) }
        Issue.record("This took too long")
    }

    @Test func messagesGoBothWays() async throws {
        struct Item: Codable, Equatable { var id: Int; var title: String }
        let site = try Site(["index.html": """
            <script>
            shell.on("changed", async item => {
              const saved = await shell.send("save", { id: item.id + 1, title: item.title + "!" });
              const refused = await shell.send("fail").catch(error => String(error.message ?? error));
              const unknown = await shell.send("nothing").catch(() => "none");
              await shell.send("done", [saved.title, refused, unknown, shell.theme.accent, getComputedStyle(document.documentElement).getPropertyValue("--shell-accent")]);
            });
            </script>
            """])
        let model = WebPanelModel(folder: site.folder)
        var saved: Item?, done: [String] = []
        model.on("save", Item.self) { item in saved = item; return Item(id: 0, title: "ü \"ok\"\n") }
        model.on("fail", JSONValue.self) { _ -> JSONValue in throw ShellError(.offline, "You’re offline.") }
        model.on("done", [String].self) { done = $0; return true }
        try model.send("changed", Item(id: 1, title: "a</script>")) // before the page exists
        try await open(model)
        #expect(model.state == .ready)
        try await until { !done.isEmpty }
        #expect(saved == Item(id: 2, title: "a</script>!"))
        #expect(done.first == "ü \"ok\"\n" && done.count == 5)
        #expect(done.dropFirst(1).first?.contains("You’re offline.") == true && done.dropFirst(2).first == "none")
        let accent = WebTheme(accent: .red, in: EnvironmentValues()).accent
        #expect(done.suffix(2) == [accent, accent])

        // A change reaches the open page too.
        model.apply(WebTheme(accent: .green, in: EnvironmentValues()))
        let green = WebTheme(accent: .green, in: EnvironmentValues()).accent
        let now = try await model.webView.evaluateJavaScript("shell.theme.accent") as? String
        #expect(green != accent && now == green)
    }

    @Test func filesHaveTheirTypeAndNothingOutsideIsServed() async throws {
        let types = ["a.js": "text/javascript", "a.mjs": "text/javascript", "a.css": "text/css", "a.html": "text/html", "a.json": "application/json",
                     "a.svg": "image/svg+xml", "a.png": "image/png", "a.wasm": "application/wasm", "a.woff2": "font/woff2", "a.unknown": "application/octet-stream"]
        let site = try Site(types.mapValues { _ in "x" }.merging(["index.html": "<p>"]) { $1 })
        try site.link("link.txt", to: "secret.txt")
        let model = WebPanelModel(folder: site.folder)
        try await open(model)
        func fetch(_ path: String) async throws -> [String] {
            let reply = try await model.webView.callAsyncJavaScript("""
                const r = await fetch(path); return [String(r.status), r.headers.get("Content-Type") ?? "", r.headers.get("X-Content-Type-Options") ?? "", await r.text()];
                """, arguments: ["path": path], contentWorld: .page)
            return try #require(reply as? [String])
        }
        for (name, type) in types {
            let reply = try await fetch(name)
            #expect(reply[0] == "200" && reply[1].split(separator: ";").first.map(String.init) == type && reply[2] == "nosniff" && reply[3] == "x", "\(name): \(reply)")
        }
        for path in ["missing.js", "link.txt", "../secret.txt", "..%2Fsecret.txt"] {
            let reply = try await fetch(path)
            #expect(reply[0] == "404" && reply[3].isEmpty, "\(path): \(reply)")
        }
    }

    @Test func onlyAPressOpensALinkWithoutAsking() async throws {
        let site = try Site(["index.html": """
            <a id="here" href="https://example.com/?here" style="position:fixed;inset:0">x</a><a id="blank" target="_blank" href="https://example.com/?blank">y</a>
            """])
        let model = WebPanelModel(folder: site.folder)
        var opened: [String] = [], asked: [String] = [], answer = false
        model.openURL = { opened.append($0.query() ?? "") }
        model.mayOpen = { asked.append($0.query() ?? ""); return answer }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = model.webView
        try await open(model)

        // The page's own script.
        for id in ["here", "blank"] {
            let before = asked.count
            _ = try await model.webView.evaluateJavaScript("document.getElementById('\(id)').click(); 1")
            try await until { asked.count > before }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(opened.isEmpty && asked == ["here", "blank"])
        _ = try await model.webView.evaluateJavaScript("location.href = 'https://example.com/?moved'; 1")
        try await Task.sleep(for: .milliseconds(300))
        #expect(opened.isEmpty && asked.count == 2, "a page that moves itself is not a link")

        // A real press, and a script that tries to use it again.
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: 100, y: 100), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            if type == .leftMouseDown { model.webView.mouseDown(with: event) } else { model.webView.mouseUp(with: event) }
        }
        try await until { !opened.isEmpty }
        #expect(opened == ["here"] && asked.count == 2)
        answer = true
        _ = try await model.webView.evaluateJavaScript("document.getElementById('blank').click(); 1")
        try await until { opened.count == 2 }
        #expect(opened == ["here", "blank"] && asked.count == 3, "asked, because one press opens one link")
    }

    @Test func onlyAnEditorGetsWritingToolsInPlace() throws {
        let site = try Site([:])
        #expect(WebPanelModel(folder: site.folder, isEditor: true).webView.configuration.writingToolsBehavior == .complete)
        #expect(WebPanelModel(folder: site.folder).webView.configuration.writingToolsBehavior != .complete)
    }

    @Test func thePageAnswersOnlyTheMenuItemsItTakes() async throws {
        let site = try Site(["index.html": "<input>"]), model = WebPanelModel(folder: site.folder), view = model.webView
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 200, height: 200), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        try await open(model)
        #expect(!model.hasFocus)
        model.focus()
        #expect(model.hasFocus && model.window === window)
        let undo = Selector(("undo:")), bold = Selector(("toggleBoldface:")), find = #selector(NSResponder.performTextFinderAction(_:))
        #expect(!view.responds(to: undo) && !view.responds(to: bold) && !view.responds(to: find), "the window answers")

        var ran: [String] = [], canUndo = false
        model.menuActions = [.undo: WebMenuAction { canUndo } run: { ran.append("undo") }, .find: WebMenuAction { ran.append("find") },
                             .bold: WebMenuAction { true } isOn: { true } run: { ran.append("bold") }]
        #expect(view.responds(to: undo) && view.responds(to: bold) && view.responds(to: find) && !view.responds(to: Selector(("redo:"))))
        #expect(view.undoManager === model.fieldUndo)
        func item(_ action: Selector, _ tag: Int = 0) -> NSMenuItem { let item = NSMenuItem(title: "", action: action, keyEquivalent: ""); item.tag = tag; return item }
        #expect(!view.validateUserInterfaceItem(item(undo)))
        view.perform(undo, with: item(undo))
        canUndo = true
        #expect(view.validateUserInterfaceItem(item(undo)))
        view.perform(undo, with: item(undo))
        let marked = item(bold)
        #expect(view.validateUserInterfaceItem(marked) && marked.state == .on)
        view.perform(bold, with: marked)
        let show = NSTextFinder.Action.showFindInterface.rawValue, replace = NSTextFinder.Action.replace.rawValue
        #expect(view.validateUserInterfaceItem(item(find, show)) && !view.validateUserInterfaceItem(item(find, replace)))
        view.perform(find, with: item(find, show)); view.perform(find, with: item(find, replace))
        #expect(ran == ["undo", "bold", "find"])
    }

    @Test func aMissingPageSaysSoAndCanBeTriedAgain() async throws {
        let site = try Site(["other.html": ""]), model = WebPanelModel(folder: site.folder)
        try await open(model)
        #expect(model.state == .failed("This page is missing from the app."))
        try Data("<p>".utf8).write(to: site.folder.appending(path: "index.html"))
        model.reload()
        try await until { model.state == .ready }
    }
}
