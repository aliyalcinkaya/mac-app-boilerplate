import CryptoKit
import Foundation
import ShellCore

/// What the Keychain holds for one connection.
struct Credential: Codable, Equatable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date?
    /// Those of a `FormConnector`. Without a browser sign-in they are all there is, and `accessToken` is empty.
    var answers: [String: String]?

    /// What the connector gets.
    var token: String { answers.map { ConnectorForm.token($0, accessToken: accessToken.isEmpty ? nil : accessToken) } ?? accessToken }
    func isExpired(within seconds: TimeInterval = 0) -> Bool { expiresAt.map { $0 < .now.addingTimeInterval(seconds) } ?? false }
}

struct OAuthClient: Codable, Equatable {
    var id: String
    var secret: String?
}

/// One sign-in attempt: OAuth 2 authorization code with PKCE (RFC 7636) and a state check.
struct OAuthAttempt: Sendable {
    let verifier = OAuthAttempt.randomText(), state = OAuthAttempt.randomText()

    private static func randomText() -> String {
        var generator = SystemRandomNumberGenerator()
        return base64URL(Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
    }

    static func challenge(for verifier: String) -> String { base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) }

    func authorizeURL(_ provider: OAuthProvider, client: OAuthClient, redirect: String) -> URL {
        var items = [("response_type", "code"), ("client_id", client.id), ("redirect_uri", redirect), ("state", state),
                     ("code_challenge", Self.challenge(for: verifier)), ("code_challenge_method", "S256")]
        if !provider.scopes.isEmpty { items.append(("scope", provider.scopes.joined(separator: " "))) }
        var parts = URLComponents(url: provider.authorizeURL, resolvingAgainstBaseURL: false)!
        parts.percentEncodedQuery = [parts.percentEncodedQuery, formEncoded(items)].compactMap(\.self).joined(separator: "&")
        return parts.url!
    }

    /// The code from the address the provider sent the browser to.
    func code(from callback: URL, service: String) throws -> String {
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { items.first { $0.name == name }?.value }
        guard value("state") == state else {
            throw ShellError(.notAllowed, String(localized: "The reply does not belong to this sign-in."), recovery: String(localized: "Start the sign-in again."))
        }
        if let error = value("error") {
            throw error == "access_denied"
                ? ShellError(.notAllowed, String(localized: "\(service) was not given access."))
                : ShellError(.failed, String(localized: "\(service) could not sign you in (\(error))."))
        }
        guard let code = value("code"), !code.isEmpty else {
            throw ShellError(.failed, String(localized: "\(service) sent a reply that could not be read."))
        }
        return code
    }
}

struct TokenEndpoint {
    let provider: OAuthProvider, client: OAuthClient, http: ConnectorHTTP

    func exchange(code: String, attempt: OAuthAttempt, redirect: String) async throws -> Credential {
        try await request([("grant_type", "authorization_code"), ("code", code), ("redirect_uri", redirect), ("code_verifier", attempt.verifier)])
    }

    /// Throws `.signInExpired` when the provider no longer accepts the refresh token.
    func refresh(_ token: String) async throws -> Credential {
        var fresh = try await request([("grant_type", "refresh_token"), ("refresh_token", token)])
        fresh.refreshToken = fresh.refreshToken ?? token // Some providers keep the old one valid and send none.
        return fresh
    }

    private func request(_ fields: [(String, String)]) async throws -> Credential {
        var request = URLRequest(url: provider.tokenURL)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var fields = fields
        if provider.usesBasicClient, let secret = client.secret {
            request.setValue("Basic " + Data("\(client.id):\(secret)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        } else { fields += [("client_id", client.id)] + (client.secret.map { [("client_secret", $0)] } ?? []) }
        request.httpBody = Data(formEncoded(fields).utf8)
        // Codes and refresh tokens may work only once, so this is sent once.
        let (data, response) = try await http.data(request, accepting: [400, 401], tries: 1)
        let reply = try? JSONDecoder().decode(JSONValue.self, from: data)
        if let token = reply?["access_token"]?.stringValue, !token.isEmpty, response.statusCode == 200 {
            let lifetime = reply?["expires_in"].flatMap { $0.numberValue ?? $0.stringValue.flatMap(Double.init) }
            return Credential(accessToken: token, refreshToken: reply?["refresh_token"]?.stringValue, expiresAt: lifetime.map { .now.addingTimeInterval($0) })
        }
        switch reply?["error"]?.stringValue {
        case "invalid_grant", "bad_refresh_token", "bad_verification_code":
            throw ShellError(.signInExpired, String(localized: "\(http.service) no longer accepts this sign-in."), recovery: String(localized: "Reconnect to continue."))
        case "invalid_client", "incorrect_client_credentials", "unauthorized_client":
            throw ShellError(.notAllowed, String(localized: "\(http.service) does not accept the client ID or secret."), recovery: String(localized: "Check both, then sign in again."))
        case let error:
            throw ShellError(.failed, String(localized: "\(http.service) could not sign you in (\(error ?? "code \(response.statusCode)"))."))
        }
    }
}

/// `URLComponents` leaves "+" alone, which servers read as a space.
func formEncoded(_ fields: [(String, String)]) -> String {
    let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    func encoded(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: safe) ?? "" }
    return fields.map { "\(encoded($0.0))=\(encoded($0.1))" }.joined(separator: "&")
}
