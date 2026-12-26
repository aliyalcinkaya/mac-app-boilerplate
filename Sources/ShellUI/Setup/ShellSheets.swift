import ShellCore
import SwiftUI

public extension View {
    /// Shows every shell sheet for this window: first run, and whatever `WindowModel.sheet` asks for. Put it on the window's root view.
    func shellSheets() -> some View { modifier(ShellSheets()) }
}

private struct ShellSheets: ViewModifier {
    /// One sheet at a time through one binding, so first run and another sheet never compete for the window.
    private enum Shown: Hashable, Identifiable {
        case firstRun, sheet(ShellSheet)
        var id: Self { self }
    }
    @Environment(AppModel.self) private var model
    @Environment(WindowModel.self) private var window

    func body(content: Content) -> some View {
        content
            .sheet(item: Binding(get: { shown }, set: { if $0 == nil { window.sheet = nil } })) { shown in
                view(shown)
                    .tint(model.accentColor)
                    // An update or the person may quit with a sheet open, but not halfway through deleting.
                    .presentationPreventsAppTermination(shown == .sheet(.deleteEverything))
            }
            .task {
                // An ended trial comes before the news of a version.
                // The news of this version waits for the next start then.
                guard model.licence.allowsUse else { window.sheet = .licenceNeeded; return }
                if model.shouldShowWhatsNew { window.sheet = .whatsNew }
                if model.settings.firstRunDone { model.settings.lastSeenVersion = model.identity.version }
            }
            .onAppActive { model.checkLicence(in: window) }
    }

    private var shown: Shown? { model.settings.firstRunDone ? window.sheet.map(Shown.sheet) : .firstRun }

    @ViewBuilder private func view(_ shown: Shown) -> some View {
        switch shown {
        case .firstRun: FirstRunView().interactiveDismissDisabled()
        case .sheet(.releaseNotes): UpdateSheet()
        case .sheet(.whatsNew): WhatsNewSheet()
        case .sheet(.feedback): FeedbackSheet()
        case .sheet(.deleteEverything): DeleteEverythingSheet()
        case .sheet(.licence): LicenceSheet(isNeeded: false)
        case .sheet(.licenceNeeded): LicenceSheet(isNeeded: true)
        case .sheet(.approvals): ApprovalsSheet()
        case .sheet(.connect(let id)): ConnectSheet(connectorID: id)
        case .sheet(.reconnect(let id)): ReconnectSheet(connectionID: id)
        case .sheet(.connectionSettings(let id)): ReconnectSheet(connectionID: id, changesAnswers: true)
        }
    }
}

extension AppModel {
    /// Once per version, and never on a new install.
    var shouldShowWhatsNew: Bool {
        settings.firstRunDone && settings.lastSeenVersion != identity.version && !configuration.whatsNew.isEmpty
    }
}

private struct LicenceSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// Only the sheet that opens by itself holds the person. One that they opened themselves always closes.
    let isNeeded: Bool
    private var blocks: Bool { isNeeded && model.services.licence != nil && !model.licence.allowsUse }
    var body: some View {
        VStack(spacing: 16) {
            SheetTitle("Your \(model.identity.name) license")
            if model.services.licence == nil { Text("\(model.identity.name) needs no license.") } else { LicenceControls() }
            // After the trial the sheet stays until there is a key. To let people go on without one, show Done here always.
            if blocks { Button("Quit \(model.identity.name)") { NSApp.terminate(nil) } } else { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
        .padding(24)
        .frame(width: 440)
        .interactiveDismissDisabled(blocks)
    }
}

struct DeleteEverythingSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowModel.self) private var window
    @Environment(\.dismiss) private var dismiss
    @State private var typed = ""
    @State private var deleting = false
    @State private var problem: String?

    /// The word to type, in the person's language.
    private static let word = String(localized: "delete", comment: "The word a person types to confirm deleting all data")
    static func confirms(_ typed: String) -> Bool {
        typed.trimmingCharacters(in: .whitespaces).compare(word, options: .caseInsensitive) == .orderedSame
    }

    var body: some View {
        VStack(spacing: 16) {
            SheetTitle("Delete all your data?", detail: "This removes every record, connection, backup and saved key from this Mac. It cannot be undone. Export your data first if you may need it.")
            TextField("Type “\(Self.word)” to confirm", text: $typed).textFieldStyle(.roundedBorder).disabled(deleting)
            if deleting { ProgressView(model.jobs.running.isEmpty ? "Deleting…" : "Stopping running jobs…").controlSize(.small) }
            if let problem { ProblemText(problem) }
            HStack {
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Delete Everything", role: .destructive, action: delete).disabled(!Self.confirms(typed))
            }
            .disabled(deleting)
        }
        .padding(24)
        .frame(width: 440)
        .interactiveDismissDisabled(deleting)
    }

    private func delete() {
        deleting = true; problem = nil
        Task {
            do {
                try await model.deleteEverything()
                window.sheet = nil; window.threadID = nil
                window.go(Route(model.homePage))
            } catch { problem = String(localized: "Not everything was deleted. \(ShellError.text(error))") }
            deleting = false
        }
    }
}
