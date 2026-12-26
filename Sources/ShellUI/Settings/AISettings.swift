import AppKit
import ShellCore
import SwiftUI

struct AISettings: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowModel.self) private var window
    @State private var statuses: [String: RuntimeStatus] = [:]
    @State private var assistantReady = true

    var body: some View {
        @Bindable var settings = model.settings
        let services = model.services
        Section("Agent in chat") {
            if services.runtimes.isEmpty {
                Text("This app has no chat agent.").foregroundStyle(.secondary)
            } else {
                Picker(selection: $settings.agentRuntime) {
                    ForEach(services.runtimes, id: \.id) { Text(verbatim: $0.name).tag($0.id) }
                } label: { RowText("Agent", detail: "Runs the chat.") }
                ForEach(services.runtimes, id: \.id) { runtime in
                    LabeledContent { status(statuses[runtime.id]) } label: { Text(verbatim: runtime.name) }
                }
                if services.runtimes.contains(where: { $0.id == "api-key" }) { APIKeyRow { await refresh() } }
                LabeledContent {
                    Text("Always on").foregroundStyle(.secondary)
                } label: {
                    RowText("Changes need my approval", detail: "Each change is approved once, for that exact request.")
                }
            }
        }
        .onAppActive { await refresh() }

        if let assistant = services.textAssistant {
            Section("Titles and summaries") {
                Toggle(isOn: $settings.assistantOn) {
                    RowText("Name chats and summarize notes", detail: assistantReady ? "\(assistant.name) does this, whichever agent answers in the chat."
                        : "\(assistant.name) is not available on this Mac now. Chats are named after their first message.")
                }
            }
        }
        if services.mcpServer != nil || !services.mcpClients.isEmpty {
            Section {
                Picker(selection: $settings.mcpAccess) {
                    ForEach(MCPAccess.allCases, id: \.self) { access in
                        RowText(access.title, detail: access.explanation).tag(access)
                    }
                } label: {
                    RowText("Allow access", detail: "When other AI tools can reach \(model.identity.name). The chat in this app always keeps its tools.")
                }
                .pickerStyle(.radioGroup)
                ForEach(services.mcpClients, id: \.id) { MCPClientRow(client: $0) }
            } header: {
                Text("Connect other AI tools")
            } footer: {
                if settings.mcpAccess == .never {
                    Text("Connected tools cannot reach \(model.identity.name) while access is set to Never. The chat in this app still can.").foregroundStyle(.secondary)
                }
            }
        }
        if let server = services.mcpServer {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        RowText("Any other AI tool", detail: "Paste this into the tool’s MCP settings.")
                        Spacer()
                        Button("Copy Setup") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(server.setupText, forType: .string)
                            window.toast = Toast(String(localized: "Setup copied"))
                        }
                    }
                    Text(verbatim: server.setupText).font(.callout.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder private func status(_ status: RuntimeStatus?) -> some View {
        switch status {
        case .ready(let detail): Label { Text(verbatim: detail) } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                .accessibilityLabel("Ready. \(detail)")
        case .notInstalled: Text("Not installed").foregroundStyle(.secondary)
        case .needsSetup(let what): Label { Text(verbatim: what) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
        case .unavailable(let reason, let settings):
            HStack {
                Text(verbatim: reason).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let settings { SystemSettingsButton(url: settings) }
            }
        case nil: ProgressView().controlSize(.small).accessibilityLabel("Checking")
        }
    }

    private func refresh() async {
        for runtime in model.services.runtimes { statuses[runtime.id] = await runtime.status() }
        assistantReady = await model.services.textAssistant?.isAvailable() ?? false
    }
}

/// Opens the place in System Settings that makes an agent available.
struct SystemSettingsButton: View {
    let url: URL
    var body: some View { Button("Open System Settings") { NSWorkspace.shared.open(url) } }
}

extension AppModel {
    /// Where keys and sign-ins are kept, in the store's own words when it has some.
    var secretsNote: String { services.secrets.storageNote ?? String(localized: "Stored in the Keychain on this Mac.") }
}

private extension MCPAccess {
    var title: LocalizedStringKey {
        switch self { case .always: "Always"; case .whileOpen: "While the app is open"; case .never: "Never" }
    }
    var explanation: LocalizedStringKey {
        switch self {
        case .always: "Works even when the app is closed."
        case .whileOpen: "Stops when you quit the app."
        case .never: "Requests from other AI tools are refused."
        }
    }
}

/// The person's own API key: saved in the Keychain, shown again only after Touch ID.
private struct APIKeyRow: View {
    @Environment(AppModel.self) private var model
    let changed: () async -> Void
    @State private var ending: String?
    @State private var shown: String?
    @State private var editing = false
    @State private var typed = ""
    @State private var problem: String?

    var body: some View {
        LabeledContent {
            HStack {
                if editing {
                    SecureField("API key", text: $typed, prompt: Text("Paste your key")).labelsHidden().frame(width: 200).onSubmit(save)
                    Button("Cancel") { editing = false; typed = "" }
                    Button("Save", action: save).disabled(trimmed.isEmpty)
                } else if let ending {
                    Text(verbatim: shown ?? "••••••••" + ending).font(.body.monospaced()).textSelection(.enabled).lineLimit(1).truncationMode(.middle)
                        .accessibilityLabel(shown == nil ? String(localized: "Hidden key ending in \(ending)") : String(localized: "Key shown"))
                    Button(shown == nil ? "Show key" : "Hide key", systemImage: shown == nil ? "eye" : "eye.slash", action: toggleShown)
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                    Button("Replace…") { shown = nil; editing = true }
                    Button("Remove", role: .destructive, action: remove)
                } else {
                    Button("Add Key…") { editing = true }
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                RowText("API key", detail: "Only needed for the agent that uses your own key.")
                Text(verbatim: model.secretsNote).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onAppear(perform: load)
        if let problem { ProblemText(problem) }
    }

    private var trimmed: String { typed.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func load() {
        do { ending = try model.services.secrets.secret(for: SecretKey.agentAPIKey).map { String($0.suffix($0.count > 12 ? 4 : 0)) }; problem = nil }
        catch { problem = ShellError.text(error) }
    }

    private func save() {
        guard !trimmed.isEmpty else { return }
        do {
            try model.services.secrets.set(trimmed, for: SecretKey.agentAPIKey)
            editing = false; typed = ""; load()
            Task { await changed() }
        } catch { problem = ShellError.text(error) }
    }

    private func remove() {
        do {
            try model.services.secrets.delete(SecretKey.agentAPIKey)
            shown = nil; load()
            Task { await changed() }
        } catch { problem = ShellError.text(error) }
    }

    private func toggleShown() {
        if shown != nil { shown = nil; return }
        Task {
            do { shown = try await model.services.secrets.reveal(SecretKey.agentAPIKey, reason: String(localized: "show your API key")); problem = nil }
            catch { problem = ShellError.text(error) }
        }
    }
}

/// One outside AI tool, with its real status and one button. Used here and in first run.
struct MCPClientRow: View {
    private enum Status { case notInstalled, notConnected, connected }
    @Environment(AppModel.self) private var model
    let client: any MCPClientSetup
    @State private var status: Status?
    @State private var busy = false
    @State private var justConnected = false
    @State private var problem: String?

    var body: some View {
        LabeledContent {
            HStack {
                if busy || status == nil { ProgressView().controlSize(.small).accessibilityLabel("Checking") }
                switch status {
                case .connected:
                    Label("Connected", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Button("Disconnect") { change { try await client.disconnect() } }.disabled(busy)
                        .accessibilityLabel("Disconnect \(client.name)")
                case .notConnected:
                    Button("Connect") { change { try await client.connect(); justConnected = true; model.askToNotify() } }.disabled(busy)
                        .accessibilityLabel("Connect \(client.name)")
                case .notInstalled: Text("Not installed").foregroundStyle(.secondary)
                case nil: EmptyView()
                }
            }
        } label: {
            // It reads its settings only when it opens.
            if justConnected, client.id == "claude-desktop" { RowText(verbatim: client.name, detail: String(localized: "Quit and reopen \(client.name) to use it.")) }
            else { Text(verbatim: client.name) }
        }
        .onAppActive { await refresh() }
        if let problem { ProblemText(problem) }
    }

    private func refresh() async {
        status = await client.isInstalled() ? (await client.isConnected() ? .connected : .notConnected) : .notInstalled
    }

    private func change(_ work: @escaping () async throws -> Void) {
        busy = true; problem = nil; justConnected = false
        Task {
            do { try await work() } catch { problem = ShellError.text(error) }
            await refresh()
            busy = false
        }
    }
}
