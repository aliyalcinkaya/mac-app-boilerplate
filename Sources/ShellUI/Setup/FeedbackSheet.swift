import AppKit
import ShellCore
import SwiftUI

struct FeedbackSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowModel.self) private var window
    @Environment(\.dismiss) private var dismiss
    @State private var message = ""
    @State private var email = ""
    @State private var attaches = true
    /// Made once, so what the person looked at is what gets sent.
    @State private var diagnostics: URL?
    /// What is going on, while something is.
    @State private var busy: LocalizedStringKey?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.identity.feedbackURL == nil { unavailable } else { form }
        }
        .padding(24)
        .frame(width: 440)
        .disabled(busy != nil)
    }

    @ViewBuilder private var form: some View {
        SheetTitle("Send feedback", detail: "Goes to the maker of \(model.identity.name).", icon: false)
        TextField("Feedback", text: $message, prompt: Text("What happened?"), axis: .vertical)
            .labelsHidden().lineLimit(6...12).textFieldStyle(.roundedBorder)
        TextField("Email", text: $email, prompt: Text("Your email, if you want a reply")).labelsHidden().textFieldStyle(.roundedBorder)
            .textContentType(.emailAddress)
        HStack {
            Toggle("Attach diagnostics (recent logs, app and macOS version)", isOn: $attaches)
            Spacer()
            Button("Look at It First") { showDiagnostics() }.buttonStyle(.link).disabled(!attaches)
        }
        if let problem { ProblemText(problem) }
        HStack {
            progress
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Send", action: send).keyboardShortcut(.defaultAction).disabled(trimmed.isEmpty)
        }
    }

    @ViewBuilder private var unavailable: some View {
        SheetTitle("Feedback cannot be sent from here",
                   detail: "This copy of \(model.identity.name) has no address for feedback. You can make a diagnostics file and send it yourself.", icon: false)
        if let problem { ProblemText(problem) }
        HStack {
            Button("Show Diagnostics in Finder") { showDiagnostics() }
            progress
            Spacer()
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
        }
    }

    @ViewBuilder private var progress: some View {
        if let busy { ProgressView().controlSize(.small); Text(busy).font(.callout).foregroundStyle(.secondary) }
    }

    private var trimmed: String { message.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func collected() async throws -> URL {
        if let diagnostics { return diagnostics }
        // Reading the Mac's log takes several seconds.
        busy = "Collecting diagnostics…"
        let url = try await model.services.diagnostics.collect()
        diagnostics = url
        return url
    }

    private func perform(_ work: @escaping () async throws -> Void) {
        busy = "Working…"; problem = nil
        Task {
            do { try await work() } catch { problem = ShellError.text(error) }
            busy = nil
        }
    }

    private func showDiagnostics() { perform { NSWorkspace.shared.activateFileViewerSelecting([try await collected()]) } }

    private func send() {
        perform {
            let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
            let diagnostics = attaches ? try await collected() : nil
            busy = "Sending…"
            try await model.services.feedback.send(message: trimmed, email: address.isEmpty ? nil : address, diagnostics: diagnostics)
            window.toast = Toast(String(localized: "Feedback sent. Thank you."))
            dismiss()
        }
    }
}
