import Foundation
import GRDB
import ShellCore
import Synchronization

/// Hands changed areas to every `changes(_:)` stream. A slow reader gets each waiting area once, not once per write.
final class ChangeHub: Sendable {
    private struct Reader { let areas: Set<StoreArea>; var waiting: Set<StoreArea>; let wake: AsyncStream<Void>.Continuation }
    private let readers = Mutex<[UUID: Reader]>([:])

    func send(_ areas: Set<StoreArea>) {
        readers.withLock { readers in
            for (id, reader) in readers {
                let news = areas.intersection(reader.areas)
                guard !news.isEmpty else { continue }
                readers[id]?.waiting.formUnion(news)
                reader.wake.yield()
            }
        }
    }

    func stream(_ areas: Set<StoreArea>) -> AsyncStream<StoreArea> {
        let id = UUID()
        let (signals, wake) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        readers.withLock { $0[id] = Reader(areas: areas, waiting: areas, wake: wake) }
        let lifetime = Lifetime { [weak self] in _ = self?.readers.withLock { $0.removeValue(forKey: id) } }
        return AsyncStream(unfolding: { [weak self] in
            defer { withExtendedLifetime(lifetime) {} }
            if let area = self?.take(id) { return area }
            for await _ in signals { if let area = self?.take(id) { return area } }
            return nil
        })
    }

    private func take(_ id: UUID) -> StoreArea? { readers.withLock { $0[id]?.waiting.popFirst() } }

    deinit { readers.withLock { $0.values.forEach { $0.wake.finish() } } }

    /// Forgets a reader once its stream is gone.
    private final class Lifetime: Sendable {
        private let end: @Sendable () -> Void
        init(_ end: @escaping @Sendable () -> Void) { self.end = end }
        deinit { end() }
    }
}

/// Writes made through this process's pool.
final class ChangeObserver: TransactionObserver, @unchecked Sendable { // GRDB calls it on the writer's queue only
    private let hub: ChangeHub
    private var changed: Set<StoreArea> = []
    init(hub: ChangeHub) { self.hub = hub }

    func observes(eventsOfKind kind: DatabaseEventKind) -> Bool { Schema.area(ofTable: kind.tableName) != nil }
    func databaseDidChange(with event: DatabaseEvent) { if let area = Schema.area(ofTable: event.tableName) { changed.insert(area) } }
    func databaseDidChange() { changed.insert(.records) } // an app called `db.notifyChanges(in:)`
    func databaseDidCommit(_ db: Database) { hub.send(changed); changed = [] }
    func databaseDidRollback(_ db: Database) { changed = [] }
}

/// Writes made by another process. The kernel says when the write-ahead log is touched, so nothing runs while the file is
/// quiet; `PRAGMA data_version` on the writer's connection then says whether someone else committed.
final class OutsideWriteWatcher: Sendable {
    private struct State { var version: Int; var source: (any DispatchSourceFileSystemObject)?; var checksLeft = 0 }
    private let state: Mutex<State>
    private let pool: DatabasePool
    private let hub: ChangeHub
    private let queue = DispatchQueue(label: "ShellStore.outside-writes", qos: .utility)

    init(pool: DatabasePool, hub: ChangeHub) throws {
        self.pool = pool; self.hub = hub
        state = Mutex(State(version: try pool.writeWithoutTransaction(Self.version)))
    }

    private static func version(_ db: Database) throws -> Int { try Int.fetchOne(db, sql: "PRAGMA data_version") ?? 0 }

    func start() {
        state.withLock { state in
            guard state.source == nil else { return }
            let fd = open(pool.path + "-wal", O_EVTONLY | O_CLOEXEC)
            guard fd >= 0 else {
                ShellLog.logger("store").error("Cannot watch the database for outside writes: \(errno, privacy: .public)")
                return
            }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend], queue: queue)
            source.setEventHandler { [weak self] in self?.touched() }
            source.setCancelHandler { close(fd) }
            source.activate()
            state.source = source
        }
    }

    deinit { state.withLock { $0.source?.cancel() } }

    /// The log is written just before the commit becomes visible, so look soon and once more a little later.
    private func touched() {
        let idle = state.withLock { state in defer { state.checksLeft = 2 }; return state.checksLeft == 0 }
        if idle { check(after: 0.05) }
    }

    private func check(after delay: Double) {
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            self?.pool.asyncWriteWithoutTransaction { [weak self] db in
                guard let self else { return }
                let version = try? Self.version(db)
                let (changed, again) = self.state.withLock { state in
                    defer { state.version = version ?? state.version; state.checksLeft -= 1 }
                    return (version != nil && version != state.version, state.checksLeft > 1)
                }
                if changed { self.hub.send(Set(StoreArea.allCases)) }
                if again { self.check(after: 0.5) }
            }
        }
    }
}
