import ShellCore
import SwiftUI

/// The license's state with what can be done about it. Used in Settings, first run and the license sheet.
struct LicenceControls: View {
    @Environment(AppModel.self) private var model
    @State private var key = ""
    @State private var problem: String?
    @State private var removing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            summary
            if case .licensed = model.licence {
                Button("Remove License…", role: .destructive) { removing = true }
            } else {
                HStack {
                    TextField("License key", text: $key, prompt: Text("Paste your license key")).labelsHidden()
                        .textFieldStyle(.roundedBorder).onSubmit(activate)
                    Button("Activate", action: activate).disabled(trimmed.isEmpty)
                }
            }
            if let problem { ProblemText(problem) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { model.refreshLicence() }
        .confirmationDialog("Remove the license from this Mac?", isPresented: $removing) {
            Button("Remove License", role: .destructive) { attempt { try $0.deactivate() } }
        } message: { Text("Keep your key. You need it to activate again.") }
    }

    private var trimmed: String { key.trimmingCharacters(in: .whitespacesAndNewlines) }

    @ViewBuilder private var summary: some View {
        switch model.licence {
        case .notNeeded: Text("No license yet.").foregroundStyle(.secondary)
        case .trial(let days): Text(days == 1 ? "Your trial ends in 1 day." : "Your trial ends in \(days) days.")
        case .trialEnded: Text("Your trial has ended. Enter a license key to go on.")
        case .invalid(let reason): ProblemText(reason)
        case .licensed(let name, let until):
            VStack(alignment: .leading, spacing: 2) {
                Label("Licensed to \(name)", systemImage: "checkmark.seal.fill")
                if let until { Text("Updates until \(until.formatted(date: .long, time: .omitted))").font(.callout).foregroundStyle(.secondary) }
            }
        }
    }

    private func activate() {
        guard !trimmed.isEmpty else { return }
        attempt {
            if case .invalid(let reason) = try $0.activate(trimmed) { throw ShellError(.invalid, reason) }
            key = ""
        }
    }

    private func attempt(_ work: (any LicenceManaging) throws -> Void) {
        guard let licence = model.services.licence else { return }
        do { try work(licence); problem = nil } catch { problem = ShellError.text(error) }
        model.refreshLicence()
    }
}
