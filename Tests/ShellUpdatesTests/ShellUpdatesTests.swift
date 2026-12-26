import Foundation
import ShellCore
import ShellTesting
import Sparkle
import Testing
@testable import ShellUpdates

@MainActor private final class FakeEngine: UpdateEngine {
    var automaticallyChecksForUpdates = false, automaticallyDownloadsUpdates = true, sessionInProgress = false
    var lastUpdateCheckDate: Date?
    var startError: ShellError?
    var starts = 0, checks = 0
    func start() throws { if let startError { throw startError }; starts += 1 }
    func checkForUpdates() { checks += 1; sessionInProgress = true }
}

@MainActor final class UpdaterTests {
    private let engine = FakeEngine(), store = InMemoryStore()
    private lazy var jobs = JobCenter(store: store)
    private var log: [String] = []
    private var backupError: ShellError?
    private var duringBackup: (() -> Void)?
    private lazy var updater = SparkleUpdater(store: store, offReason: nil, engine: engine, updatesUntil: { Date(timeIntervalSince1970: 1000) },
        backUp: { [unowned self] in
            log.append("backup")
            duringBackup?(); duringBackup = nil
            if let backupError { throw backupError }
        }, openURL: { [unowned self] in log.append("open \($0)") })
    private lazy var driver = SparkleDriver(updater: updater, feedOverride: nil, relaunches: true)

    private func answer(_ name: String) -> (SPUUserUpdateChoice) -> Void {
        { [unowned self] in log.append("\(name) \($0 == .install ? "install" : $0 == .skip ? "skip" : "dismiss")") }
    }
    private func find(_ update: FoundUpdate = FoundUpdate(version: "2.0", notes: "New")) {
        updater.start(jobs: jobs)
        updater.check()
        updater.checkStarted(cancel: {})
        updater.found(update, reply: answer("found"))
    }
    private func until(_ what: () -> Bool) async throws {
        for _ in 0..<500 where !what() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(what())
    }
    private func runJob() -> AsyncStream<Void>.Continuation {
        let (stream, end) = AsyncStream.makeStream(of: Void.self)
        jobs.run("Work") { _ in for await _ in stream {}; return "" }
        return end
    }
    private var isIdle: Bool { if case .idle = updater.state { true } else { false } }
    private var problem: String? { if case .failed(let text) = updater.state { text } else { nil } }

    @Test func aLicenceStillGetsTheVersionsOfItsPeriod() {
        func released(_ seconds: Double?) -> Date? { seconds.map(Date.init(timeIntervalSince1970:)) }
        let newer: (Int, Int) -> Bool = { $0 > $1 }
        #expect(updater.newestCovered(of: [(3, released(2000)), (2, released(900)), (1, released(100))], isNewer: newer) == 2)
        #expect(updater.newestCovered(of: [(3, released(2000))], isNewer: newer) == nil)
        #expect(updater.newestCovered(of: [(4, nil), (3, released(2000))], isNewer: newer) == 4, "a version without a date is covered")
    }

    @Test func offReasons() {
        let full: [String: Any] = ["SUFeedURL": "https://example.com/f.xml", "SUPublicEDKey": "abc"]
        func off(_ info: [String: Any], _ isolated: Bool = false, _ feed: String? = nil) -> Bool {
            SparkleUpdater.offReason(info: info, isIsolated: isolated, feedOverride: feed) != nil
        }
        #expect(!off(full))
        #expect(off(["SUPublicEDKey": "abc"]) && off(["SUFeedURL": "https://example.com"]) && off(["SUFeedURL": "", "SUPublicEDKey": "abc"]))
        #expect(off(full, true) && off(full, true, ""))
        #expect(!off(full, true, "http://localhost/f.xml") && !off(["SUPublicEDKey": "abc"], false, "http://localhost/f.xml"))
        #expect(off([:], true, "http://localhost/f.xml"))
    }

    @Test func offStaysOff() {
        let updater = SparkleUpdater(store: store, offReason: "No feed", backUp: {}, openURL: { _ in })
        updater.start(jobs: jobs); updater.check(); updater.install(); updater.dismiss()
        #expect(updater.state == .off(reason: "No feed"))
    }

    @Test func startFailureSaysWhy() {
        engine.startError = ShellError(.failed, "Bad key")
        updater.start(jobs: jobs); updater.check()
        #expect(updater.state == .off(reason: "Bad key") && engine.checks == 0)
    }

    @Test func automaticChoiceIsKeptAndInstallsAreNeverSilent() {
        updater.start(jobs: jobs)
        #expect(engine.automaticallyChecksForUpdates && !engine.automaticallyDownloadsUpdates)
        updater.checksAutomatically = false
        #expect(!engine.automaticallyChecksForUpdates)
        #expect(!SparkleUpdater(store: store, offReason: nil, backUp: {}, openURL: { _ in }).checksAutomatically)
    }

    @Test func nothingNew() {
        updater.start(jobs: jobs); updater.check()
        #expect(updater.state == .checking && engine.checks == 1)
        updater.notFound(problem: nil)
        guard case .idle(let date?) = updater.state else { Issue.record("not idle"); return }
        #expect(abs(date.timeIntervalSinceNow) < 5)
        updater.ended()
        #expect(isIdle)
        updater.notFound(problem: "Needs macOS 30")
        updater.ended()
        #expect(problem == "Needs macOS 30")
    }

    @Test func checkDuringSparklesOwnCheckRunsAfterIt() {
        updater.start(jobs: jobs)
        engine.sessionInProgress = true
        updater.check()
        #expect(updater.state == .checking && engine.checks == 0)
        engine.sessionInProgress = false
        updater.ended()
        updater.cycleFinished(checked: true)
        #expect(updater.state == .checking && engine.checks == 1)
    }

    @Test func fullInstall() async throws {
        find()
        #expect(updater.state == .available(UpdateInfo(version: "2.0", notes: "New")))
        #expect(log.isEmpty)
        updater.install()
        updater.downloadStarted(cancel: {})
        updater.downloadExpects(200); updater.downloaded(50)
        #expect(updater.state == .downloading(0.25))
        updater.downloaded(500)
        #expect(updater.state == .downloading(1))
        updater.unpacking()
        let first = runJob(), second = runJob()
        updater.readyToInstall(reply: answer("ready"))
        try await until { updater.state == .waitingForJobs(2) }
        first.finish()
        try await until { updater.state == .waitingForJobs(1) }
        #expect(log == ["found install"])
        second.finish()
        try await until { log.count == 3 }
        #expect(log == ["found install", "backup", "ready install"] && updater.state == .installing)
        updater.installing(retryQuit: { [unowned self] in log.append("quit") })
        updater.dismiss()
        #expect(updater.state == .installing)
        updater.install()
        #expect(log.last == "quit")
    }

    @Test func jobStartedDuringTheBackupIsWaitedFor() async throws {
        var job: AsyncStream<Void>.Continuation?
        duringBackup = { [unowned self] in job = runJob() }
        find(); updater.install()
        updater.readyToInstall(reply: answer("ready"))
        try await until { updater.state == .waitingForJobs(1) }
        job?.finish()
        try await until { log.last == "ready install" }
        #expect(log == ["found install", "backup", "backup", "ready install"])
    }

    @Test func failedBackupStopsTheInstall() async throws {
        backupError = ShellError(.failed, "Disk full")
        find(); updater.install()
        updater.readyToInstall(reply: answer("ready"))
        try await until { problem != nil }
        updater.ended()
        #expect(problem?.contains("Disk full") == true && log == ["found install", "backup", "ready skip"])
        updater.dismiss()
        #expect(isIdle)
    }

    @Test func laterAndCancel() async throws {
        find(); updater.dismiss()
        #expect(log == ["found dismiss"] && isIdle)

        find(); updater.install()
        updater.downloadStarted(cancel: { [unowned self] in log.append("cancel") })
        updater.dismiss()
        #expect(log.last == "cancel" && isIdle)

        find(); updater.install()
        updater.downloadStarted(cancel: {}); updater.unpacking()
        updater.dismiss()
        updater.readyToInstall(reply: answer("ready"))
        #expect(log.last == "ready skip" && isIdle)
    }

    @Test func quittingWhileWaitingCallsTheInstallOff() async throws {
        let job = runJob()
        find(); updater.install()
        updater.readyToInstall(reply: answer("ready"))
        try await until { updater.state == .waitingForJobs(1) }
        engine.sessionInProgress = false
        await updater.cancelBeforeQuitting()
        #expect(log.last == "ready skip")
        job.finish()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!log.contains("backup") && isIdle)
    }

    @Test func quittingDuringTheBackupCallsTheInstallOff() async throws {
        let (wait, end) = AsyncStream.makeStream(of: Void.self)
        let updater = SparkleUpdater(store: store, offReason: nil, engine: engine, backUp: { for await _ in wait {} }, openURL: { _ in })
        updater.start(jobs: jobs)
        updater.readyToInstall(reply: answer("ready"))
        try await until { updater.state == .installing }
        await updater.cancelBeforeQuitting()
        end.finish()
        try await Task.sleep(for: .milliseconds(100))
        #expect(log == ["ready skip"])
        guard case .idle = updater.state else { Issue.record("not idle"); return }
    }

    @Test func quittingOnlyStopsWhatSparkleWouldInstall() async throws {
        find()
        await updater.cancelBeforeQuitting()
        #expect(log.isEmpty)
        updater.ended()
        engine.sessionInProgress = false
        find(FoundUpdate(version: "2.0", notes: "", alreadyInstalling: true))
        engine.sessionInProgress = false
        await updater.cancelBeforeQuitting()
        #expect(log == ["found skip"] && isIdle)
    }

    @Test func alreadyUnpackedUpdateStillWaitsAndBacksUp() async throws {
        find(FoundUpdate(version: "2.0", notes: "", alreadyInstalling: true))
        updater.dismiss()
        #expect(log == ["found skip"])
        find(FoundUpdate(version: "2.0", notes: "", alreadyInstalling: true))
        updater.install()
        try await until { log.last == "found install" }
        #expect(log == ["found skip", "backup", "found install"])
    }

    @Test func informationOnlyOpensThePage() throws {
        find(FoundUpdate(version: "3.0", notes: "", infoOnly: URL(string: "https://example.com/3")))
        updater.install()
        #expect(log == ["open https://example.com/3", "found dismiss"] && isIdle)
    }

    @Test func licencePeriodLimitsWhatIsOffered() {
        #expect(updater.refusal(version: "2", released: Date(timeIntervalSince1970: 999)) == nil)
        #expect(updater.refusal(version: "2", released: nil) == nil)
        #expect(updater.refusal(version: "2", released: Date(timeIntervalSince1970: 1001)) != nil)
    }

    // MARK: Through Sparkle's own callback types

    @Test func driverReportsErrorsAndMissingUpdates() {
        updater.start(jobs: jobs)
        var acknowledged = 0
        func notFound(_ reason: SPUNoUpdateFoundReason) -> NSError {
            NSError(domain: SUSparkleErrorDomain, code: 1001, userInfo: [SPUNoUpdateFoundReasonKey: NSNumber(value: reason.rawValue),
                                                                         NSLocalizedRecoverySuggestionErrorKey: "Needs a newer macOS."])
        }
        driver.showUpdateNotFoundWithError(notFound(.onLatestVersion)) { acknowledged += 1 }
        #expect(isIdle)
        driver.showUpdateNotFoundWithError(notFound(.systemIsTooOld)) { acknowledged += 1 }
        #expect(problem == "Needs a newer macOS.")
        driver.showUpdaterError(URLError(.notConnectedToInternet)) { acknowledged += 1 }
        driver.dismissUpdateInstallation()
        #expect(problem == "You’re offline." && acknowledged == 3)
    }

    /// These are optional in Sparkle, so a wrong name would compile and never be called.
    @Test func sparkleFindsTheDelegateMethods() {
        for name in ["feedURLStringForUpdater:", "updaterShouldRelaunchApplication:", "updater:shouldProceedWithUpdate:updateCheck:error:",
                     "updater:didFinishUpdateCycleForUpdateCheck:error:", "showUpdateInFocus"] {
            #expect(driver.responds(to: NSSelectorFromString(name)), "\(name)")
        }
    }

    @Test func notesBecomeMarkdown() {
        let html = "<html><body><h2>New</h2><ul><li>Faster &amp; <b>smaller</b></li><li>See <a href='https://example.com/a'>notes</a></li></ul><script>x()</script></body></html>"
        #expect(ReleaseNotes.markdown(html, isHTML: true) == "## New\n\n- Faster & **smaller**\n- See [notes](https://example.com/a)")
        #expect(ReleaseNotes.markdown("<p>Fixes a crash.</p>", isHTML: true) == "Fixes a crash.")
        #expect(ReleaseNotes.markdown("- A < B\n", isHTML: false) == "- A < B")
    }
}
