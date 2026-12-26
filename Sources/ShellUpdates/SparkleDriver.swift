import Foundation
import ShellCore
import Sparkle

/// Turns Sparkle's callbacks into `SparkleUpdater`'s states. Holds no state of its own.
@MainActor final class SparkleDriver: NSObject, SPUUserDriver {
    private weak var updater: SparkleUpdater?
    private let feedOverride: String?
    private let relaunches: Bool

    init(updater: SparkleUpdater, feedOverride: String?, relaunches: Bool) {
        self.updater = updater; self.feedOverride = feedOverride; self.relaunches = relaunches
    }

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: updater?.checksAutomatically ?? false, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) { updater?.checkStarted(cancel: cancellation) }

    func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        guard let updater else { return reply(.dismiss) }
        let notes = item.itemDescription.map { ReleaseNotes.markdown($0, isHTML: (item.itemDescriptionFormat ?? "html") == "html") }
        updater.found(FoundUpdate(version: item.displayVersionString, notes: notes ?? "", alreadyInstalling: state.stage == .installing,
                                  infoOnly: item.isInformationOnlyUpdate ? item.infoURL : nil), reply: reply)
    }

    func showUpdateReleaseNotes(with data: SPUDownloadData) {
        let kind = data.mimeType ?? ""
        let isHTML = kind.contains("html") || (kind.isEmpty && ["html", "htm"].contains(data.url.pathExtension.lowercased()))
        updater?.notesArrived(ReleaseNotes.markdown(String(decoding: data.data, as: UTF8.self), isHTML: isHTML))
    }

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: any Error) {
        updater?.notesArrived(String(localized: "The release notes could not be loaded."))
    }

    func showUpdateNotFoundWithError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        let info = (error as NSError).userInfo
        let reason = (info[SPUNoUpdateFoundReasonKey] as? NSNumber).flatMap { SPUNoUpdateFoundReason(rawValue: $0.int32Value) }
        let blocked: [SPUNoUpdateFoundReason] = [.systemIsTooOld, .systemIsTooNew, .hardwareDoesNotSupportARM64]
        updater?.notFound(problem: reason.map(blocked.contains) == true ? (error as NSError).localizedRecoverySuggestion : nil)
        acknowledgement()
    }

    func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        updater?.failed(ShellError.wrap(error).message)
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) { updater?.downloadStarted(cancel: cancellation) }
    func showDownloadDidReceiveExpectedContentLength(_ length: UInt64) { updater?.downloadExpects(length) }
    func showDownloadDidReceiveData(ofLength length: UInt64) { updater?.downloaded(length) }
    func showDownloadDidStartExtractingUpdate() { updater?.unpacking() }
    func showExtractionReceivedProgress(_ progress: Double) {}

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if let updater { updater.readyToInstall(reply: reply) } else { reply(.skip) }
    }

    func showInstallingUpdate(withApplicationTerminated terminated: Bool, retryTerminatingApplication retry: @escaping () -> Void) {
        updater?.installing(retryQuit: retry)
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) { acknowledgement() }
    func dismissUpdateInstallation() { updater?.ended() }
    /// Whatever Sparkle is doing is already in `SparkleUpdater.state`.
    func showUpdateInFocus() {}
}

// Sparkle calls its delegate on the main thread, but does not declare it.
extension SparkleDriver: SPUUpdaterDelegate {
    nonisolated func feedURLString(for updater: SPUUpdater) -> String? { MainActor.assumeIsolated { feedOverride } }

    /// An isolated copy would reopen without `SHELL_DATA_DIR`, on the person's real data.
    nonisolated func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool { MainActor.assumeIsolated { relaunches } }

    private nonisolated static func isNewer(_ a: String, _ b: String) -> Bool {
        SUStandardVersionComparator.default.compareVersion(a, toVersion: b) == .orderedDescending
    }

    /// A license with a period of updates still gets the versions released inside it, when a later one is out.
    nonisolated func bestValidUpdate(in appcast: SUAppcast, for updater: SPUUpdater) -> SUAppcastItem? {
        let isNewer = Self.isNewer
        let fitting = appcast.items.filter { $0.minimumOperatingSystemVersionIsOK && $0.maximumOperatingSystemVersionIsOK && !$0.isDeltaUpdate }
        let versions = fitting.map { (version: $0.versionString, released: $0.date) }
        let current = updater.hostBundle.object(forInfoDictionaryKey: kCFBundleVersionKey as String) as? String ?? ""
        guard let covered = MainActor.assumeIsolated({ self.updater?.newestCovered(of: versions, isNewer: isNewer) }), isNewer(covered, current),
              fitting.contains(where: { isNewer($0.versionString, covered) }) else { return nil }
        return fitting.first { $0.versionString == covered }
    }

    nonisolated func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem, updateCheck: SPUUpdateCheck) throws {
        let version = item.displayVersionString, released = item.date
        if let reason = MainActor.assumeIsolated({ self.updater?.refusal(version: version, released: released) }) {
            throw NSError(domain: "ShellUpdates", code: 1, userInfo: [NSLocalizedDescriptionKey: reason])
        }
    }

    nonisolated func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        let checked = error.map { ($0 as NSError).domain == SUSparkleErrorDomain && ($0 as NSError).code == Int(SUError.noUpdateError.rawValue) } ?? true
        MainActor.assumeIsolated { self.updater?.cycleFinished(checked: checked) }
    }
}

/// Release notes as Markdown, whatever the feed holds.
enum ReleaseNotes {
    static func markdown(_ text: String, isHTML: Bool) -> String {
        guard isHTML else { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        // XMLDocument reads HTML without WebKit and without loading anything the notes link to.
        guard let root = try? XMLDocument(xmlString: text, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever]).rootElement(),
              let body = root.elements(forName: "body").first else { return "" }
        return render(body).replacing(/[ \t]*\n[ \t]*/, with: "\n").replacing(/\n{3,}/, with: "\n\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func render(_ node: XMLNode) -> String {
        guard node.kind == .element else {
            return node.kind == .text ? (node.stringValue ?? "").replacing(/\s+/, with: " ") : ""
        }
        let inner = (node.children ?? []).map(render).joined()
        let trimmed = inner.trimmingCharacters(in: .whitespacesAndNewlines)
        switch node.name?.lowercased() ?? "" {
        case "script", "style": return ""
        case "h1", "h2", "h3", "h4", "h5", "h6": return "\n\n## \(trimmed)\n\n"
        case "li": return "\n- \(trimmed)"
        case "p", "div", "ul", "ol", "section": return "\n\n\(trimmed)\n\n"
        case "br": return "\n"
        case "strong", "b": return trimmed.isEmpty ? inner : "**\(trimmed)**"
        case "a":
            let link = (node as? XMLElement)?.attribute(forName: "href")?.stringValue ?? ""
            return link.hasPrefix("https://") ? "[\(trimmed)](\(link))" : inner
        default: return inner
        }
    }
}
