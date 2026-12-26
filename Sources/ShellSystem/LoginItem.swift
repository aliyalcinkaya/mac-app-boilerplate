import ServiceManagement
import ShellCore

/// Open at login, through macOS. Off outside a real app bundle.
@MainActor public final class SystemLoginItem: LoginItemControlling {
    public init() {}
    public var isEnabled: Bool { runsInAppBundle && SMAppService.mainApp.status == .enabled }

    public func setEnabled(_ enabled: Bool) throws {
        guard runsInAppBundle else {
            throw ShellError(.unavailable, String(localized: "Open at login works only in the built app."))
        }
        guard enabled != isEnabled else { return }
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            guard SMAppService.mainApp.status != .requiresApproval else { throw needsApproval() }
            throw ShellError(.failed, String(localized: "macOS could not change this setting."), recovery: error.localizedDescription)
        }
        // Registering can succeed while the person has it turned off in System Settings.
        if enabled, SMAppService.mainApp.status == .requiresApproval { throw needsApproval() }
    }

    private func needsApproval() -> ShellError {
        SMAppService.openSystemSettingsLoginItems()
        return ShellError(.notAllowed, String(localized: "macOS needs your approval first."),
                          recovery: String(localized: "Turn the app on in System Settings, under Login Items."))
    }
}
