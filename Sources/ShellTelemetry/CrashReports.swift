import Foundation
import MetricKit
import Synchronization

/// Receives crashes from MetricKit, which hands over the last run's crash after the next launch.
/// `MXMetricManager` rather than the newer `MetricManager`, which needs macOS 27.
final class CrashWatcher: NSObject, MXMetricManagerSubscriber, Sendable {
    private let handler = Mutex<(@Sendable (Data) -> Void)?>(nil)

    /// Nil stops watching.
    func watch(_ onCrash: (@Sendable (Data) -> Void)?) {
        // MetricKit only knows apps that have a bundle id.
        guard Bundle.main.bundleIdentifier != nil else { return }
        let wasWatching = handler.withLock { old in defer { old = onCrash }; return old != nil }
        if onCrash != nil, !wasWatching { MXMetricManager.shared.add(self) }
        if onCrash == nil, wasWatching { MXMetricManager.shared.remove(self) }
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let handler = handler.withLock { $0 }
        for crash in payloads.flatMap({ $0.crashDiagnostics ?? [] }) { handler?(crash.jsonRepresentation()) }
    }
}

enum CrashReport {
    /// Removes what can hold a person's data: exception messages with their arguments, and user names in paths.
    /// Nil when it is not a report.
    static func clean(_ json: Data) -> Data? {
        guard let report = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { return nil }
        return try? JSONSerialization.data(withJSONObject: clean(report), options: [.sortedKeys, .withoutEscapingSlashes])
    }

    private static func clean(_ value: Any) -> Any {
        switch value {
        case let object as [String: Any]: object.filter { $0.key != "composedMessage" && $0.key != "arguments" }.mapValues(clean)
        case let list as [Any]: list.map(clean)
        case let text as String: text.replacing(/\/Users\/[^\/\n]+/, with: "/Users/-")
        default: value
        }
    }
}
