import CryptoKit
import Foundation
import LocalAuthentication
import Security
import ShellCore

/// Tokens and keys in the Mac's Keychain, on this Mac only.
///
/// A signed app with a `keychain-access-groups` or application-identifier entitlement uses the data-protection Keychain,
/// where only that app can read its items and macOS never asks. Local and unsigned builds have no such entitlement, so
/// they use the login Keychain; `location` says which. The two do not share items: a secret saved by a local build has to
/// be entered again in the signed app.
public final class KeychainStore: SecretStore {
    public enum Location: String, Sendable {
        case dataProtection, login
        /// For Diagnostics and Settings.
        public var explanation: String {
            switch self {
            case .dataProtection: String(localized: "Keys are kept in the Keychain. Only this app can read them.")
            case .login: String(localized: "Keys are kept in the login Keychain, because this is a local build. macOS may ask before a rebuilt app can read a saved key.")
            }
        }
    }

    public let location: Location
    public var storageNote: String? { location.explanation }
    private let service: String
    private let authenticate: @Sendable (_ reason: String) async throws -> Void

    /// A build with its own data folder (`SHELL_DATA_DIR`) also gets its own secrets, never the real app's.
    ///
    /// Stores with different suffixes share nothing, `deleteAll` included. Give the licence one of its own,
    /// `KeychainStore(identity: identity, paths: paths, suffix: "licence")`, so deleting all data neither removes a paid
    /// key nor starts a new trial.
    public convenience init(identity: AppIdentity, paths: AppPaths, suffix: String? = nil) {
        let folder = SHA256.hash(data: Data(paths.root.standardizedFileURL.path.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        self.init(service: [identity.bundleID, paths.isIsolated ? folder : nil, suffix].compactMap(\.self).joined(separator: "."))
    }

    init(service: String, location: Location? = nil, authenticate: @escaping @Sendable (String) async throws -> Void = KeychainStore.askForTouchID) {
        self.service = service; self.location = location ?? Self.availableLocation(); self.authenticate = authenticate
    }

    /// Asks the Keychain itself: without the entitlement, deleting from the data-protection Keychain fails with one exact
    /// error, even for an item that does not exist. (A lookup only says "not found".)
    private static func availableLocation() -> Location {
        let query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: "probe.\(UUID().uuidString)",
                                      kSecUseDataProtectionKeychain: true]
        return SecItemDelete(query as CFDictionary) == errSecMissingEntitlement ? .login : .dataProtection
    }

    // MARK: SecretStore

    public func set(_ secret: String, for key: String) throws {
        var values: [CFString: Any] = [kSecValueData: Data(secret.utf8)]
        // Readable after the first unlock, so a sync still works while the screen is locked.
        if location == .dataProtection { values[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly }
        try withPrompts(false) {
            // In the login Keychain an item made by an older build would keep that build's access list, so it is replaced.
            if location == .login { try remove(key) } else {
                let status = SecItemUpdate(query(key) as CFDictionary, values as CFDictionary)
                if status != errSecItemNotFound { return try check(status) }
            }
            try check(SecItemAdd(query(key).merging(values) { $1 } as CFDictionary, nil))
        }
    }

    /// Never shows a system prompt. Throws `.notAllowed` when macOS would need one.
    public func secret(for key: String) throws -> String? { try withPrompts(false) { read(key) }.get() }

    public func delete(_ key: String) throws { try withPrompts(false) { try remove(key) } }

    /// Only this app's own items.
    public func deleteAll() throws { try withPrompts(false) { try remove(nil) } }

    public func reveal(_ key: String, reason: String) async throws -> String? {
        try await authenticate(reason)
        // A person is present, so in a local build macOS may show its own Keychain question here. It blocks while it waits.
        return try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { done.resume(with: self.withPrompts(true) { self.read(key) }) }
        }
    }

    // MARK: Keychain calls

    private func query(_ key: String?) -> [CFString: Any] {
        var query: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrSynchronizable: false]
        if let key { query[kSecAttrAccount] = key }
        if location == .dataProtection { query[kSecUseDataProtectionKeychain] = true }
        return query
    }

    private func read(_ key: String) -> Result<String?, any Error> {
        var query = query(key)
        query[kSecReturnData] = true
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecItemNotFound { return .success(nil) }
        return Result {
            try check(status)
            guard let data = found as? Data, let text = String(data: data, encoding: .utf8) else { throw Self.error(errSecDecode) }
            return text
        }
    }

    /// The login Keychain deletes one match at a time; the other deletes all at once.
    private func remove(_ key: String?) throws {
        while true {
            let status = SecItemDelete(query(key) as CFDictionary)
            if status == errSecItemNotFound { return }
            if status == errSecInvalidOwnerEdit, location == .login { try removeOldBuildsItem(key) } else { try check(status) }
        }
    }

    /// macOS will not let a rebuilt local app delete what its earlier build saved, so a key could never be entered again.
    /// Apple's own command line tool may, without a prompt. It gets the service and key names, never a secret.
    private func removeOldBuildsItem(_ key: String?) throws {
        let tool = Process(), done = DispatchSemaphore(value: 0)
        tool.executableURL = URL(filePath: "/usr/bin/security")
        tool.arguments = ["delete-generic-password", "-s", service] + (key.map { ["-a", $0] } ?? [])
        tool.standardOutput = FileHandle.nullDevice; tool.standardError = FileHandle.nullDevice
        tool.terminationHandler = { _ in done.signal() }
        try tool.run()
        done.wait()
        guard tool.terminationStatus == 0 else { throw Self.error(errSecInvalidOwnerEdit) }
    }

    private func check(_ status: OSStatus) throws { if status != errSecSuccess { throw Self.error(status) } }

    private static func error(_ status: OSStatus) -> ShellError {
        switch status {
        case errSecInteractionNotAllowed, errSecInteractionRequired, errSecAuthFailed, errSecUserCanceled, errSecNoAccessForItem, errSecInvalidOwnerEdit:
            ShellError(.notAllowed, String(localized: "macOS did not let the app use this saved key."),
                       recovery: String(localized: "Unlock your Mac and try again, or enter the key again."))
        default:
            ShellError(.failed, String(localized: "The Keychain reported a problem: \(SecCopyErrorMessageString(status, nil) as String? ?? String(status))"))
        }
    }

    // MARK: System prompts

    /// Whether the login Keychain may show its question is one switch for the whole process, so calls take turns.
    private static let promptSwitch = NSLock()

    private func withPrompts<T>(_ allowed: Bool, _ work: () throws -> T) rethrows -> T {
        // The data-protection Keychain has no such question for items saved without access control.
        guard location == .login else { return try work() }
        Self.promptSwitch.lock(); defer { Self.promptSwitch.unlock() }
        // Deprecated along with the login Keychain's own API, and still the only switch that works for it.
        SecKeychainSetUserInteractionAllowed(allowed)
        defer { SecKeychainSetUserInteractionAllowed(true) }
        return try work()
    }

    /// Touch ID, or the Mac's password when there is none.
    private static func askForTouchID(reason: String) async throws {
        do { try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) }
        catch { throw ShellError(.notAllowed, String(localized: "The saved key was not shown."), recovery: error.localizedDescription) }
    }
}
