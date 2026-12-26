import Foundation
import ShellCore

/// Sends feedback to the app maker's own server: JSON, or multipart form data when diagnostics are attached.
///
/// Fields: `message`, `email`, `app`, `version`, `build`, `macos`; the zip is the `diagnostics` file part. Any 2xx answer counts as received.
public struct SystemFeedback: FeedbackSending {
    static let largestAttachment = 25_000_000
    private let identity: AppIdentity
    private let session: URLSession

    public init(identity: AppIdentity, session: URLSession = URLSession(configuration: .ephemeral)) { self.identity = identity; self.session = session }

    public func send(message: String, email: String?, diagnostics: URL?) async throws {
        guard let url = identity.feedbackURL else {
            throw ShellError(.unavailable, String(localized: "This app has no address for feedback."))
        }
        let isLocal = ["localhost", "127.0.0.1"].contains(url.host() ?? "")
        guard url.scheme == "https" || isLocal else {
            throw ShellError(.unavailable, String(localized: "The feedback address is not secure."), recovery: String(localized: "It has to start with https."))
        }
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw ShellError(.invalid, String(localized: "Write a message first.")) }

        var fields = ["message": text, "app": identity.bundleID, "version": identity.version, "build": identity.build,
                      "macos": ProcessInfo.processInfo.operatingSystemVersionString]
        if let email = email?.trimmingCharacters(in: .whitespacesAndNewlines), !email.isEmpty { fields["email"] = email }
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = "POST"
        let body: Data
        if let diagnostics {
            let file = try Data(contentsOf: diagnostics)
            guard file.count <= Self.largestAttachment else {
                throw ShellError(.invalid, String(localized: "The diagnostics are too large to send."), recovery: String(localized: "Send without them."))
            }
            let boundary = "shell-\(UUID().uuidString)"
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            body = Self.multipart(fields, file: file, boundary: boundary)
        } else {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            body = try JSONEncoder().encode(fields)
        }
        let response: URLResponse
        do { (_, response) = try await session.upload(for: request, from: body) } catch { throw ShellError.wrap(error) }
        guard let status = (response as? HTTPURLResponse)?.statusCode, 200..<300 ~= status else {
            throw ShellError(.failed, String(localized: "The feedback was not received."), recovery: String(localized: "Try again later."))
        }
    }

    static func multipart(_ fields: [String: String], file: Data, boundary: String) -> Data {
        var body = Data()
        for (name, value) in fields.sorted(by: { $0.key < $1.key }) {
            body += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8)
        }
        body += Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"diagnostics\"; filename=\"diagnostics.zip\"\r\nContent-Type: application/zip\r\n\r\n".utf8)
        return body + file + Data("\r\n--\(boundary)--\r\n".utf8)
    }
}
