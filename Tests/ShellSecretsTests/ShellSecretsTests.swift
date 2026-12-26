import Foundation
import ShellCore
import Testing
@testable import ShellSecrets

/// Real Keychain calls under a service name made up for each test, removed at the end.
@Suite(.serialized) struct KeychainStoreTests {
    private func withStore(authenticate: @escaping @Sendable (String) async throws -> Void = { _ in },
                           _ body: (KeychainStore, String) async throws -> Void) async throws {
        let service = "mac-app-boilerplate.tests.\(UUID().uuidString)"
        let store = KeychainStore(service: service, authenticate: authenticate)
        do { try await body(store, service) } catch { try? store.deleteAll(); throw error }
        try store.deleteAll()
    }

    @Test func savesReplacesAndDeletes() async throws {
        try await withStore { store, _ in
            #expect(try store.secret(for: "a") == nil)
            try store.set("first", for: "a")
            try store.set("second — ü", for: "a")
            #expect(try store.secret(for: "a") == "second — ü")
            try store.delete("a")
            try store.delete("a")
            #expect(try store.secret(for: "a") == nil)
        }
    }

    @Test func deleteAllLeavesOtherServicesAlone() async throws {
        try await withStore { store, _ in
            try await withStore { other, _ in
                for key in ["a", "b", "c"] { try store.set("x", for: key) }
                try other.set("kept", for: "a")
                try store.deleteAll()
                for key in ["a", "b", "c"] { #expect(try store.secret(for: key) == nil) }
                #expect(try other.secret(for: "a") == "kept")
            }
        }
    }

    @Test func aTestRunnerHasNoEntitlementSoItUsesTheLoginKeychain() async throws {
        try await withStore { store, _ in #expect(store.location == .login && store.storageNote == KeychainStore.Location.login.explanation) }
    }

    @Test func revealNeedsThePerson() async throws {
        try await withStore(authenticate: { reason in
            if reason == "refuse" { throw ShellError(.notAllowed, "refused") }
        }) { store, _ in
            try store.set("shown", for: "a")
            #expect(try await store.reveal("a", reason: "show") == "shown")
            await #expect(throws: ShellError(.notAllowed, "refused")) { try await store.reveal("a", reason: "refuse") }
        }
    }

    /// An item another program made is what a rebuilt local app finds: reading it needs a system prompt.
    @Test func backgroundReadFailsInsteadOfPrompting() async throws {
        try await withStore { store, service in
            let tool = try Process.run(URL(filePath: "/usr/bin/security"),
                                       arguments: ["add-generic-password", "-s", service, "-a", "a", "-w", "not-a-secret"])
            tool.waitUntilExit()
            try #require(tool.terminationStatus == 0)
            let error = #expect(throws: ShellError.self) { try store.secret(for: "a") }
            #expect(error?.kind == .notAllowed)
            // Entering the key again takes the item over.
            try store.set("mine", for: "a")
            #expect(try store.secret(for: "a") == "mine")
        }
    }

    @Test func aBuildWithItsOwnFolderHasItsOwnSecrets() throws {
        let identity = AppIdentity(name: "Test", bundleID: "mac-app-boilerplate.tests.\(UUID().uuidString)", urlScheme: "t", version: "1", build: "1")
        let real = KeychainStore(identity: identity, paths: AppPaths(root: URL(filePath: "/tmp/a")))
        let preview = KeychainStore(identity: identity, paths: AppPaths(root: URL(filePath: "/tmp/b"), isIsolated: true))
        defer { try? real.deleteAll(); try? preview.deleteAll() }
        try preview.set("preview", for: "k")
        #expect(try real.secret(for: "k") == nil)
        #expect(try preview.secret(for: "k") == "preview")
    }

    @Test(arguments: [true, false]) func deletingEverythingLeavesTheLicence(isolated: Bool) throws {
        let identity = AppIdentity(name: "Test", bundleID: "mac-app-boilerplate.tests.\(UUID().uuidString)", urlScheme: "t", version: "1", build: "1")
        let paths = AppPaths(root: URL(filePath: "/tmp/a"), isIsolated: isolated)
        let secrets = KeychainStore(identity: identity, paths: paths), licence = KeychainStore(identity: identity, paths: paths, suffix: "licence")
        defer { try? secrets.deleteAll(); try? licence.deleteAll() }
        try licence.set("trial", for: SecretKey.licenceTrial); try secrets.set("key", for: SecretKey.agentAPIKey)
        #expect(try secrets.secret(for: SecretKey.licenceTrial) == nil)
        try secrets.deleteAll()
        #expect(try secrets.secret(for: SecretKey.agentAPIKey) == nil)
        #expect(try licence.secret(for: SecretKey.licenceTrial) == "trial")
    }
}
