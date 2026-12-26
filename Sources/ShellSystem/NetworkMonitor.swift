import Network
import Observation
import ShellCore

/// Follows the Mac's network connection.
@MainActor @Observable public final class NetworkMonitor: ConnectionMonitoring {
    /// True until macOS says otherwise, so a launch never starts with an offline banner.
    public private(set) var isOnline = true
    @ObservationIgnored private var watcher: Task<Void, Never>?

    public init() {
        watcher = Task { [weak self] in
            for await path in NWPathMonitor() { self?.update(path) }
        }
    }

    isolated deinit { watcher?.cancel() }

    /// Asks macOS again with a fresh monitor.
    public func recheck() async -> Bool {
        for await path in NWPathMonitor() { update(path); break }
        return isOnline
    }

    private func update(_ path: NWPath) {
        let online = path.status == .satisfied
        if online != isOnline { isOnline = online }
    }
}
