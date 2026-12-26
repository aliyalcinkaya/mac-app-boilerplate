#if DEBUG
import AppKit
import ScreenCaptureKit
import ShellCore

/// A command as `scripts/agent commands` lists it.
public struct AgentTestCommand: Codable, Sendable {
    public var id: String
    public var title: String
    public var isEnabled: Bool
    public init(id: String, title: String, isEnabled: Bool) { self.id = id; self.title = title; self.isEnabled = isEnabled }
}

/// What the app lets a coding agent do. Taking pictures of windows is built in.
@MainActor public struct AgentTestHandlers {
    public var commands: () -> [AgentTestCommand]
    public var run: (_ commandID: String) async throws -> Void
    public var open: (Route) throws -> Void
    public var state: () -> JSONValue
    public init(commands: @escaping () -> [AgentTestCommand], run: @escaping (String) async throws -> Void,
                open: @escaping (Route) throws -> Void, state: @escaping () -> JSONValue) {
        self.commands = commands; self.run = run; self.open = open; self.state = state
    }
}

/// Lets a coding agent drive a debug build, without screen recording or Accessibility permission. `scripts/agent` is the client.
///
/// Release builds do not contain it, and debug builds start it only when `SHELL_AGENT_CHANNEL=1` is set. It is a Unix socket in the
/// data folder that only this account can open. Each connection sends one line, `{"method": "...", "params": {...}}`, and gets one
/// line back, `{"result": ...}` or `{"error": "..."}`. Methods: commands, run {id}, open {url}, state, windows, screenshot {window?}.
@MainActor public final class AgentTestChannel {
    public static let variable = "SHELL_AGENT_CHANNEL"
    public let socketURL: URL
    private let handlers: AgentTestHandlers
    private let scheme: String
    private let listener: DispatchSourceRead

    /// Nil unless the environment asks for it. Keep the value for as long as the app runs.
    public init?(identity: AppIdentity, paths: AppPaths, handlers: AgentTestHandlers,
                 environment: [String: String] = ProcessInfo.processInfo.environment) throws {
        guard environment[Self.variable] == "1" else { return nil }
        socketURL = paths.agentSocket
        self.handlers = handlers; scheme = identity.urlScheme
        let fd = try Self.listen(at: socketURL.path(percentEncoded: false))
        listener = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        listener.setCancelHandler { close(fd) }
        listener.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                let connection = accept(fd, nil, nil)
                guard connection >= 0 else { return }
                guard let self else { close(connection); return }
                self.serve(connection)
            }
        }
        listener.activate()
        ShellLog.logger("agent-test").notice("Test channel is open")
    }

    isolated deinit { listener.cancel(); unlink(socketURL.path(percentEncoded: false)) }

    private static func listen(at path: String) throws -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else {
            throw ShellError(.invalid, "The data folder’s path is too long for a socket.", recovery: "Set \(AppPaths.overrideVariable) to a shorter one.")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        unlink(path) // Left behind by a launch that crashed.
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        // Not umask, which would change files that other threads make at this moment. Every connection's account is checked as well.
        guard fd >= 0, bound == 0, chmod(path, 0o600) == 0, Darwin.listen(fd, 8) == 0 else {
            let reason = String(cString: strerror(errno))
            if fd >= 0 { close(fd) }
            throw ShellError(.failed, "The test channel could not open: \(reason)")
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        _ = fcntl(fd, F_SETFL, O_NONBLOCK) // A client that gave up must not block the main thread in accept.
        return fd
    }

    private func serve(_ connection: Int32) {
        var user = uid_t.max, group = gid_t.max, on: Int32 = 1
        guard getpeereid(connection, &user, &group) == 0, user == geteuid() else { close(connection); return }
        setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        _ = fcntl(connection, F_SETFD, FD_CLOEXEC)
        _ = fcntl(connection, F_SETFL, 0) // Accepted sockets inherit O_NONBLOCK.
        let handle = FileHandle(fileDescriptor: connection, closeOnDealloc: true)
        Task {
            // Reading and writing wait for the client, so they stay off the main thread.
            guard let line = await Task.detached(operation: { Self.readLine(handle) }).value else { return }
            var reply: [String: JSONValue]
            do { reply = ["result": try await answer(try JSONDecoder().decode(JSONValue.self, from: line))] }
            catch { reply = ["error": .string(ShellError.wrap(error).message)] }
            let data = Data((JSONValue.object(reply).canonicalText + "\n").utf8)
            await Task.detached { try? handle.write(contentsOf: data) }.value
        }
    }

    private nonisolated static func readLine(_ handle: FileHandle) -> Data? {
        var data = Data()
        while data.count < 1_000_000, let next = try? handle.read(upToCount: 1), !next.isEmpty {
            if next == Data([10]) { return data }
            data += next
        }
        return nil
    }

    private func answer(_ request: JSONValue) async throws -> JSONValue {
        let params = request["params"]
        switch request["method"]?.stringValue {
        case "commands":
            return .array(handlers.commands().map { ["id": .string($0.id), "title": .string($0.title), "enabled": .bool($0.isEnabled)] })
        case "run":
            guard let id = params?["id"]?.stringValue, let command = handlers.commands().first(where: { $0.id == id }) else {
                throw ShellError(.notFound, "There is no such command. Ask for `commands`.")
            }
            guard command.isEnabled else { throw ShellError(.notAllowed, "\(id) is not available right now.") }
            try await handlers.run(id)
            return true
        case "open":
            guard let link = params?["url"]?.stringValue, let url = URL(string: link), let route = Route(url: url, scheme: scheme) else {
                throw ShellError(.invalid, "Give a link such as \(scheme)://home.")
            }
            try handlers.open(route)
            return true
        case "state": return handlers.state()
        case "windows": return .array(Self.windows.map(Self.describe))
        case "screenshot": return try await screenshot(params?["window"]?.numberValue)
        default: throw ShellError(.notFound, "Methods: commands, run, open, state, windows, screenshot.")
        }
    }

    // MARK: Windows

    private static var windows: [NSWindow] { NSApp?.orderedWindows.filter(\.isVisible) ?? [] }

    private static func describe(_ window: NSWindow) -> JSONValue {
        ["number": .number(Double(window.windowNumber)), "title": .string(window.title), "key": .bool(window.isKeyWindow),
         "width": .number(window.frame.width), "height": .number(window.frame.height)]
    }

    /// The front window, or the one with this number, as base64 PNG.
    private func screenshot(_ number: Double?) async throws -> JSONValue {
        let found = number.map { n in Self.windows.first { Double($0.windowNumber) == n } } ?? NSApp?.keyWindow ?? Self.windows.first
        guard let window = found else { throw ShellError(.notFound, "There is no such window open.") }
        let image: CGImage
        // An app may capture its own windows without asking. This picture has web views and glass, which drawing the views misses.
        if let own = try? await SCShareableContent.currentProcess.windows.first(where: { $0.windowID == CGWindowID(window.windowNumber) }),
           let captured = try? await Self.capture(own, scale: window.backingScaleFactor) {
            image = captured
        } else {
            guard let view = window.contentView?.superview ?? window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                throw ShellError(.failed, "The window could not be drawn.")
            }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let drawn = rep.cgImage else { throw ShellError(.failed, "The window could not be drawn.") }
            image = drawn
        }
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw ShellError(.failed, "The picture could not be saved as PNG.")
        }
        return ["window": Self.describe(window), "png": .string(png.base64EncodedString())]
    }

    private static func capture(_ window: SCWindow, scale: CGFloat) async throws -> CGImage {
        let configuration = SCStreamConfiguration()
        configuration.width = Int(window.frame.width * scale); configuration.height = Int(window.frame.height * scale)
        configuration.showsCursor = false; configuration.ignoreShadowsSingleWindow = true
        return try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration)
    }
}
#endif
