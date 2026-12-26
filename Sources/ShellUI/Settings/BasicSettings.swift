import AppKit
import ShellCore
import SwiftUI

struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @State private var opensAtLogin = false
    @State private var problem: String?

    var body: some View {
        @Bindable var settings = model.settings
        LooksSettings()
        Section {
            Toggle("Open at login", isOn: Binding(get: { opensAtLogin }, set: { setOpensAtLogin($0) }))
            if let problem { ProblemText(problem) }
            Toggle(isOn: $settings.menuBarIcon) {
                RowText("Show menu bar icon", detail: "Its menu shows running jobs, and opens the app and its settings from anywhere.")
            }
        }
        .onAppActive {
            opensAtLogin = model.services.loginItem.isEnabled
            if opensAtLogin { problem = nil }
        }
    }

    private func setOpensAtLogin(_ on: Bool) {
        problem = nil
        do { try model.services.loginItem.setEnabled(on) } catch { problem = ShellError.text(error) }
        opensAtLogin = model.services.loginItem.isEnabled
    }
}

private struct LooksSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        @Bindable var settings = model.settings
        Section {
            Picker("Theme", selection: $settings.theme) {
                ForEach(ThemeChoice.allCases, id: \.self) { choice in
                    Image(systemName: choice.symbol).accessibilityLabel(Text(choice.title)).help(Text(choice.title)).tag(choice)
                }
            }
            .pickerStyle(.segmented)
            Picker(selection: $settings.accent) {
                ForEach(AccentChoice.allCases, id: \.self) { choice in
                    Label { Text(choice.title) } icon: { Image(nsImage: choice.dot) }.tag(choice)
                }
            } label: {
                RowText("Accent color", detail: "Used by buttons, switches and charts.")
            }
            TransparencySlider(value: $settings.sidebarTransparency, isOverruled: reduceTransparency || contrast == .increased)
        }
    }
}

/// How much shows through the window: the sidebar and the toolbar in full, the page a little. `isOverruled` is true while macOS asks for solid surfaces.
struct TransparencySlider: View {
    @Binding var value: Double
    let isOverruled: Bool

    var body: some View {
        Slider(value: Binding(get: { value }, set: { let next = Self.step($0); if next != value { value = next } }), in: 0...1) {
            RowText("Window transparency",
                    detail: isOverruled ? "Solid now, because Reduce transparency or Increase contrast is on in macOS." : nil)
        } minimumValueLabel: {
            Text("Solid").foregroundStyle(Color.secondary)
        } maximumValueLabel: {
            Text("Clear").foregroundStyle(Color.secondary)
        }
        .accessibilityValue(Text("\(Int((value * 100).rounded())) percent"))
        .disabled(isOverruled)
    }

    /// In steps of 5 percent, so a drag does not save hundreds of values.
    static func step(_ value: Double) -> Double { (value * 20).rounded() / 20 }
}

private extension ThemeChoice {
    var title: LocalizedStringResource {
        switch self { case .system: "Match system"; case .light: "Light"; case .dark: "Dark" }
    }
    var symbol: String {
        switch self { case .system: "display"; case .light: "sun.max"; case .dark: "moon" }
    }
}

extension AccentChoice {
    var title: LocalizedStringResource {
        switch self {
        case .system: "Match system"
        case .blue: "Blue"
        case .purple: "Purple"
        case .pink: "Pink"
        case .red: "Red"
        case .orange: "Orange"
        case .yellow: "Yellow"
        case .green: "Green"
        case .graphite: "Graphite"
        }
    }

    /// A drawing with a color of its own. A symbol is something that menus and tinted controls may color themselves.
    var dot: NSImage {
        let color = self == .system ? NSColor.controlAccentColor : NSColor(color)
        return NSImage(size: NSSize(width: 12, height: 12), flipped: false) { place in
            color.setFill()
            NSBezierPath(ovalIn: place).fill()
            return true
        }
    }
}

struct PermissionSettings: View {
    @Environment(AppModel.self) private var model
    @State private var statuses: [PermissionKind: PermissionStatus] = [:]
    @State private var asking: PermissionKind?

    var body: some View {
        let permissions = model.services.permissions
        Section {
            if permissions.needs.isEmpty { Text("\(model.identity.name) needs no permissions.").foregroundStyle(.secondary) }
            ForEach(permissions.needs) { need in
                LabeledContent {
                    HStack {
                        switch statuses[need.kind] {
                        case .granted: Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        case .denied:
                            Text("Not allowed").foregroundStyle(.secondary)
                            Button("Open System Settings") { permissions.openSystemSettings(need.kind) }
                        case .notAsked:
                            Text("Not asked yet").foregroundStyle(.secondary)
                            Button("Allow…") { ask(need.kind) }.disabled(asking != nil)
                        case nil: ProgressView().controlSize(.small)
                        }
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(need.kind.title)
                        Text(verbatim: need.reason).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
        } footer: {
            Text("Each one is asked for the first time a feature needs it. You can change your answer in System Settings.")
                .foregroundStyle(.secondary)
        }
        .onAppActive { for need in permissions.needs { statuses[need.kind] = await permissions.status(need.kind) } }
    }

    private func ask(_ kind: PermissionKind) {
        asking = kind
        Task { statuses[kind] = await model.services.permissions.request(kind); asking = nil }
    }
}

private extension PermissionKind {
    var title: LocalizedStringResource {
        switch self {
        case .notifications: "Notifications"
        case .accessibility: "Accessibility"
        case .fullDiskAccess: "Full Disk Access"
        case .screenRecording: "Screen Recording"
        case .microphone: "Microphone"
        case .camera: "Camera"
        case .automation: "Automation"
        }
    }
}

struct PrivacySettings: View {
    @Environment(WindowModel.self) private var window

    var body: some View {
        PrivacySwitches()
        Section {
            LabeledContent {
                Button("Send Feedback…") { window.sheet = .feedback }
            } label: {
                RowText("Problem with the app?", detail: "Recent logs are attached only if you agree.")
            }
        }
    }
}

/// The two switches with what each one sends. Also shown from first run.
struct PrivacySwitches: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        let sends = model.sendsReports
        if !sends {
            Section {
                Label("Nothing is sent. This copy of \(model.identity.name) has no address for reports.", systemImage: "checkmark.shield")
            }
        }
        Section {
            Toggle(isOn: $settings.usageStatistics) {
                RowText("Share usage statistics", detail: "Names of the features used, with times and counts, the app and macOS version, and a random number for this install. Never what you write, your records or your keys.")
            }
            Toggle(isOn: $settings.crashReports) {
                RowText("Send crash reports", detail: "After a crash: Apple’s report of where in the code it happened, with the Mac model and the app and macOS version. User names and error texts are taken out first.")
            }
        } footer: {
            if sends, let host = model.identity.telemetryURL?.host() {
                Text("Sent to \(host). Turning a switch off also deletes what was waiting to be sent.").foregroundStyle(.secondary)
            }
        }
        .disabled(!sends)
    }
}

extension AppModel {
    /// False when the app maker set no address: nothing can leave this Mac then, whatever the switches say.
    var sendsReports: Bool { identity.telemetryURL != nil && services.telemetry != nil }
}

struct UpdateSettings: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowModel.self) private var window

    var body: some View {
        let updates = model.services.updates
        Section {
            LabeledContent {
                if let updates {
                    switch updates.state {
                    case .off: EmptyView()
                    case .idle, .failed: Button("Check Now") { updates.check() }
                    case .checking: ProgressView().controlSize(.small).accessibilityLabel("Checking for updates")
                    case .available: Button("See What’s New…") { window.sheet = .releaseNotes }
                    case .downloading, .waitingForJobs, .installing: Button("Show Progress…") { window.sheet = .releaseNotes }
                    }
                }
            } label: {
                RowText(verbatim: "\(model.identity.name) \(model.identity.version) (\(model.identity.build))",
                        detail: updates?.state.summary ?? String(localized: "This copy does not update itself."))
            }
            if let updates, !updates.state.isOff {
                Toggle(isOn: Binding(get: { updates.checksAutomatically }, set: { updates.checksAutomatically = $0 })) {
                    RowText("Check for updates automatically", detail: "Asks before installing.")
                }
            }
            LabeledContent("Release notes") {
                Button("View") { window.sheet = .whatsNew }.disabled(model.configuration.whatsNew.isEmpty)
            }
        }
    }
}

struct LicenceSettings: View {
    var body: some View { Section { LicenceControls() } }
}
