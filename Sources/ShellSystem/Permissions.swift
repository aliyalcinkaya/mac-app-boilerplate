import AppKit
import ApplicationServices
import AVFoundation
import ShellCore
import UserNotifications

/// True inside a real app bundle. Several system services stop the process when used outside one, as tests and `swift run` do.
@MainActor let runsInAppBundle = Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"

/// Asks macOS for permissions and reads the answers.
@MainActor public final class SystemPermissions: PermissionManaging {
    public let needs: [PermissionNeed]
    private let automationTarget: String
    /// macOS does not say whether these were refused or never asked for, so remember asking.
    private var asked: Set<PermissionKind> = []

    /// `automationTarget` is the bundle id of the app the `.automation` permission is about; macOS grants it per app.
    public init(needs: [PermissionNeed], automationTarget: String = "com.apple.systemevents") {
        self.needs = needs; self.automationTarget = automationTarget
    }

    public func status(_ kind: PermissionKind) async -> PermissionStatus {
        switch kind {
        case .notifications:
            guard runsInAppBundle else { return .denied }
            return switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
            case .notDetermined: .notAsked
            case .denied: .denied
            default: .granted
            }
        case .accessibility: return known(kind, AXIsProcessTrusted())
        case .screenRecording: return known(kind, CGPreflightScreenCaptureAccess())
        case .fullDiskAccess: return known(kind, canReadProtectedFile())
        case .microphone: return capture(.audio)
        case .camera: return capture(.video)
        case .automation: return await automation(ask: false)
        }
    }

    public func request(_ kind: PermissionKind) async -> PermissionStatus {
        let before = await status(kind)
        guard before != .granted else { return .granted }
        asked.insert(kind)
        switch kind {
        case .notifications where before == .notAsked:
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        case .accessibility where before == .notAsked:
            // The value of kAXTrustedCheckOptionPrompt, which Swift 6 sees as shared mutable state.
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        case .screenRecording where before == .notAsked:
            CGRequestScreenCaptureAccess()
        case .microphone where before == .notAsked: await askForCapture(.audio, usageKey: "NSMicrophoneUsageDescription")
        case .camera where before == .notAsked: await askForCapture(.video, usageKey: "NSCameraUsageDescription")
        case .automation where before == .notAsked: return await automation(ask: true)
        default: openSystemSettings(kind)
        }
        return await status(kind)
    }

    public func openSystemSettings(_ kind: PermissionKind) { NSWorkspace.shared.open(Self.settingsURL(kind, bundleID: Bundle.main.bundleIdentifier)) }

    static func settingsURL(_ kind: PermissionKind, bundleID: String?) -> URL {
        let pane = switch kind {
        case .notifications: "com.apple.Notifications-Settings.extension" + (bundleID.map { "?id=\($0)" } ?? "")
        case .accessibility: "com.apple.preference.security?Privacy_Accessibility"
        case .fullDiskAccess: "com.apple.preference.security?Privacy_AllFiles"
        case .screenRecording: "com.apple.preference.security?Privacy_ScreenCapture"
        case .microphone: "com.apple.preference.security?Privacy_Microphone"
        case .camera: "com.apple.preference.security?Privacy_Camera"
        case .automation: "com.apple.preference.security?Privacy_Automation"
        }
        return URL(string: "x-apple.systempreferences:\(pane)")!
    }

    private func known(_ kind: PermissionKind, _ granted: Bool) -> PermissionStatus {
        granted ? .granted : asked.contains(kind) ? .denied : .notAsked
    }

    /// There is no API for Full Disk Access. This file opens only with it, and trying never shows a prompt.
    private func canReadProtectedFile() -> Bool {
        let fd = open(URL.homeDirectory.appending(path: "Library/Application Support/com.apple.TCC/TCC.db").path, O_RDONLY)
        if fd >= 0 { close(fd) }
        return fd >= 0
    }

    private func capture(_ type: AVMediaType) -> PermissionStatus {
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized: .granted
        case .notDetermined: .notAsked
        default: .denied
        }
    }

    private func askForCapture(_ type: AVMediaType, usageKey: String) async {
        // macOS ends an app that asks without this text.
        guard Bundle.main.object(forInfoDictionaryKey: usageKey) != nil else {
            ShellLog.logger("permissions").error("Info.plist has no \(usageKey, privacy: .public), so the app cannot ask")
            return
        }
        _ = await AVCaptureDevice.requestAccess(for: type)
    }

    private func automation(ask: Bool) async -> PermissionStatus {
        let target = automationTarget
        // macOS answers only while the other app runs.
        if ask, NSRunningApplication.runningApplications(withBundleIdentifier: target).isEmpty,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: target) {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false; configuration.hides = true
            _ = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        }
        // Blocks until the person answers, so it stays off the main thread.
        let result = await Task.detached { () -> OSStatus in
            let descriptor = NSAppleEventDescriptor(bundleIdentifier: target)
            guard let address = descriptor.aeDesc else { return OSStatus(procNotFound) }
            return withExtendedLifetime(descriptor) { AEDeterminePermissionToAutomateTarget(address, typeWildCard, typeWildCard, ask) }
        }.value
        return switch result {
        case noErr: .granted
        case OSStatus(errAEEventNotPermitted): .denied
        default: .notAsked
        }
    }
}
