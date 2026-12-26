import AppKit
import Carbon
import CoreSpotlight
import Foundation
import ShellCore
@testable import ShellSystem
import ShellTesting
import Synchronization
import Testing
import UserNotifications

let identity = AppIdentity(name: "Starter", bundleID: "com.example.starter", urlScheme: "starter", version: "1.2.0", build: "7")

/// Short, because the test channel's socket has a path limit.
func temporaryFolder() throws -> URL {
    let url = URL(filePath: "/tmp/ss-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@discardableResult func run(_ tool: String, _ arguments: [String]) async throws -> (status: Int32, output: String) {
    try await Task.detached {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(filePath: tool); process.arguments = arguments
        process.standardOutput = pipe; process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }.value
}

@MainActor @Suite struct HotkeyTests {
    let odd = KeyShortcut("9", command: true, option: true, control: true, shift: true)

    @Test func findsKeysOnTheCurrentLayout() {
        #expect(SystemHotkeys.keyCode(for: "space") == UInt32(kVK_Space))
        let codes = ["a", "k", "9", ","].compactMap(SystemHotkeys.keyCode)
        #expect(Set(codes).count == 4)
        #expect(SystemHotkeys.keyCode(for: "nonsense") == nil)
    }

    /// Sends the event macOS sends, without touching the keyboard.
    private func press(_ number: UInt32) -> OSStatus {
        var event: EventRef?
        CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0, 0, &event)
        var id = EventHotKeyID(signature: OSType(0x5348_4C4C), id: number)
        SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &id)
        defer { ReleaseEvent(event) }
        return SendEventToEventTarget(event, GetEventDispatcherTarget())
    }

    @Test func runsTheActionAndKeepsTheOldKeysWhenAChangeFails() throws {
        let hotkeys = SystemHotkeys()
        var count = 0
        try hotkeys.register(odd, id: "capture") { count += 1 }
        _ = press(1)
        #expect(count == 1)
        #expect(throws: ShellError.self) { try hotkeys.register(odd, id: "other") {} }
        #expect(throws: ShellError.self) { try hotkeys.register(KeyShortcut("k", command: false), id: "capture") {} }
        _ = press(1)
        #expect(count == 2)
        try hotkeys.register(nil, id: "capture") {}
        _ = press(1)
        #expect(count == 2)
    }
}

@MainActor @Suite struct NotificationTests {
    @Test func approvalButtonsAndClicksSurviveUntilTheAppListens() throws {
        let notice = AppNotice(title: "Claude wants to make a change", route: Route("projects", item: "2"), group: "approvals", approvalID: "a1", approvesFromBanner: true)
        let content = SystemNotifications.content(for: notice)
        #expect(content.categoryIdentifier == SystemNotifications.approvalCategory && content.threadIdentifier == "approvals")
        #expect(SystemNotifications.notice(content) == notice)
        let json = content.userInfo[SystemNotifications.noticeKey] as? String

        let approve = try #require(SystemNotifications.response(action: "approve", notice: json))
        let open = try #require(SystemNotifications.response(action: UNNotificationDefaultActionIdentifier, notice: json))
        #expect(approve == .decide(approvalID: "a1", approve: true))
        #expect(SystemNotifications.response(action: "reject", notice: json) == .decide(approvalID: "a1", approve: false))
        #expect(SystemNotifications.response(action: UNNotificationDismissActionIdentifier, notice: json) == nil)

        let service = SystemNotifications()
        service.receive(approve); service.receive(open)
        var decided: [String] = [], opened: [Route?] = []
        service.onDecision = { id, yes in decided.append("\(id) \(yes)") }
        service.onOpen = { opened.append($0.route) }
        #expect(decided == ["a1 true"] && opened == [Route("projects", item: "2")])
        // Outside an app bundle these must do nothing, not crash.
        service.deliver(notice); service.withdraw(noticeID: notice.id)
    }

    @Test func aLongRequestCanOnlyBeRejectedFromItsBanner() {
        let content = SystemNotifications.content(for: AppNotice(title: "Claude wants to make a change", approvalID: "a1"))
        #expect(content.categoryIdentifier == SystemNotifications.rejectOnlyCategory)
        let json = content.userInfo[SystemNotifications.noticeKey] as? String
        #expect(SystemNotifications.response(action: "approve", notice: json) == nil)
        #expect(SystemNotifications.response(action: "reject", notice: json) == .decide(approvalID: "a1", approve: false))
    }

    @Test func whatShowsWhileTheAppIsInFront() {
        #expect(SystemNotifications.options(.nothing).isEmpty && SystemNotifications.options(.list) == .list)
        #expect(SystemNotifications.options(.banner) == [.banner, .list, .sound])
    }

    @Test func aPlainNoticeHasNoButtons() {
        let content = SystemNotifications.content(for: AppNotice(title: "Import finished"))
        #expect(content.categoryIdentifier.isEmpty)
        let json = content.userInfo[SystemNotifications.noticeKey] as? String
        #expect(SystemNotifications.response(action: "approve", notice: json) == nil)
    }
}

@Suite struct SpotlightTests {
    @Test func anOpenedResultLeadsBackToItsPage() throws {
        let route = Route("projects", item: "a b/ü?#2")
        let item = try #require(SystemSpotlight.item(for: SearchResult(id: "p.2", title: "Website", subtitle: "Project", symbol: "folder", route: route), scheme: "starter"))
        #expect(item.attributeSet.title == "Website" && item.domainIdentifier?.contains(".") == false)
        let activity = NSUserActivity(activityType: CSSearchableItemActionType)
        activity.userInfo = [CSSearchableItemActivityIdentifier: item.uniqueIdentifier]
        #expect(SystemSpotlight.route(from: activity, scheme: "starter") == route)
        #expect(SystemSpotlight.route(from: activity, scheme: "other") == nil)
    }

    @MainActor @Test func testDataNeverReachesTheMacsSearch() {
        #expect(SystemSpotlight(identity: identity, paths: AppPaths(root: URL(filePath: "/tmp/none"), isIsolated: true)) == nil)
    }
}

@Suite struct DiagnosticsTests {
    @Test func collectsWithoutPrivateValues() async throws {
        let root = try temporaryFolder(), reports = try temporaryFolder(), out = try temporaryFolder()
        defer { [root, reports, out].forEach { try? FileManager.default.removeItem(at: $0) } }
        let paths = AppPaths(root: root, isIsolated: true)
        try paths.createDirectories()
        let home = URL.homeDirectory.path
        try Data("crashed in \(home)/Secret Project/file".utf8).write(to: paths.crashReports.appending(path: "one.txt"))
        let process = ProcessInfo.processInfo.processName
        let private1 = "private-\(UUID().uuidString)"
        let report: JSONValue = [
            "exception": ["type": "EXC_CRASH", "message": .string(private1)], "termination": ["indicator": "Abort trap: 6", "reasons": [.string(private1)]],
            "asi": ["libswiftCore.dylib": [.string("Fatal error: \(private1)")]], "exceptionReason": ["composed_message": .string(private1)],
            "threads": [["frames": [["symbol": "crashHere"]]]], "usedImages": [["path": .string("\(home)/Applications/A.app")]]]
        let escaped = report.canonicalText.replacing("/", with: "\\/") // as macOS writes it
        try Data("{\"app_name\":\"Starter\"}\n\(escaped)".utf8).write(to: reports.appending(path: "\(process)-2026-01-01.ips"))
        try Data("not readable \(private1)".utf8).write(to: reports.appending(path: "\(process)-2026-01-02.ips"))
        try Data("plain text \(private1)".utf8).write(to: reports.appending(path: "\(process)-2026-01-03.crash"))
        try Data("someone else".utf8).write(to: reports.appending(path: "Other-2026-01-01.ips"))
        let store = InMemoryStore()
        try store.setValue(true, forKey: "chat.visible"); try store.setValue("private words", forKey: "agent.runtime")
        ShellLog.configure(identity: identity)
        let secret = "s3cr3t-\(UUID().uuidString)", marker = UUID().uuidString
        ShellLog.logger("test").error("marker \(marker, privacy: .public) value \(secret)")

        let zip = try await SystemDiagnostics(identity: identity, paths: paths, store: store, settingKeys: SettingKey.all, systemReports: reports).collect()
        defer { try? FileManager.default.removeItem(at: zip) }
        #expect(try await run("/usr/bin/ditto", ["-x", "-k", zip.path, out.path]).status == 0)
        let folder = try #require(try FileManager.default.contentsOfDirectory(at: out, includingPropertiesForKeys: nil).first { $0.lastPathComponent.hasPrefix("Starter") })
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(Set(names) == ["about.json", "settings.json", "log.txt", "crash-one.txt", "crash-\(process)-2026-01-01.ips"])
        let all = try names.map { try String(contentsOf: folder.appending(path: $0), encoding: .utf8) }.joined(separator: "\n")
        #expect(all.contains(marker) && all.contains("1.2.0") && all.contains("\"chat.visible\" : true") && all.contains("\"agent.runtime\" : \"set\""))
        #expect(all.contains("crashHere") && all.contains("EXC_CRASH") && all.contains("Abort trap: 6") && all.contains("~/Applications/A.app"))
        #expect(!all.contains(private1) && !all.contains(secret) && !all.contains("private words") && !all.contains(home))
    }
}

/// Answers requests inside the process.
private final class StubServer: URLProtocol {
    struct Seen { var type: String; var body: String }
    static let status = Mutex(200), seen = Mutex<Seen?>(nil)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { body.append(contentsOf: buffer[..<n]) }
        }
        let type = request.value(forHTTPHeaderField: "Content-Type") ?? ""
        Self.seen.withLock { $0 = Seen(type: type, body: String(decoding: body, as: UTF8.self)) }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: Self.status.withLock { $0 }, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@Suite(.serialized) struct FeedbackTests {
    func feedback(_ url: String?) -> SystemFeedback {
        var app = identity; app.feedbackURL = url.flatMap(URL.init(string:))
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [StubServer.self]
        return SystemFeedback(identity: app, session: URLSession(configuration: configuration))
    }

    @Test func sendsJSONAndAttachesOnlyWhatItIsGiven() async throws {
        StubServer.status.withLock { $0 = 201 }
        try await feedback("https://example.com/feedback").send(message: " Hello ", email: "", diagnostics: nil)
        let plain = try #require(StubServer.seen.withLock { $0 })
        let json = try JSONValue(parsing: plain.body)
        #expect(plain.type == "application/json" && json["message"] == "Hello" && json["email"] == nil && json["version"] == "1.2.0")

        let file = try temporaryFolder().appending(path: "d.zip")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        try Data("ZIPBYTES".utf8).write(to: file)
        try await feedback("https://example.com/feedback").send(message: "Hi", email: "sam@example.com", diagnostics: file)
        let form = try #require(StubServer.seen.withLock { $0 })
        let boundary = try #require(form.type.split(separator: "boundary=").last)
        #expect(form.body.hasPrefix("--\(boundary)\r\n") && form.body.hasSuffix("\r\nZIPBYTES\r\n--\(boundary)--\r\n") && form.body.contains("name=\"email\"\r\n\r\nsam@example.com\r\n"))
    }

    @Test func saysWhyItCannotSend() async throws {
        await #expect { try await feedback(nil).send(message: "Hi", email: nil, diagnostics: nil) } throws: { ($0 as? ShellError)?.kind == .unavailable }
        await #expect { try await feedback("http://example.com").send(message: "Hi", email: nil, diagnostics: nil) } throws: { ($0 as? ShellError)?.kind == .unavailable }
        await #expect { try await feedback("https://example.com").send(message: "  ", email: nil, diagnostics: nil) } throws: { ($0 as? ShellError)?.kind == .invalid }
        StubServer.status.withLock { $0 = 500 }
        await #expect { try await feedback("https://example.com").send(message: "Hi", email: nil, diagnostics: nil) } throws: { ($0 as? ShellError)?.kind == .failed }
    }
}

@MainActor @Suite struct MoverTests {
    func app(in folder: URL, version: String = "1.2.0", id: String = "com.example.starter", mark: String) throws -> URL {
        let app = folder.appending(path: "Starter.app", directoryHint: .isDirectory), contents = app.appending(path: "Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        let info = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version, "CFBundlePackageType": "APPL"]
        try PropertyListEncoder().encode(info).write(to: contents.appending(path: "Info.plist"))
        try Data(mark.utf8).write(to: contents.appending(path: "mark"))
        return app
    }

    @Test func offersOnlyFromTemporaryPlaces() {
        let downloads = URL(filePath: "/Users/example-person/Downloads/", directoryHint: .isDirectory)
        func offers(_ path: String) -> Bool { ApplicationMover.isTemporaryPlace(URL(filePath: path, directoryHint: .isDirectory), downloads: downloads) }
        #expect(offers("/Users/example-person/Downloads/Starter.app") && offers("/private/var/folders/x/AppTranslocation/1/d/Starter.app"))
        #expect(!offers("/Applications/Starter.app") && !offers("/Users/example-person/Applications/Starter.app") && !offers("/Volumes/Work/Starter.app"))
        // Tests are a debug build outside a bundle.
        #expect(!ApplicationMover(identity: identity, paths: AppPaths(root: downloads)).shouldOffer)
    }

    @Test func replacesAnOlderCopyAndNothingElse() throws {
        let root = try temporaryFolder(); defer { try? FileManager.default.removeItem(at: root) }
        let from = root.appending(path: "Downloads"), applications = root.appending(path: "Applications", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: applications, withIntermediateDirectories: true)
        let source = try app(in: from, mark: "new"), quarantine = Array("0081;0;Test;".utf8)
        #expect(setxattr(source.path, "com.apple.quarantine", quarantine, quarantine.count, 0, 0) == 0)
        var opened: [URL] = []
        func mover(genuine: Bool = true) -> ApplicationMover {
            ApplicationMover(identity: identity, bundle: source, folders: [applications], canOffer: true, isSameApp: { _ in genuine }, relaunch: { opened.append($0) })
        }
        let target = applications.appending(path: "Starter.app"), mark = target.appending(path: "Contents/mark")

        #expect(throws: ShellError.self) { try mover(genuine: false).move() }
        #expect(try FileManager.default.contentsOfDirectory(atPath: applications.path).isEmpty)

        try mover().move()
        #expect(try String(contentsOf: mark, encoding: .utf8) == "new" && opened.count == 1)
        #expect(getxattr(target.path, "com.apple.quarantine", nil, 0, 0, 0) == -1)
        #expect(FileManager.default.fileExists(atPath: source.path))

        for (version, id, allowed) in [("1.1.0", identity.bundleID, true), ("1.10.0", identity.bundleID, false), ("1.0.0", "com.other.app", false)] {
            try FileManager.default.removeItem(at: target)
            _ = try app(in: applications, version: version, id: id, mark: "old")
            if allowed { try mover().move() } else { #expect(throws: ShellError.self) { try mover().move() } }
            #expect(try String(contentsOf: mark, encoding: .utf8) == (allowed ? "new" : "old"))
            #expect(try FileManager.default.contentsOfDirectory(atPath: applications.path) == ["Starter.app"])
        }
    }
}

@MainActor @Suite struct NetworkTests {
    @Test(.timeLimit(.minutes(1))) func recheckAnswers() async {
        let monitor = NetworkMonitor()
        #expect(await monitor.recheck() == monitor.isOnline)
    }
}

#if DEBUG
@MainActor @Suite struct AgentTestChannelTests {
    /// The real client script against the real socket.
    @Test func scriptDrivesTheApp() async throws {
        let paths = AppPaths(root: try temporaryFolder(), isIsolated: true)
        defer { try? FileManager.default.removeItem(at: paths.root) }
        var ran: [String] = [], opened: [Route] = []
        let handlers = AgentTestHandlers(
            commands: { [AgentTestCommand(id: "new", title: "New", isEnabled: true), AgentTestCommand(id: "off", title: "Off", isEnabled: false)] },
            run: { ran.append($0) }, open: { opened.append($0) }, state: { ["page": "home", "note": "ü \"quoted\"\nline"] })
        #expect(try AgentTestChannel(identity: identity, paths: paths, handlers: handlers, environment: [:]) == nil)
        var channel = try AgentTestChannel(identity: identity, paths: paths, handlers: handlers, environment: [AgentTestChannel.variable: "1"])
        let socket = try #require(channel?.socketURL)
        #expect(try FileManager.default.attributesOfItem(atPath: socket.path)[.posixPermissions] as? Int == 0o600)

        let script = URL(filePath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent().appending(path: "../../scripts/agent").standardizedFileURL.path
        func agent(_ arguments: String...) async throws -> (status: Int32, output: String) {
            try await run("/usr/bin/python3", [script, "--dir", paths.root.path] + arguments)
        }
        #expect(try await JSONValue(parsing: agent("state").output)["note"] == "ü \"quoted\"\nline")
        #expect(try await JSONValue(parsing: agent("commands").output).arrayValue?.count == 2)
        #expect(try await agent("run", "new").status == 0 && ran == ["new"])
        #expect(try await agent("run", "off").status != 0 && ran == ["new"])
        #expect(try await agent("open", "starter://projects/2").status == 0 && opened == [Route("projects", item: "2")])
        #expect(try await agent("open", "https://example.com").status != 0)
        #expect(try await agent("nonsense").status != 0)

        channel = nil
        #expect(!FileManager.default.fileExists(atPath: socket.path))
        #expect(try await agent("state").output.contains("not listening"))
    }
}
#endif
