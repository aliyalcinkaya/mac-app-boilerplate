import CryptoKit
import Foundation
import ShellCore
import Synchronization

/// Usage statistics and crash reports, each sent only while its own setting is on, and only when the app has a
/// `telemetryURL`. Without one, nothing is collected or stored.
///
/// Waiting events are kept in `AppPaths.telemetry`, crash reports in `AppPaths.crashReports`. Turning a setting off
/// deletes what it kept, and its random install id. Call `start()` once, after launch, and `flush()` before quitting.
///
/// Every request is a `POST` with a JSON body. Any 2xx answer means received. 408, 429, 5xx and no answer are tried again
/// later; any other answer drops the batch. An event or crash can arrive twice, so ignore an `id` seen before.
///
///     { "schema": 1, "type": "usage",
///       "app": { "id": "com.example.app", "version": "1.2.0", "build": "34", "macos": "26.1.0" },
///       "install": "<random UUID, new after statistics are turned off and on>",
///       "events": [ { "id": "<UUID>", "name": "page_opened", "at": "2026-01-31T09:30:00Z", "properties": { "count": 3 } } ] }
///
///     { "schema": 1, "type": "crash", "app": { … },
///       "crash": { "id": "<hash of the report>", "received": "2026-01-31T09:30:00Z",
///                  "report": { MetricKit's crash diagnostic, without exception messages or user names } } }
public final class Telemetry: TelemetrySending {
    struct Event: Codable, Sendable { var id: String; var name: String; var at: Date; var properties: [String: JSONValue] }
    private struct App: Encodable { var id, version, build, macos: String }
    private struct UsageBody: Encodable { var schema = 1; var type = "usage"; var app: App; var install: String; var events: [Event] }

    static let batchSize = 100
    static let maxQueueBytes = 1_000_000
    static let maxCrashReports = 20
    static let maxCrashBytes = 1_000_000

    private let app: App
    private let url: URL?
    private let store: any RecordStore
    private let folder: URL
    private let crashFolder: URL
    private let send: @Sendable (URLRequest) async throws -> Int
    /// Every file is read and written here, in the order the calls came.
    private let queue = DispatchQueue(label: "shell.telemetry", qos: .utility)
    private let flushing = Mutex<Task<Void, Never>?>(nil)
    private let watchers = Mutex<[Task<Void, Never>]>([])
    private let crashes = CrashWatcher()

    public convenience init(identity: AppIdentity, paths: AppPaths, store: any RecordStore) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 15
        let session = URLSession(configuration: configuration)
        self.init(identity: identity, paths: paths, store: store) { request in
            (try await session.data(for: request).1 as? HTTPURLResponse)?.statusCode ?? 0
        }
    }

    init(identity: AppIdentity, paths: AppPaths, store: any RecordStore, send: @escaping @Sendable (URLRequest) async throws -> Int) {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        app = App(id: identity.bundleID, version: identity.version, build: identity.build,
                  macos: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")
        url = identity.telemetryURL
        self.store = store; self.send = send
        folder = paths.telemetry
        crashFolder = paths.crashReports
    }

    deinit { watchers.withLock { $0.forEach { $0.cancel() } } }

    /// Follows the settings, listens for crash reports and sends every five minutes.
    public func start() {
        watchers.withLock { tasks in
            guard tasks.isEmpty else { return }
            // Also yields once at the start, which clears anything left from before.
            tasks.append(Task { [weak self, store] in
                for await _ in store.changes([.settings]) { self?.applySettings(watchCrashes: true) }
            })
            guard url != nil else { return }
            tasks.append(Task { [weak self] in
                while !Task.isCancelled {
                    await self?.flush()
                    try? await Task.sleep(for: .seconds(300))
                }
            })
        }
    }

    // MARK: Collecting

    public func track(_ event: String, _ properties: [String: JSONValue]) {
        guard url != nil else { return }
        guard Self.isName(event) else {
            ShellLog.logger("telemetry").error("An event was dropped: names are up to 64 letters, digits, dots, dashes and underscores.")
            return
        }
        let clean = properties.filter { key, value in
            guard Self.isName(key) else { return false }
            switch value {
            case .number, .bool: return true
            case .string(let text): return Self.isName(text)
            default: return false
            }
        }
        let event = Event(id: UUID().uuidString, name: event, at: .now, properties: clean)
        queue.async { [self] in
            guard allows(SettingKey.usageStatistics), let line = try? Self.encoder.encode(event) else { return }
            append(line)
        }
    }

    /// Short identifiers only, so a title, an address, a path or a sentence can't get into the statistics by mistake.
    static func isName(_ text: String) -> Bool { text.wholeMatch(of: /[A-Za-z0-9_.\-]{1,64}/) != nil }

    /// Keeps one crash, as MetricKit's JSON.
    func received(crash json: Data) {
        guard url != nil else { return }
        queue.async { [self] in
            guard allows(SettingKey.crashReports), let clean = CrashReport.clean(json), clean.count <= Self.maxCrashBytes else { return }
            let id = SHA256.hash(data: clean).prefix(16).map { String(format: "%02x", $0) }.joined()
            let known = crashFiles().contains { $0.lastPathComponent.hasPrefix(id) }
            guard !known, makeFolder(crashFolder) else { return }
            write(clean, to: crashFolder.appending(path: id + Self.unsent))
            for old in crashFiles().dropLast(Self.maxCrashReports) { try? FileManager.default.removeItem(at: old) }
        }
    }

    // MARK: Settings

    /// Off when the setting can't be read: sending without permission is the worse mistake.
    private func allows(_ key: String) -> Bool {
        guard url != nil else { return false }
        do { return try store.value(Bool.self, forKey: key) ?? true } catch { return false }
    }

    func applySettings(watchCrashes: Bool = false) {
        queue.async { [self] in
            if !allows(SettingKey.usageStatistics) { try? FileManager.default.removeItem(at: folder) }
            let wantsCrashes = allows(SettingKey.crashReports)
            if !wantsCrashes { for file in crashFiles() { try? FileManager.default.removeItem(at: file) } }
            guard watchCrashes else { return }
            if wantsCrashes { crashes.watch { [weak self] json in self?.received(crash: json) } } else { crashes.watch(nil) }
        }
    }

    // MARK: Sending

    /// Sends what is waiting. Returns at once when there is nothing to send, no address or no permission.
    public func flush() async {
        guard let url else { return }
        // One at a time, so nothing is sent twice.
        let task = flushing.withLock { current in
            let next = Task { [previous = current] in
                await previous?.value
                await self.sendUsage(to: url)
                await self.sendCrashes(to: url)
            }
            current = next
            return next
        }
        await task.value
    }

    private func sendUsage(to url: URL) async {
        while true {
            // The setting is read again for every batch.
            let batch: (body: Data, ids: Set<String>)? = await onQueue { [self] in
                guard allows(SettingKey.usageStatistics) else { return nil }
                let events = readEvents().prefix(Self.batchSize)
                guard !events.isEmpty, let install = installID(),
                      let body = try? Self.encoder.encode(UsageBody(app: app, install: install, events: Array(events))) else { return nil }
                return (body, Set(events.map(\.id)))
            }
            guard let batch, await deliver(batch.body, to: url) else { return }
            // By id, because the queue may have grown, been trimmed or been deleted meanwhile.
            let isRemoved = await onQueue { [self] in
                rewrite(readEvents().filter { !batch.ids.contains($0.id) })
                return !readEvents().contains { batch.ids.contains($0.id) }
            }
            // On a full disk the file stays as it was, and going on would send the same batch without end.
            guard isRemoved else { return }
        }
    }

    private func sendCrashes(to url: URL) async {
        for file in await onQueue({ [self] in crashFiles().filter { $0.lastPathComponent.hasSuffix(Self.unsent) } }) {
            let body: Data? = await onQueue { [self] in
                guard allows(SettingKey.crashReports), let data = try? Data(contentsOf: file),
                      let report = try? JSONSerialization.jsonObject(with: data) else { return nil }
                let id = file.lastPathComponent.replacing(Self.unsent, with: "")
                let app = ["id": app.id, "version": app.version, "build": app.build, "macos": app.macos]
                let crash: [String: Any] = ["id": id, "received": created(file).formatted(.iso8601), "report": report]
                return try? JSONSerialization.data(withJSONObject: ["schema": 1, "type": "crash", "app": app, "crash": crash],
                                                   options: [.sortedKeys, .withoutEscapingSlashes])
            }
            guard let body else { continue }
            guard await deliver(body, to: url) else { return }
            // Sent reports stay for the diagnostics file.
            await onQueue { try? FileManager.default.moveItem(at: file, to: URL(filePath: file.path.replacing(Self.unsent, with: ".json"))) }
        }
    }

    /// True when these bytes are done with: received, or refused for good.
    private func deliver(_ body: Data, to url: URL) async -> Bool {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        guard let status = try? await send(request) else { return false }
        if (200..<300).contains(status) { return true }
        ShellLog.logger("telemetry").error("The telemetry address answered \(status, privacy: .public).")
        return (400..<500).contains(status) && status != 408 && status != 429
    }

    // MARK: Files. Only on `queue`.

    private static let unsent = ".unsent.json"
    private var eventsFile: URL { folder.appending(path: "events.jsonl") }
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601; encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }()

    private func onQueue<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { done in queue.async { done.resume(returning: work()) } }
    }

    private func makeFolder(_ url: URL) -> Bool {
        (try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])) != nil
    }

    private func write(_ data: Data, to file: URL) {
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    private func append(_ line: Data) {
        guard makeFolder(folder) else { return }
        guard let handle = try? FileHandle(forWritingTo: eventsFile) else { return write(line + Data("\n".utf8), to: eventsFile) }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return }
        try? handle.write(contentsOf: line + Data("\n".utf8))
        // Drop the older half, so a long time offline costs one rewrite now and then instead of one per event.
        if size > Self.maxQueueBytes { let events = readEvents(); rewrite(Array(events.suffix(events.count / 2))) }
    }

    private func readEvents() -> [Event] {
        guard let data = try? Data(contentsOf: eventsFile) else { return [] }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        // A line cut short by a crash is skipped.
        return data.split(separator: UInt8(ascii: "\n")).compactMap { try? decoder.decode(Event.self, from: $0) }
    }

    private func rewrite(_ events: [Event]) {
        if events.isEmpty { try? FileManager.default.removeItem(at: eventsFile); return }
        write(events.compactMap { try? Self.encoder.encode($0) }.reduce(into: Data()) { $0 += $1; $0.append(UInt8(ascii: "\n")) }, to: eventsFile)
    }

    private func installID() -> String? {
        let file = folder.appending(path: "install-id")
        if let id = try? String(contentsOf: file, encoding: .utf8), UUID(uuidString: id) != nil { return id }
        let id = UUID().uuidString
        guard makeFolder(folder) else { return nil }
        write(Data(id.utf8), to: file)
        return id
    }

    private func created(_ file: URL) -> Date { (try? file.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .now }

    /// Oldest first.
    private func crashFiles() -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: crashFolder, includingPropertiesForKeys: [.creationDateKey])) ?? [])
            .filter { $0.pathExtension == "json" }.sorted { created($0) < created($1) }
    }
}
