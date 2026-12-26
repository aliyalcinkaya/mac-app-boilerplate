import AppKit
import AuthenticationServices
import Network
import ShellCore

/// Opens the system sign-in sheet at a URL and returns the address it ends on. Throws `CancellationError` when the person closes it.
typealias SignInBrowser = @MainActor @Sendable (_ url: URL, _ scheme: String) async throws -> URL

@MainActor final class BrowserSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?
    private var continuation: CheckedContinuation<URL, any Error>?

    static func open(_ url: URL, scheme: String) async throws -> URL {
        let sheet = BrowserSignIn()
        return try await withTaskCancellationHandler {
            try await sheet.run(url, scheme: scheme)
        } onCancel: { Task { @MainActor in sheet.finish(.failure(CancellationError())) } }
    }

    private func run(_ url: URL, scheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            guard !Task.isCancelled else { return continuation.resume(throwing: CancellationError()) }
            self.continuation = continuation
            // The sheet calls back on a queue of its own.
            let session = ASWebAuthenticationSession(url: url, callback: .customScheme(scheme)) { @Sendable callback, error in
                let result: Result<URL, any Error> = if let callback { .success(callback) }
                    else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin { .failure(CancellationError()) }
                    else { .failure(ShellError(.failed, String(localized: "The sign-in did not finish."), recovery: error?.localizedDescription)) }
                Task { @MainActor in self.finish(result) }
            }
            session.presentationContextProvider = self
            self.session = session
            if !session.start() { finish(.failure(ShellError(.unavailable, String(localized: "The sign-in window could not open.")))) }
        }
    }

    private func finish(_ result: Result<URL, any Error>) {
        guard let continuation else { return }
        self.continuation = nil
        session?.cancel()
        session = nil
        continuation.resume(with: result)
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: \.isVisible) ?? ASPresentationAnchor()
    }
}

/// Receives one sign-in reply at `http://127.0.0.1:<port>/`. Only this Mac can reach it.
final class LoopbackListener: Sendable {
    static let path = "/"
    let port: UInt16
    private let listener: NWListener
    private let replies: AsyncStream<URL>

    /// Replies without the right `state` are turned away and do not end the wait: any page or program can send a request here.
    init(state: String, appName: String) async throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        let (replies, reply) = AsyncStream.makeStream(of: URL.self)
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            Self.read(connection, Data()) { request in
                // "GET /?code=… HTTP/1.1"
                let target = request.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                let url = URL(string: "http://127.0.0.1" + target)
                let isOurs = url.map { $0.path == Self.path && URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "state" && $0.value == state } == true } ?? false
                let text = isOurs ? String(localized: "You can close this window and go back to \(appName).") : String(localized: "This page is not available.")
                let body = Data("<!doctype html><meta charset=\"utf-8\"><title></title><p style=\"font:17px system-ui;margin:20vh auto;text-align:center\">\(text)</p>".utf8)
                let head = "HTTP/1.1 \(isOurs ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in
                    connection.cancel()
                    if isOurs, let url { reply.yield(url) }
                })
            }
        }
        let (states, state) = AsyncThrowingStream.makeStream(of: UInt16.self)
        listener.stateUpdateHandler = { [weak listener] now in
            switch now {
            case .ready: state.yield(listener?.port?.rawValue ?? 0); state.finish()
            case .failed(let error), .waiting(let error): state.finish(throwing: error)
            case .cancelled: state.finish(); reply.finish()
            default: break
            }
        }
        listener.start(queue: .global())
        guard let port = try? await states.first(where: { _ in true }), port != 0 else {
            listener.cancel()
            throw ShellError(.unavailable, String(localized: "The app could not wait for the sign-in reply on this Mac."))
        }
        self.port = port; self.listener = listener; self.replies = replies
    }

    deinit { listener.cancel() }

    func callback() async throws -> URL {
        for await url in replies { return url }
        throw CancellationError()
    }

    private static func read(_ connection: NWConnection, _ earlier: Data, then handle: @escaping @Sendable (String) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, isComplete, error in
            let all = earlier + (data ?? Data())
            if all.range(of: Data("\r\n\r\n".utf8)) != nil { handle(String(decoding: all, as: UTF8.self)) }
            else if isComplete || error != nil || all.count > 65_536 { connection.cancel() }
            else { read(connection, all, then: handle) }
        }
    }
}
