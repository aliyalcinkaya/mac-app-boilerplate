import CryptoKit
import Foundation
import ShellCore

/// What a licence key says. Dates are to the second; expiry is the first moment the key no longer works.
public struct Licence: Codable, Sendable, Hashable {
    public var name: String
    public var issued: Date
    /// The updater does not offer versions released after this. Nil covers every version. A version that the person installs by hand
    /// still runs: to refuse it, compare your build's date with this in `LicenceState.licensed`.
    public var updatesUntil: Date?
    /// Nil never expires.
    public var expires: Date?
    public init(name: String, issued: Date = .now, updatesUntil: Date? = nil, expires: Date? = nil) {
        self.name = name; self.issued = issued; self.updatesUntil = updatesUntil; self.expires = expires
    }
}

/// Makes and checks licence keys. A key is `L1.<payload>.<signature>`: base64url JSON, and an Ed25519 signature
/// over everything before the last dot. The app holds only the public key; keep the private key off the app and out of git.
public enum LicenceKeys {
    private static let version = "L1"

    /// Both halves as base64 text.
    public static func makeKeyPair() -> (privateKey: String, publicKey: String) {
        let key = Curve25519.Signing.PrivateKey()
        return (key.rawRepresentation.base64EncodedString(), key.publicKey.rawRepresentation.base64EncodedString())
    }

    public static func issue(_ licence: Licence, privateKey: String) throws -> String {
        guard let raw = Data(base64Encoded: privateKey.trimmingCharacters(in: .whitespacesAndNewlines)),
              let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else {
            throw ShellError(.invalid, String(localized: "The private key is not a valid signing key."))
        }
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = .sortedKeys
        let signed = version + "." + base64URL(try encoder.encode(licence))
        return signed + "." + base64URL(try key.signature(for: Data(signed.utf8)))
    }

    /// The licence inside a key signed for this public key. Does not look at expiry.
    public static func verify(_ key: String, publicKey: String) throws -> Licence {
        try verify(key, publicKey: signingKey(publicKey))
    }

    static func signingKey(_ text: String) throws -> Curve25519.Signing.PublicKey {
        guard let raw = Data(base64Encoded: text), let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else {
            throw ShellError(.invalid, String(localized: "The app’s public license key is not valid."))
        }
        return key
    }

    static func verify(_ key: String, publicKey: Curve25519.Signing.PublicKey) throws -> Licence {
        // Mail apps wrap long keys, so spaces and line breaks do not count.
        let parts = key.filter { !$0.isWhitespace }.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        guard parts.count == 3, parts[0] == version, let payload = data(base64URL: parts[1]), let signature = data(base64URL: parts[2]),
              publicKey.isValidSignature(signature, for: Data("\(parts[0]).\(parts[1])".utf8)),
              let licence = try? decoder.decode(Licence.self, from: payload) else {
            throw ShellError(.invalid, String(localized: "This license key is not valid."),
                             recovery: String(localized: "Check that you copied the whole key."))
        }
        return licence
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
    }
    private static func data(base64URL text: String) -> Data? {
        let plain = text.replacing("-", with: "+").replacing("_", with: "/")
        return Data(base64Encoded: plain + String(repeating: "=", count: (4 - plain.count % 4) % 4))
    }
}

/// The licence on this Mac, checked offline.
///
/// The trial lives in the secret store, so deleting the data folder does not restart it. It begins the first time `state()`
/// finds neither a key nor a trial, so skipping the first-run screens does not avoid it.
/// "Delete all my data" must not wipe that store, or it hands out a new trial and loses a paid key: give the licence one of its
/// own, `KeychainStore(identity:paths:suffix: "licence")`, and leave it out of the vault's parts.
public final class LicenceManager: LicenceManaging, @unchecked Sendable { // `lock` guards every read and write of the Keychain items.
    private static let day: TimeInterval = 86_400

    /// Counts time used instead of comparing with a start date: turning the clock back then gains nothing. Counting goes on from the
    /// earlier date, so a clock that was wrong for a while and is then put right counts those days twice. Keeping the later date instead
    /// would stop the trial for as long as the clock stays back.
    struct Trial: Codable { var used: TimeInterval; var lastSeen: Date }

    private let publicKey: Curve25519.Signing.PublicKey
    private let secrets: any SecretStore
    private let trialDays: Int
    private let now: @Sendable () -> Date
    private let lock = NSLock()

    /// Throws when `publicKey` (from `LicenceKeys.makeKeyPair`) is not a key.
    public init(publicKey: String, secrets: any SecretStore, trialDays: Int = 14, now: @escaping @Sendable () -> Date = { .now }) throws {
        self.publicKey = try LicenceKeys.signingKey(publicKey)
        self.secrets = secrets; self.trialDays = trialDays; self.now = now
    }

    public func state() -> LicenceState {
        lock.withLock {
            do {
                if let key = try secrets.secret(for: SecretKey.licence) { return try check(LicenceKeys.verify(key, publicKey: publicKey)) }
            } catch let error as ShellError where error.kind == .invalid {
                return .invalid(error.message)
            } catch {
                return .invalid(String(localized: "The license could not be read from this Mac’s Keychain."))
            }
            // A trial that can't be saved would never end, so it does not count.
            do { return try trial() } catch { return .invalid(String(localized: "The trial could not be read from this Mac’s Keychain.")) }
        }
    }

    public func startTrial() throws {
        if case .trialEnded = try lock.withLock({ try trial() }) {
            throw ShellError(.notAllowed, String(localized: "The trial on this Mac has ended."),
                             recovery: String(localized: "Enter a license key to keep using the app."))
        }
    }

    public func activate(_ key: String) throws -> LicenceState {
        try lock.withLock {
            let state = try check(LicenceKeys.verify(key, publicKey: publicKey))
            try secrets.set(key.filter { !$0.isWhitespace }, for: SecretKey.licence)
            return state
        }
    }

    public func deactivate() throws { try lock.withLock { try secrets.delete(SecretKey.licence) } }

    private func check(_ licence: Licence) throws -> LicenceState {
        if let expires = licence.expires {
            if now() >= expires {
                throw ShellError(.invalid, String(localized: "This license expired on \(expires.formatted(date: .long, time: .omitted))."))
            }
            // Only a key that expires gains from a clock set back; a day covers time zones and small drift.
            if now() < licence.issued - Self.day {
                throw ShellError(.invalid, String(localized: "This Mac’s date is earlier than the license. Correct the date in System Settings."))
            }
        }
        return .licensed(name: licence.name, updatesUntil: licence.updatesUntil)
    }

    private func trial() throws -> LicenceState {
        let date = now()
        var trial = Trial(used: 0, lastSeen: date)
        var needsSave = true
        if let text = try secrets.secret(for: SecretKey.licenceTrial) {
            guard let saved = try? JSONDecoder().decode(Trial.self, from: Data(text.utf8)) else { return .trialEnded }
            let passed = date.timeIntervalSince(saved.lastSeen)
            trial.used = saved.used + max(0, passed)
            // The state is asked for often; the Keychain need not be written each time.
            needsSave = passed < 0 || passed >= 3600
        }
        if needsSave { try secrets.set(String(decoding: try JSONEncoder().encode(trial), as: UTF8.self), for: SecretKey.licenceTrial) }
        let left = Int((Double(trialDays) - trial.used / Self.day).rounded(.up))
        return left > 0 ? .trial(daysLeft: left) : .trialEnded
    }
}
