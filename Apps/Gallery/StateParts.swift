import ShellCore
import ShellUI
import SwiftUI

struct StateParts: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window
    @State private var hasAction = true
    @State private var kind = ShellError.Kind.signInExpired
    private let kinds: [(ShellError.Kind, LocalizedStringKey)] = [
        (.signInExpired, "Sign-in expired"), (.offline, "Offline"), (.notAllowed, "Not allowed"), (.notFound, "Not found"),
        (.invalid, "Not valid"), (.unavailable, "Not available"), (.failed, "Failed")]

    var body: some View {
        Entry(.loading, "Gray shapes while a page reads its data.") { LoadingState().framed(height: 280) }
        Entry(.empty, "Says what belongs here and offers the one thing to do.") {
            Toggle("With a button", isOn: $hasAction)
        } live: {
            EmptyState("No projects yet", symbol: "folder", message: "Projects keep notes and files together.",
                       actionTitle: hasAction ? "New Project" : nil, action: hasAction ? { window.toast = Toast("Your code runs here") } : nil)
                .framed(height: 240)
        }
        Entry(.error, "One sentence, and one button only when it can help.") {
            Picker("Kind", selection: $kind) { ForEach(kinds, id: \.0) { Text($0.1).tag($0.0) } }
        } live: {
            ErrorState(error) { window.toast = Toast("Your code runs here") }.framed(height: 240)
        }
        Entry(.offline, "The frame shows this above every page. Turn it on and look at the top of this window too.") {
            Toggle("Offline", isOn: Binding(get: { !app.isOnline }, set: { Demo.network.isOnline = !$0 }))
        } live: {
            if app.isOnline { Text("Nothing to see while there is a connection.").foregroundStyle(.secondary) } else { OfflineBanner() }
        }
        Entry(.toast, "At the bottom of the window. It waits while the pointer is on it.") {
            Button("Show Message") { window.toast = Toast("Project saved") }
            Button("Show With Undo") { window.toast = Toast("Project deleted", actionTitle: "Undo") { window.toast = Toast("Project restored") } }
        }
    }

    private var error: ShellError {
        switch kind {
        case .signInExpired: ShellError(kind, "The sign-in has expired.", recovery: "Sign in again to go on.")
        case .offline: ShellError(kind, "You’re offline.", recovery: "Check your connection.")
        case .notAllowed: ShellError(kind, "This needs permission.", recovery: "Allow it in Settings, under Permissions.")
        case .notFound: ShellError(kind, "This project is gone.")
        case .invalid: ShellError(kind, "This file is not a report.", recovery: "Choose a CSV file.")
        case .unavailable: ShellError(kind, "The service is not answering.")
        case .failed: ShellError(kind, "The report could not be made.")
        }
    }
}
