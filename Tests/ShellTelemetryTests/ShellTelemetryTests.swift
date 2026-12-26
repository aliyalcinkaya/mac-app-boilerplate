import Foundation
import ShellCore
import ShellTesting
import Synchronization
import Testing
@testable import ShellTelemetry

private final class Server: Sendable {
    let bodies = Mutex<[JSONValue]>([])
    let status = Mutex<Int?>(200) // nil: offline
    func answer(_ request: URLRequest) throws -> Int {
        guard let status = status.withLock({ $0 }) else { throw URLError(.notConnectedToInternet) }
        let body = try JSONDecoder().decode(JSONValue.self, from: request.httpBody ?? Data())
        bodies.withLock { $0.append(body) }
        return status
    }
    var received: [JSONValue] { bodies.withLock { $0 } }
    var events: [JSONValue] { received.flatMap { $0["events"]?.arrayValue ?? [] } }
}

final class TelemetryTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "telemetry-\(UUID().uuidString)", directoryHint: .isDirectory)
    private let store = InMemoryStore(), server = Server()
    private var paths: AppPaths { AppPaths(root: root) }
    private var queueFile: URL { paths.telemetry.appending(path: "events.jsonl") }
    deinit { try? FileManager.default.removeItem(at: root) }

    private func telemetry(url: URL? = URL(string: "https://example.com/t")) -> Telemetry {
        Telemetry(identity: AppIdentity(name: "Test", bundleID: "com.example.test", urlScheme: "test", version: "1.0", build: "1", telemetryURL: url),
                  paths: paths, store: store) { [server] in try server.answer($0) }
    }
    private func crashFiles() -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: paths.crashReports.path)) ?? []).sorted() }
    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    @Test func sendsNamesAndCountsOnly() async throws {
        let t = telemetry()
        t.track("page_opened", ["count": 3, "first": true, "connector": "shop", "title": "My secret plan", "mail": "a@b.co",
                                "path": "/Users/example-person/x", "rows": [1, 2], "bad key": 1])
        t.track("Ada wrote a note", [:])
        await t.flush()
        #expect(server.received.count == 1)
        #expect(server.received[0]["type"] == "usage" && server.received[0]["schema"] == 1)
        #expect(server.received[0]["app"]?["id"] == "com.example.test")
        #expect(server.events.count == 1)
        #expect(server.events[0]["properties"] == ["count": 3, "first": true, "connector": "shop"])
        #expect(!exists(queueFile))
    }

    @Test func offlineEventsWaitOnDiskAndKeepTheInstallID() async throws {
        server.status.withLock { $0 = nil }
        var t = telemetry()
        for i in 0..<250 { t.track("tick", ["n": .number(Double(i))]) }
        await t.flush()
        #expect(server.received.isEmpty)
        t = telemetry() // a new launch
        for status in [500, 429] {
            server.status.withLock { $0 = status }
            await t.flush()
        }
        server.bodies.withLock { $0 = [] }
        server.status.withLock { $0 = 200 }
        await t.flush()
        #expect(server.received.map { $0["events"]?.arrayValue?.count } == [100, 100, 50])
        #expect(server.events.compactMap { $0["properties"]?["n"]?.numberValue } == (0..<250).map(Double.init))
        #expect(Set(server.received.compactMap { $0["install"]?.stringValue }).count == 1)
    }

    @Test func refusedBatchIsNotSentForever() async {
        server.status.withLock { $0 = 400 }
        let t = telemetry()
        t.track("tick", [:])
        await t.flush(); await t.flush()
        #expect(server.received.count == 1)
    }

    /// As on a full disk: the queue can be read but not rewritten.
    @Test(.timeLimit(.minutes(1))) func batchThatCannotBeRemovedIsSentOnceForEachFlush() async throws {
        server.status.withLock { $0 = nil }
        let t = telemetry(), folder = paths.telemetry.path
        t.track("tick", [:])
        await t.flush()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder) }
        server.status.withLock { $0 = 200 }
        await t.flush()
        #expect(server.received.count == 1 && exists(queueFile))
    }

    @Test func overlappingFlushesSendOnce() async {
        let t = telemetry()
        for _ in 0..<20 { t.track("tick", [:]) }
        async let a: Void = t.flush(), b: Void = t.flush()
        _ = await (a, b)
        #expect(server.events.count == 20)
    }

    @Test func queueStaysSmallAndKeepsTheNewest() async throws {
        server.status.withLock { $0 = nil }
        let t = telemetry(), filler = JSONValue.string(String(repeating: "x", count: 64))
        let many = Dictionary(uniqueKeysWithValues: (0..<60).map { ("key\($0)", filler) })
        for i in 0..<500 { t.track("big", many.merging(["n": .number(Double(i))]) { $1 }) }
        await t.flush()
        let size = try #require(FileManager.default.attributesOfItem(atPath: queueFile.path)[.size] as? Int)
        #expect(size < Telemetry.maxQueueBytes + 10_000)
        server.status.withLock { $0 = 200 }
        await t.flush()
        #expect(server.events.last?["properties"]?["n"] == 499)
    }

    @Test func statisticsOffSendsNothingEvenBeforeTheFilesAreDeleted() async throws {
        server.status.withLock { $0 = nil }
        let t = telemetry()
        t.track("tick", [:])
        await t.flush()
        #expect(exists(queueFile))
        try store.setValue(false, forKey: SettingKey.usageStatistics)
        t.track("tock", [:])
        server.status.withLock { $0 = 200 }
        await t.flush()
        #expect(server.received.isEmpty)
    }

    @Test func turningStatisticsOffDeletesThem() async throws {
        server.status.withLock { $0 = nil }
        let t = telemetry(), folder = paths.telemetry
        t.start()
        t.track("tick", [:])
        await t.flush()
        #expect(exists(queueFile))
        try store.setValue(false, forKey: SettingKey.usageStatistics)
        // The store's change signal arrives on its own time.
        for _ in 0..<500 where exists(folder) { try await Task.sleep(for: .milliseconds(20)) }
        #expect(!exists(folder))
    }

    @Test func unreadableSettingMeansOff() async throws {
        try store.set(Data("?".utf8), forKey: SettingKey.usageStatistics)
        let t = telemetry()
        t.track("tick", [:])
        await t.flush()
        #expect(server.received.isEmpty && !exists(queueFile))
    }

    @Test func withoutAnAddressNothingIsStored() async {
        let t = telemetry(url: nil)
        t.start()
        t.track("tick", [:])
        t.received(crash: Data(#"{"a":1}"#.utf8))
        await t.flush()
        #expect(server.received.isEmpty && !exists(root))
    }

    private let crash = Data(#"{"version":"1.0","diagnosticMetaData":{"exceptionCode":18446744073709551615,"virtualMemoryRegionInfo":"0x0 /Users/example-person/Library/x","exceptionReason":{"formatString":"%@ bad","composedMessage":"Ada's note bad","arguments":["Ada's note"]}}}"#.utf8)

    @Test func crashIsCleanedSentAndKept() async throws {
        let t = telemetry()
        t.received(crash: crash)
        t.received(crash: crash)
        t.received(crash: Data("not json".utf8))
        await t.flush(); await t.flush()
        #expect(server.received.count == 1)
        #expect(server.received.first?["type"] == "crash")
        let files = crashFiles()
        #expect(files.count == 1 && !files[0].contains("unsent"))
        let saved = try String(contentsOf: paths.crashReports.appending(path: files[0]), encoding: .utf8)
        #expect(!saved.contains("Ada") && !saved.contains("example-person") && saved.contains("%@ bad") && saved.contains("18446744073709551615"))
        t.received(crash: crash) // MetricKit may hand it over again
        await t.flush()
        #expect(server.received.count == 1)
    }

    @Test func crashSettingIsItsOwn() async throws {
        server.status.withLock { $0 = nil }
        let t = telemetry()
        t.received(crash: crash)
        t.track("tick", [:])
        await t.flush()
        #expect(crashFiles().count == 1)
        try store.setValue(false, forKey: SettingKey.crashReports)
        t.applySettings()
        t.received(crash: crash)
        server.status.withLock { $0 = 200 }
        await t.flush()
        #expect(crashFiles().isEmpty)
        #expect(server.received.map { $0["type"] } == ["usage"])
    }

    @Test func keepsTheNewestCrashes() async {
        server.status.withLock { $0 = nil }
        let t = telemetry()
        for i in 0..<30 { t.received(crash: Data(#"{"n":\#(i)}"#.utf8)) }
        await t.flush()
        #expect(crashFiles().count == Telemetry.maxCrashReports)
    }
}
