import AppKit
import Observation
import ShellCore
import Sparkle

/// Updates through Sparkle, with the app's own screens: it checks by itself, always asks before installing,
/// waits for running jobs, backs up, then installs and opens the new version.
///
/// The app bundle needs `SUFeedURL` and `SUPublicEDKey` in its Info.plist; without them `state` is `.off` and says why.
/// Call `start(jobs:)` once, after launch.
@MainActor @Observable public final class SparkleUpdater: UpdateControlling {
    /// Debug builds only: the feed to use instead of the one in Info.plist, also in an isolated build.
    public nonisolated static let feedOverrideVariable = "SHELL_UPDATE_FEED_URL"

    public private(set) var state: UpdateState
    public var checksAutomatically: Bool {
        didSet {
            engine?.automaticallyChecksForUpdates = checksAutomatically
            do { try store.setValue(checksAutomatically, forKey: SettingKey.checksForUpdates) } catch {
                ShellLog.logger("updates").error("The automatic check setting was not saved: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// The question Sparkle is waiting on.
    private enum Question { case install((SPUUserUpdateChoice) -> Void, FoundUpdate), relaunch((SPUUserUpdateChoice) -> Void) }

    @ObservationIgnored private let store: any KeyValueStore
    @ObservationIgnored private let backUp: @MainActor () async throws -> Void
    @ObservationIgnored private let updatesUntil: @MainActor () -> Date?
    @ObservationIgnored private let openURL: @MainActor (URL) -> Void
    @ObservationIgnored private var engine: (any UpdateEngine)?
    @ObservationIgnored private var driver: SparkleDriver?
    @ObservationIgnored private weak var jobs: JobCenter?
    @ObservationIgnored private var question: Question?
    @ObservationIgnored private var cancelStep: (() -> Void)?
    @ObservationIgnored private var retryQuit: (() -> Void)?
    @ObservationIgnored private var preparing: Task<Void, Never>?
    @ObservationIgnored private var bytes: (received: UInt64, expected: UInt64) = (0, 0)
    @ObservationIgnored private var lastChecked: Date?
    @ObservationIgnored private var started = false
    /// The person asked for a check while Sparkle's own was running.
    @ObservationIgnored private var checkAgain = false
    /// The person stopped the update while it was being unpacked, which Sparkle can't interrupt.
    @ObservationIgnored private var stopWhenReady = false

    /// - Parameters:
    ///   - store: keeps the automatic-check choice.
    ///   - updatesUntil: for apps sold with a period of updates; versions released after this date are not offered.
    ///   - backUp: runs right before the install. When it throws, the update is not installed.
    public convenience init(paths: AppPaths, store: any KeyValueStore, bundle: Bundle = .main,
                            updatesUntil: @escaping @MainActor () -> Date? = { nil },
                            backUp: @escaping @MainActor () async throws -> Void) {
        #if DEBUG
        let feed = ProcessInfo.processInfo.environment[Self.feedOverrideVariable]
        #else
        let feed: String? = nil
        #endif
        let info = bundle.infoDictionary ?? [:]
        let off = Self.offReason(info: info, isIsolated: paths.isIsolated, feedOverride: feed)
        self.init(store: store, offReason: off, updatesUntil: updatesUntil, backUp: backUp) { NSWorkspace.shared.open($0) }
        guard off == nil else { return }
        let driver = SparkleDriver(updater: self, feedOverride: feed, relaunches: !paths.isIsolated)
        self.driver = driver
        engine = SPUUpdater(hostBundle: bundle, applicationBundle: bundle, userDriver: driver, delegate: driver)
    }

    init(store: any KeyValueStore, offReason: String?, engine: (any UpdateEngine)? = nil,
         updatesUntil: @escaping @MainActor () -> Date? = { nil }, backUp: @escaping @MainActor () async throws -> Void,
         openURL: @escaping @MainActor (URL) -> Void) {
        self.store = store; self.backUp = backUp; self.updatesUntil = updatesUntil; self.openURL = openURL; self.engine = engine
        checksAutomatically = ((try? store.value(Bool.self, forKey: SettingKey.checksForUpdates)) ?? nil) ?? true
        state = offReason.map { .off(reason: $0) } ?? .idle(lastChecked: nil)
    }

    static func offReason(info: [String: Any], isIsolated: Bool, feedOverride: String?) -> String? {
        func has(_ key: String) -> Bool { !((info[key] as? String) ?? "").isEmpty }
        let override = !(feedOverride ?? "").isEmpty
        if isIsolated && !override { return String(localized: "Updates are off in this test copy.") }
        if !override && !has("SUFeedURL") { return String(localized: "This build has no update address, so it can’t check for updates.") }
        if !has("SUPublicEDKey") { return String(localized: "This build has no update key, so it can’t check for updates safely.") }
        return nil
    }

    /// Starts checking. `jobs` is what an install waits for.
    public func start(jobs: JobCenter) {
        self.jobs = jobs
        guard let engine, !started else { return }
        // Before starting, so Sparkle neither asks for permission nor installs by itself.
        engine.automaticallyChecksForUpdates = checksAutomatically
        engine.automaticallyDownloadsUpdates = false
        do { try engine.start() } catch {
            state = .off(reason: error.localizedDescription)
            return
        }
        started = true
        lastChecked = engine.lastUpdateCheckDate
        state = .idle(lastChecked: lastChecked)
    }

    // MARK: What the person does

    public func check() {
        guard started, let engine else { return }
        switch state {
        case .idle, .failed: break
        default: return
        }
        state = .checking
        if engine.sessionInProgress { checkAgain = true } else { engine.checkForUpdates() }
    }

    public func install() {
        switch (state, question) {
        case (.available, .install(let reply, let update)):
            if let page = update.infoOnly {
                openURL(page)
                return dismiss()
            }
            stopWhenReady = false
            if update.alreadyInstalling { prepareAndInstall(reply) } else {
                question = nil
                state = .downloading(nil)
                reply(.install)
            }
        case (.installing, _):
            // Something kept the app from quitting; ask it again.
            retryQuit?()
        default: break
        }
    }

    /// Later, Cancel or OK, whichever the current state offers. An install that has begun can't be stopped.
    public func dismiss() {
        switch state {
        case .off, .idle, .installing: return
        case .checking:
            checkAgain = false
            cancelStep?()
        case .downloading:
            if let cancelStep { cancelStep() } else { stopWhenReady = true }
        case .available, .waitingForJobs:
            preparing?.cancel(); preparing = nil
            answerNo()
        case .failed: break
        }
        cancelStep = nil
        state = .idle(lastChecked: lastChecked)
    }

    /// Call before quitting for another reason (`applicationShouldTerminate`). Sparkle installs an unpacked update when the
    /// app quits, which would skip the backup or cut it short; this calls that install off.
    public func cancelBeforeQuitting() async {
        switch question {
        case .relaunch: break
        case .install(_, let update) where update.alreadyInstalling: break
        default: return
        }
        preparing?.cancel(); preparing = nil
        answerNo()
        state = .idle(lastChecked: lastChecked)
        // Sparkle passes the answer to its installer on the next turns of the main loop.
        for _ in 0..<20 where engine?.sessionInProgress == true { try? await Task.sleep(for: .milliseconds(100)) }
    }

    private func answerNo() {
        switch question {
        // Dismissing an update Sparkle already unpacked would still install it on quit; only skipping stops that.
        case .install(let reply, let update): reply(update.alreadyInstalling ? .skip : .dismiss)
        case .relaunch(let reply): reply(.skip)
        case nil: break
        }
        question = nil
    }

    // MARK: Waiting and backing up

    private func prepareAndInstall(_ reply: @escaping (SPUUserUpdateChoice) -> Void) {
        question = .relaunch(reply)
        state = .waitingForJobs(jobs?.running.count ?? 0)
        preparing = Task {
            do {
                // A job may start during the backup, so look again after it.
                repeat {
                    await waitForJobs()
                    try Task.checkCancellation()
                    state = .installing
                    try await backUp()
                    try Task.checkCancellation()
                } while !(jobs?.running.isEmpty ?? true)
                question = nil
                reply(.install)
            } catch is CancellationError where Task.isCancelled {
            } catch {
                answerNo()
                state = .failed(String(localized: "The update was not installed, because the backup failed: \(ShellError.wrap(error).message)"))
            }
        }
    }

    private func waitForJobs() async {
        guard let jobs else { return }
        for await count in Observations({ jobs.running.count }) {
            if count == 0 { return }
            state = .waitingForJobs(count)
        }
    }

    // MARK: What Sparkle says

    func checkStarted(cancel: @escaping () -> Void) { state = .checking; cancelStep = cancel }

    func found(_ update: FoundUpdate, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        cancelStep = nil; checkAgain = false
        lastChecked = .now
        question = .install(reply, update)
        state = .available(UpdateInfo(version: update.version, notes: update.notes))
    }

    func notesArrived(_ notes: String) {
        guard case .available(var info) = state else { return }
        info.notes = notes
        state = .available(info)
    }

    /// `problem` is set when a newer version exists but not for this Mac.
    func notFound(problem: String?) {
        cancelStep = nil
        lastChecked = .now
        state = problem.map { .failed($0) } ?? .idle(lastChecked: lastChecked)
    }

    func failed(_ message: String) {
        preparing?.cancel(); preparing = nil
        cancelStep = nil; question = nil; retryQuit = nil
        state = .failed(message)
    }

    func downloadStarted(cancel: @escaping () -> Void) { bytes = (0, 0); cancelStep = cancel; state = .downloading(nil) }
    func downloadExpects(_ count: UInt64) { bytes.expected = count }
    func downloaded(_ count: UInt64) {
        guard case .downloading = state else { return }
        bytes.received += count
        state = .downloading(bytes.expected == 0 ? nil : min(1, Double(bytes.received) / Double(bytes.expected)))
    }
    func unpacking() {
        cancelStep = nil
        if !stopWhenReady { state = .downloading(nil) }
    }

    func readyToInstall(reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if stopWhenReady { stopWhenReady = false; reply(.skip) } else { prepareAndInstall(reply) }
    }

    func installing(retryQuit: @escaping () -> Void) { self.retryQuit = retryQuit; state = .installing }

    /// Sparkle ended what it was doing, for any reason.
    func ended() {
        preparing?.cancel(); preparing = nil
        cancelStep = nil; question = nil; retryQuit = nil; stopWhenReady = false
        switch state {
        case .off, .failed: break
        // The next check waits for this one to end.
        case .checking where checkAgain: break
        default: state = .idle(lastChecked: lastChecked)
        }
    }

    /// Every check ends here, also the ones Sparkle starts by itself and shows nothing for.
    func cycleFinished(checked: Bool) {
        if checked { lastChecked = .now }
        if checkAgain {
            checkAgain = false
            engine?.checkForUpdates()
        } else if case .idle = state {
            state = .idle(lastChecked: lastChecked)
        }
    }

    /// The newest of `versions` that the license covers, when the newest of all is not covered. Nil leaves the choice to Sparkle.
    func newestCovered<Version>(of versions: [(version: Version, released: Date?)], isNewer: (Version, Version) -> Bool) -> Version? {
        guard let until = updatesUntil() else { return nil }
        return versions.filter { ($0.released ?? .distantPast) <= until }.map(\.version).max { isNewer($1, $0) }
    }

    /// Why a version may not be offered, or nil.
    func refusal(version: String, released: Date?) -> String? {
        guard let until = updatesUntil(), let released, released > until else { return nil }
        return String(localized: "Version \(version) is available, but your license covers updates until \(until.formatted(date: .long, time: .omitted)).")
    }
}

/// The parts of `SPUUpdater` used here, so tests can stand in for it.
@MainActor protocol UpdateEngine: AnyObject {
    var automaticallyChecksForUpdates: Bool { get set }
    var automaticallyDownloadsUpdates: Bool { get set }
    var sessionInProgress: Bool { get }
    var lastUpdateCheckDate: Date? { get }
    func start() throws
    func checkForUpdates()
}
extension SPUUpdater: UpdateEngine {}

struct FoundUpdate {
    var version: String
    /// Markdown.
    var notes: String
    /// Sparkle unpacked it in an earlier run and waits to finish.
    var alreadyInstalling = false
    /// Set when the version can't install itself; the page says how to get it.
    var infoOnly: URL?
}
