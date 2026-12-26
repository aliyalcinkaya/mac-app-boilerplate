import Foundation
import OSLog
import ShellCore

/// One zip for support: versions, setting names, this launch's log of the last day and recent crash reports. Never records or secrets.
public struct SystemDiagnostics: DiagnosticsCollecting {
    static let mostLogLines = 20_000, mostCrashReports = 5
    private let identity: AppIdentity
    private let paths: AppPaths
    private let store: any KeyValueStore
    private let settingKeys: [String]
    private let systemReports: URL

    /// An app adds the keys of its own: `SettingKey.all + [...]`.
    public init(identity: AppIdentity, paths: AppPaths, store: any KeyValueStore, settingKeys: [String] = SettingKey.all) {
        self.init(identity: identity, paths: paths, store: store, settingKeys: settingKeys,
                  systemReports: URL.libraryDirectory.appending(path: "Logs/DiagnosticReports", directoryHint: .isDirectory))
    }

    init(identity: AppIdentity, paths: AppPaths, store: any KeyValueStore, settingKeys: [String], systemReports: URL) {
        self.identity = identity; self.paths = paths; self.store = store; self.settingKeys = settingKeys; self.systemReports = systemReports
    }

    @concurrent public func collect() async throws -> URL {
        let files = FileManager.default
        let work = files.temporaryDirectory.appending(path: "diagnostics-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? files.removeItem(at: work) }
        let stamp = Date.now.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
                                                     timeZone: .current, calendar: Calendar(identifier: .gregorian)))
        let name = "\(identity.name) Diagnostics \(stamp)".replacing("/", with: "-")
        let folder = work.appending(path: name, directoryHint: .isDirectory)
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])

        try write(about().prettyText, to: folder.appending(path: "about.json"))
        try write(settings().prettyText, to: folder.appending(path: "settings.json"))
        do { try write(log(), to: folder.appending(path: "log.txt")) }
        catch { try write("macOS did not give the log: \(error.localizedDescription)", to: folder.appending(path: "log.txt")) }
        for (report, text) in crashReports() { try write(text, to: folder.appending(path: "crash-\(report.lastPathComponent)")) }

        // The system zips a folder when it is read "for uploading"; the zip is gone after the block, so move it out.
        let zip = files.temporaryDirectory.appending(path: "\(name).zip")
        var coordination: NSError?, moved: Result<Void, any Error>?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &coordination) { made in
            moved = Result { try? files.removeItem(at: zip); try files.moveItem(at: made, to: zip) }
        }
        if let coordination { throw coordination }
        try moved?.get()
        return zip
    }

    private func write(_ text: String, to url: URL) throws {
        // Paths would show the person's account name.
        try Data(text.replacing(URL.homeDirectory.path(percentEncoded: false).trimmingSuffix("/"), with: "~").utf8).write(to: url)
    }

    private func about() -> JSONValue {
        let process = ProcessInfo.processInfo
        return ["app": .string(identity.name), "bundleID": .string(identity.bundleID), "version": .string(identity.version),
                "build": .string(identity.build), "macOS": .string(process.operatingSystemVersionString), "model": .string(Self.sysctl("hw.model")),
                "memoryGB": .number((Double(process.physicalMemory) / 1_073_741_824).rounded()), "language": .string(Locale.current.identifier),
                "testData": .bool(paths.isIsolated), "collectedAt": .string(Date.now.ISO8601Format())]
    }

    /// Switches and numbers in full. Text could be anything, so only that it is set.
    private func settings() -> JSONValue {
        .object(Dictionary(settingKeys.map { key in
            let value: JSONValue? = (try? store.value(JSONValue.self, forKey: key)) ?? nil
            return switch value {
            case .none, .null: (key, "not set")
            case .bool, .number: (key, value ?? .null)
            default: (key, "set")
            }
        }, uniquingKeysWith: { $1 }))
    }

    /// Values logged without `privacy: .public` already arrive as `<private>`.
    private func log() throws -> String {
        let store = try OSLogStore(scope: .currentProcessIdentifier)
        // Without a start, macOS searches its whole log, which takes three times as long.
        let entries = try store.getEntries(at: store.position(date: Date(timeIntervalSinceNow: -86_400)), matching: NSPredicate(format: "subsystem == %@", ShellLog.currentSubsystem))
        var lines: [String] = []
        for case let entry as OSLogEntryLog in entries {
            lines.append("\(entry.date.ISO8601Format()) [\(entry.category)] \(Self.name(entry.level)) \(entry.composedMessage)")
            if lines.count > Self.mostLogLines * 2 { lines.removeFirst(Self.mostLogLines) }
        }
        return lines.suffix(Self.mostLogLines).joined(separator: "\n")
    }

    private static func name(_ level: OSLogEntryLog.Level) -> String {
        switch level { case .debug: "debug"; case .info: "info"; case .notice: "notice"; case .error: "error"; case .fault: "fault"; default: "-" }
    }

    /// The app's own reports, and the ones macOS wrote for this app.
    private func crashReports() -> [(URL, String)] {
        let process = ProcessInfo.processInfo.processName
        func newest(_ folder: URL, where keep: (String) -> Bool) -> [URL] {
            Array(((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
                .filter { !$0.hasDirectoryPath && keep($0.lastPathComponent) }
                .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
                .sorted { $0.1 > $1.1 }.map(\.0).prefix(Self.mostCrashReports))
        }
        return newest(paths.crashReports) { !$0.hasPrefix(".") }.compactMap { url in (try? String(contentsOf: url, encoding: .utf8)).map { (url, $0) } }
            + newest(systemReports) { $0.hasPrefix("\(process)-") && $0.hasSuffix(".ips") }.compactMap { url in Self.withoutMessages(url).map { (url, $0) } }
    }

    /// A report by macOS is a line of JSON and then more JSON. Its free text, such as the reason of an exception, can quote a record,
    /// so only the parts that say where the app crashed stay. Nil when it cannot be read that way.
    static func withoutMessages(_ report: URL) -> String? {
        guard let parts = try? String(contentsOf: report, encoding: .utf8).split(separator: "\n", maxSplits: 1), parts.count == 2,
              (try? JSONSerialization.jsonObject(with: Data(parts[0].utf8))) is [String: Any],
              let body = try? JSONSerialization.jsonObject(with: Data(parts[1].utf8)) as? [String: Any] else { return nil }
        func only(_ keys: Set<String>, _ value: Any?) -> [String: Any] { (value as? [String: Any] ?? [:]).filter { keys.contains($0.key) } }
        var kept = only(["captureTime", "uptime", "procRole", "procName", "bundleInfo", "osVersion", "modelCode", "cpuType", "translated",
                         "faultingThread", "threads", "lastExceptionBacktrace", "usedImages", "sharedCache"], body)
        kept["exception"] = only(["type", "signal", "codes", "subtype"], body["exception"])
        kept["termination"] = only(["namespace", "code", "indicator"], body["termination"])
        guard let clean = try? JSONSerialization.data(withJSONObject: kept, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return parts[0] + "\n" + String(decoding: clean, as: UTF8.self)
    }

    private static func sysctl(_ name: String) -> String {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return "unknown" }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &bytes, &size, nil, 0) == 0 else { return "unknown" }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }
}

private extension String {
    func trimmingSuffix(_ suffix: String) -> String { hasSuffix(suffix) ? String(dropLast(suffix.count)) : self }
}
