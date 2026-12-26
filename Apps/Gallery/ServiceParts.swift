import ShellCore
import ShellUI
import SwiftUI

struct ConnectionParts: View {
    @Environment(WindowModel.self) private var window
    @State private var stage = WindowModel(route: Route("apps"))

    var body: some View {
        Entry(.connectionCards, "What is connected, what can be, and what each needs. One of these has expired. The keys and addresses are made up, and no browser opens.") {
            Button("Connect With a Key") { window.sheet = .connect(connectorID: "example") }
            Button("Connect With Sign-In") { window.sheet = .connect(connectorID: "files") }
            Button("Connect With a Form") { window.sheet = .connect(connectorID: "warehouse") }
            Button("Reconnect") { window.sheet = .reconnect(connectionID: "shop") }
        } live: {
            Stage(stage, height: 560) { ConnectionsPage() }
        }
    }
}

struct SetupParts: View {
    enum Step: CaseIterable { case upToDate, checking, available, downloading, waiting, installing, failed, off
        var title: LocalizedStringKey {
            switch self {
            case .upToDate: "Up to date"; case .checking: "Checking"; case .available: "Available"; case .downloading: "Downloading"
            case .waiting: "Waiting for jobs"; case .installing: "Installing"; case .failed: "Failed"; case .off: "Off"
            }
        }
        var state: UpdateState {
            switch self {
            case .upToDate: .idle(lastChecked: .now); case .checking: .checking; case .available: .available(DemoUpdates.info); case .downloading: .downloading(0.4)
            case .waiting: .waitingForJobs(2); case .installing: .installing; case .failed: .failed("The download stopped."); case .off: .off(reason: "This copy does not update itself.")
            }
        }
        init(_ state: UpdateState?) {
            self = switch state {
            case .checking: .checking; case .available: .available; case .downloading: .downloading; case .waitingForJobs: .waiting
            case .installing: .installing; case .failed: .failed; case .off, nil: .off; case .idle: .upToDate
            }
        }
    }
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window

    var body: some View {
        let step = Step(Demo.updates.state)
        Entry(.updates, "On Home while an update is there or under way. Install in its sheet plays every step and installs nothing.") {
            Picker("State", selection: Binding(get: { step }, set: { Demo.updates.state = $0.state })) { ForEach(Step.allCases, id: \.self) { Text($0.title) } }
            Button("Open Its Sheet") { window.sheet = .releaseNotes }
        } live: {
            if [.available, .downloading, .waiting, .installing].contains(step) { UpdateBanner() }
            else { Text("The banner takes no space in this state. The sheet still says what is going on.").foregroundStyle(.secondary) }
        }
        Entry(.firstRun, "Setup on the first launch: moving to Applications, a welcome, AI tools and the trial. Nothing you choose here leaves the gallery.") {
            Button("Run Setup") { app.settings.firstRunDone = false }
        }
        Entry(.sheets, "Any window can ask for these. Feedback stays in this gallery. The last one empties only the sample records, until the next launch.") {
            Button("What’s New") { window.sheet = .whatsNew }
            Button("Send Feedback") { window.sheet = .feedback }
            Button("Delete Everything") { window.sheet = .deleteEverything }
        }
        Entry(.licence, "Any key that starts with TEST works here. Without the license module an app shows none of this.") {
            Button("Open License") { window.sheet = .licence }
        } live: { Text(licence).foregroundStyle(.secondary) }
    }

    private var licence: LocalizedStringKey {
        switch app.licence {
        case .notNeeded: "Now: no license needed"
        case .trial(let days): "Now: \(days) days of trial left"
        case .trialEnded: "Now: the trial has ended"
        case .licensed(let name, _): "Now: licensed to \(name)"
        case .invalid(let reason): "Now: \(reason)"
        }
    }
}

struct SettingsParts: View {
    @State private var stage = WindowModel(route: Route("settings", item: "general"))

    var body: some View {
        Entry(.settingsPage, "Every section of the real page. The switches here change this gallery.") {
            Picker("Section", selection: Binding(get: { stage.route.item ?? "general" }, set: { stage.go(Route("settings", item: $0)) })) {
                Text("General").tag("general"); Text("Shortcuts").tag("shortcuts"); Text("AI").tag("ai")
                Text("Updates").tag("updates"); Text("Permissions").tag("permissions"); Text("Privacy").tag("privacy"); Text("Data").tag("data")
                Text("License").tag("licence"); Text("Your own").tag("gallery")
            }
        } live: {
            Stage(stage, height: 560) { SettingsPage() }
        }
        Entry(.ownRows, "A section you register goes under the shell’s own. Standard rows, nothing drawn by hand.") {
            Form { OwnSettings() }.formStyle(.grouped).framed(height: 360)
        }
    }
}

/// A sample section. It is registered in Demo.swift, so it is on the Settings page too, with the same values.
struct OwnSettings: View {
    @AppStorage("gallery.weekly", store: Self.store) private var weekly = true
    @AppStorage("gallery.day", store: Self.store) private var day = "Monday"
    @AppStorage("gallery.rows", store: Self.store) private var rows = 100
    @AppStorage("gallery.name", store: Self.store) private var name = "Weekly report"
    /// Forgotten when the gallery quits, like everything else here.
    private static let store: UserDefaults? = {
        let name = "\(Bundle.main.bundleIdentifier ?? "gallery").rows", store = UserDefaults(suiteName: name)
        store?.removePersistentDomain(forName: name)
        return store
    }()

    var body: some View {
        Section("Reports") {
            Toggle(isOn: $weekly) { Text("Make a weekly report"); Text("A second line explains what the switch does.") }
            Picker("Day", selection: $day) { ForEach(["Monday", "Friday"], id: \.self) { Text(verbatim: $0) } }.disabled(!weekly)
            Stepper("Rows: \(rows)", value: $rows, in: 50...500, step: 50)
            TextField("Name", text: $name)
        }
        Section {
            LabeledContent("Reports made", value: "12")
            Button("Set Back to Standard") { weekly = true; day = "Monday"; rows = 100; name = "Weekly report" }
        } footer: { Text("These rows change nothing outside this section.") }
    }
}
