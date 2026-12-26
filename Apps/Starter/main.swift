import AppKit
import ShellCore
import ShellStore
import ShellUI
import StarterCore

/// Globals, because NSApplication holds its delegate weakly. The lock comes first: only one copy of the app may open the data folder.
let paths = AppPaths(identity: .bundled())
let presence = claimData()
let app = openApp()
let delegate = ShellAppDelegate(app.model, presence: presence)
app.start(delegate)
NSApplication.shared.delegate = delegate
NSApplication.shared.run()

/// When another copy already runs, this one shows that copy instead and quits.
func claimData() -> AppPresence {
    do { if let presence = try AppPresence.claim(paths: paths) { return presence } } catch { quit(because: error) }
    // Not NSRunningApplication.current: it knows nothing about this copy yet.
    let me = ProcessInfo.processInfo.processIdentifier
    let other = Bundle.main.bundleIdentifier.flatMap { id in NSRunningApplication.runningApplications(withBundleIdentifier: id).first { $0.processIdentifier != me } }
    guard let url = other?.bundleURL else {
        quit(because: ShellError(.unavailable, String(localized: "Another copy of the app is already open."), recovery: String(localized: "Use that one, or quit it first.")))
    }
    // Like a click in the Dock, so it also opens a window when none is open.
    let shown = DispatchSemaphore(value: 0)
    NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration()) { _, _ in shown.signal() }
    _ = shown.wait(timeout: .now() + 5)
    exit(0)
}

/// Without its data the app can do nothing. For damaged data it offers the newest backup, otherwise it says why and quits.
func openApp() -> StarterApp {
    do { return try StarterApp() } catch {
        guard error as? ShellError == SQLiteStore.damaged else { quit(because: error) }
        guard let backup = try? FileVault.backups(in: paths).first else {
            quit(because: ShellError(.invalid, SQLiteStore.damaged.message, recovery: String(localized: "There is no backup to restore. The files are in \(paths.root.path).")))
        }
        let date = backup.createdAt.formatted(date: .long, time: .shortened)
        let answer = ask(ShellError.wrap(error).message, String(localized: """
            The newest backup is from \(date). Restoring it brings back your records and data tables as they were then. \
            What you added since is not in it. The files of now move to a “Set aside” folder beside the backups.
            """), String(localized: "Restore the Newest Backup"), String(localized: "Quit"))
        guard answer == .alertFirstButtonReturn else { exit(1) }
        do {
            let restored = try FileVault.restoreNewestBackup(in: paths)
            if restored.url != backup.url {
                _ = ask(String(localized: "An older backup was restored"), String(localized: """
                    The newest backup could not be read. Your records and data tables are now as they were on \
                    \(restored.createdAt.formatted(date: .long, time: .shortened)).
                    """), String(localized: "OK"))
            }
            return try StarterApp()
        } catch { quit(because: error) }
    }
}

func quit(because error: any Error) -> Never {
    let problem = ShellError.wrap(error)
    _ = ask(String(localized: "The app could not open"), [problem.message, problem.recovery].compactMap(\.self).joined(separator: "\n"), String(localized: "Quit"))
    exit(1)
}

func ask(_ title: String, _ text: String, _ buttons: String...) -> NSApplication.ModalResponse {
    let alert = NSAlert()
    NSApplication.shared.setActivationPolicy(.regular)
    alert.messageText = title
    alert.informativeText = text
    for button in buttons { alert.addButton(withTitle: button) }
    NSApplication.shared.activate()
    return alert.runModal()
}
