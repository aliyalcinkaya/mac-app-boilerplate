import AppKit
import Security
import ShellCore

/// Offers to move the app to Applications when it runs from Downloads, a disk image or a place macOS made up for safety.
@MainActor public final class ApplicationMover: ApplicationMoving {
    private let identity: AppIdentity
    private let bundle: URL
    private let folders: [URL]
    private let canOffer: Bool
    private let isSameApp: (URL) -> Bool
    private let relaunch: (URL) throws -> Void

    public convenience init(identity: AppIdentity, paths: AppPaths) {
        #if DEBUG
        let isDebug = true
        #else
        let isDebug = false
        #endif
        // A sandboxed app may not write to Applications, so there is nothing to offer.
        let isSandboxed = ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
        self.init(identity: identity, bundle: Bundle.main.bundleURL,
                  folders: [URL(filePath: "/Applications", directoryHint: .isDirectory),
                            URL.homeDirectory.appending(path: "Applications", directoryHint: .isDirectory)],
                  canOffer: runsInAppBundle && !isDebug && !paths.isIsolated && !isSandboxed,
                  isSameApp: Self.matchesOwnSignature, relaunch: Self.openAfterQuitting)
    }

    init(identity: AppIdentity, bundle: URL, folders: [URL], canOffer: Bool, isSameApp: @escaping (URL) -> Bool, relaunch: @escaping (URL) throws -> Void) {
        self.identity = identity; self.bundle = bundle; self.folders = folders; self.canOffer = canOffer
        self.isSameApp = isSameApp; self.relaunch = relaunch
    }

    public var shouldOffer: Bool { canOffer && Self.isTemporaryPlace(bundle) }

    static func isTemporaryPlace(_ bundle: URL, downloads: URL = .downloadsDirectory) -> Bool {
        let path = bundle.path(percentEncoded: false)
        if path.contains("/AppTranslocation/") || path.hasPrefix(downloads.path(percentEncoded: false)) { return true }
        // Another drive is a fair home for an app; a disk image is read-only.
        return path.hasPrefix("/Volumes/") && (try? bundle.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) == true
    }

    public func move() throws {
        let files = FileManager.default
        // People without administrator rights cannot write to /Applications; their own folder works the same.
        guard let shared = folders.first, let own = folders.last else { return }
        let folder = files.isWritableFile(atPath: shared.path(percentEncoded: false)) ? shared : own
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appending(path: bundle.lastPathComponent, directoryHint: .isDirectory)
        try checkReplaceable(target)

        // Copy beside the target, check the copy, then swap it in, so a failure never leaves half an app.
        let copy = folder.appending(path: ".\(UUID().uuidString).app", directoryHint: .isDirectory)
        defer { try? files.removeItem(at: copy) }
        try files.copyItem(at: bundle, to: copy)
        guard isSameApp(copy) else {
            throw ShellError(.failed, String(localized: "The copy did not match the app."), recovery: String(localized: "Download it again, then retry."))
        }
        // macOS checked this app when it opened. The mark would make it run from a made-up place again.
        Self.clearQuarantine(copy)
        if files.fileExists(atPath: target.path(percentEncoded: false)) { _ = try files.replaceItemAt(target, withItemAt: copy) }
        else { try files.moveItem(at: copy, to: target) }
        try relaunch(target)
    }

    private func checkReplaceable(_ target: URL) throws {
        guard FileManager.default.fileExists(atPath: target.path(percentEncoded: false)) else { return }
        // Read from the file, because Bundle remembers what was at a path before.
        let info = NSDictionary(contentsOf: target.appending(path: "Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == identity.bundleID else {
            throw ShellError(.notAllowed, String(localized: "Another app called \(identity.name) is already in Applications."),
                             recovery: String(localized: "Move or rename it, then try again."))
        }
        guard (info?["CFBundleShortVersionString"] as? String ?? "0").compare(identity.version, options: .numeric) != .orderedDescending else {
            throw ShellError(.notAllowed, String(localized: "A newer version is already in Applications."), recovery: String(localized: "Open that one instead."))
        }
        guard !NSWorkspace.shared.runningApplications.contains(where: { $0.bundleURL?.standardizedFileURL == target.standardizedFileURL }) else {
            throw ShellError(.notAllowed, String(localized: "The copy in Applications is open."), recovery: String(localized: "Quit it, then try again."))
        }
    }

    /// The copy must be whole and signed by the same developer as the running app.
    private static func matchesOwnSignature(_ copy: URL) -> Bool {
        var me: SecCode?, mine: SecStaticCode?, requirement: SecRequirement?, theirs: SecStaticCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &mine) == errSecSuccess, let mine,
              SecCodeCopyDesignatedRequirement(mine, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCreateWithPath(copy as CFURL, [], &theirs) == errSecSuccess, let theirs else { return false }
        return SecStaticCodeCheckValidity(theirs, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode), requirement) == errSecSuccess
    }

    static func clearQuarantine(_ app: URL) {
        let inside = FileManager.default.enumerator(at: app, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        for url in [app] + inside { removexattr(url.path(percentEncoded: false), "com.apple.quarantine", XATTR_NOFOLLOW) }
    }

    /// Opens the copy only after this one has quit, because only one of them may hold the data folder.
    private static func openAfterQuitting(_ app: URL) throws {
        let helper = Process()
        helper.executableURL = URL(filePath: "/bin/sh")
        helper.arguments = ["-c", "n=0; while kill -0 \"$1\" 2>/dev/null; do n=$((n+1)); [ $n -gt 300 ] && exit 1; sleep 0.1; done; exec /usr/bin/open \"$2\"",
                            "sh", String(ProcessInfo.processInfo.processIdentifier), app.path(percentEncoded: false)]
        try helper.run()
        NSApp.terminate(nil)
    }
}
