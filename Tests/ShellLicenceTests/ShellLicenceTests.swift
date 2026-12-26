import Foundation
import ShellCore
import Synchronization
import Testing
@testable import ShellLicence

private final class FakeSecrets: SecretStore {
    let values = Mutex<[String: String]>([:])
    let broken = Mutex(false)
    private func gate() throws { if broken.withLock({ $0 }) { throw ShellError(.failed, "locked") } }
    func set(_ secret: String, for key: String) throws { try gate(); values.withLock { $0[key] = secret } }
    func secret(for key: String) throws -> String? { try gate(); return values.withLock { $0[key] } }
    func delete(_ key: String) throws { try gate(); values.withLock { $0[key] = nil } }
    func deleteAll() throws { values.withLock { $0 = [:] } }
    func reveal(_ key: String, reason: String) async throws -> String? { try secret(for: key) }
}

private final class Clock: Sendable {
    let date = Mutex(Date(timeIntervalSince1970: 1_800_000_000))
    var now: Date { date.withLock { $0 } }
    func move(days: Double) { date.withLock { $0 += days * 86_400 } }
}

struct LicenceTests {
    private let secrets = FakeSecrets(), clock = Clock(), pair = LicenceKeys.makeKeyPair()
    private func manager() throws -> LicenceManager {
        try LicenceManager(publicKey: pair.publicKey, secrets: secrets, now: { [clock] in clock.now })
    }

    @Test func keyRoundTripsAndSurvivesWrapping() throws {
        let licence = Licence(name: "Zoë & Søns", issued: clock.now, updatesUntil: clock.now + 1000, expires: clock.now + 2000)
        let key = try LicenceKeys.issue(licence, privateKey: pair.privateKey)
        let wrapped = "  " + key.prefix(40) + "\n " + key.dropFirst(40) + "\n"
        #expect(try LicenceKeys.verify(wrapped, publicKey: pair.publicKey) == licence)
    }

    @Test func rejectsChangedForeignAndBrokenKeys() throws {
        let key = try LicenceKeys.issue(Licence(name: "A", issued: clock.now), privateKey: pair.privateKey)
        let richer = try LicenceKeys.issue(Licence(name: "B", issued: clock.now), privateKey: LicenceKeys.makeKeyPair().privateKey)
        let parts = key.split(separator: "."), other = richer.split(separator: ".")
        for bad in [richer, "\(parts[0]).\(other[1]).\(parts[2])", "L2.\(parts[1]).\(parts[2])", String(key.dropLast(4)), "", "..", "hello"] {
            #expect(throws: ShellError.self) { try LicenceKeys.verify(bad, publicKey: pair.publicKey) }
            #expect(throws: ShellError.self) { try manager().activate(bad) }
        }
        #expect(secrets.values.withLock { $0[SecretKey.licence] } == nil)
        #expect(throws: ShellError.self) { try LicenceManager(publicKey: "nope", secrets: secrets) }
        #expect(throws: ShellError.self) { try LicenceKeys.issue(Licence(name: "A"), privateKey: "nope") }
    }

    @Test func activateExpireDeactivate() throws {
        let manager = try manager()
        let key = try LicenceKeys.issue(Licence(name: "Ada", issued: clock.now, expires: clock.now + 10 * 86_400), privateKey: pair.privateKey)
        #expect(try manager.activate(key) == .licensed(name: "Ada", updatesUntil: nil))
        #expect(manager.state() == .licensed(name: "Ada", updatesUntil: nil))
        clock.move(days: -30)
        #expect(!manager.state().allowsUse)
        clock.move(days: 41)
        #expect(!manager.state().allowsUse)
        #expect(throws: ShellError.self) { try manager.activate(key) }
        try manager.deactivate()
        #expect(manager.state() == .trial(daysLeft: 14))
    }

    @Test func perpetualKeyIgnoresTheClock() throws {
        let manager = try manager()
        _ = try manager.activate(LicenceKeys.issue(Licence(name: "Ada", issued: clock.now), privateKey: pair.privateKey))
        clock.move(days: -4000)
        #expect(manager.state().allowsUse)
        clock.move(days: 9000)
        #expect(manager.state().allowsUse)
    }

    @Test func trialRunsOutOnceAndOutlivesTheManager() throws {
        #expect(try manager().state() == .trial(daysLeft: 14))
        clock.move(days: 0.5)
        #expect(try manager().state() == .trial(daysLeft: 14))
        clock.move(days: 13)
        #expect(try manager().state() == .trial(daysLeft: 1))
        try manager().startTrial()
        #expect(try manager().state() == .trial(daysLeft: 1))
        clock.move(days: 0.6)
        #expect(try manager().state() == .trialEnded)
        #expect(throws: ShellError.self) { try manager().startTrial() }
    }

    @Test func shortVisitsStillAddUp() throws {
        let manager = try manager()
        for _ in 0..<(24 * 6) { _ = manager.state(); clock.move(days: 1.0 / 144) } // every ten minutes for a day
        clock.move(days: 0.01)
        #expect(manager.state() == .trial(daysLeft: 13))
    }

    @Test func turningTheClockBackGainsNothing() throws {
        let manager = try manager()
        _ = manager.state()
        clock.move(days: 10)
        #expect(manager.state() == .trial(daysLeft: 4))
        clock.move(days: -300)
        #expect(manager.state() == .trial(daysLeft: 4))
        clock.move(days: 3)
        #expect(manager.state() == .trial(daysLeft: 1))
        clock.move(days: 1)
        #expect(manager.state() == .trialEnded)
        clock.move(days: -20)
        #expect(manager.state() == .trialEnded)
    }

    @Test func unreadableKeychainDoesNotGiveAFreeTrial() throws {
        let manager = try manager()
        secrets.broken.withLock { $0 = true }
        #expect(!manager.state().allowsUse)
        #expect(throws: ShellError.self) { try manager.startTrial() }
        secrets.broken.withLock { $0 = false }
        #expect(manager.state() == .trial(daysLeft: 14))
    }
}
