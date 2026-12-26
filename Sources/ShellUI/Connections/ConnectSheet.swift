import AppKit
import ShellCore
import SwiftUI

/// Connects a service for the first time.
public struct ConnectSheet: View {
    @Environment(AppModel.self) private var model
    private let connectorID: String
    public init(connectorID: String) { self.connectorID = connectorID }
    public var body: some View {
        CredentialSheet(connector: model.services.connections?.connectors.first { $0.id == connectorID }, connection: nil)
    }
}

/// Signs in again for a connection that stopped working, or changes the answers of its setup form. Its settings and data stay.
public struct ReconnectSheet: View {
    @Environment(AppModel.self) private var model
    private let connectionID: String, changesAnswers: Bool
    public init(connectionID: String, changesAnswers: Bool = false) { self.connectionID = connectionID; self.changesAnswers = changesAnswers }
    public var body: some View {
        let connection = model.connections.first { $0.id == connectionID }
        CredentialSheet(connector: model.services.connections?.connectors.first { $0.id == connection?.connectorID }, connection: connection, changesAnswers: changesAnswers)
    }
}

private struct CredentialSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowModel.self) private var window
    @Environment(\.dismiss) private var dismiss
    let connector: (any Connector)?
    /// The connection to renew, or nil for a new one.
    let connection: Connection?
    /// With the sign-in it has.
    var changesAnswers = false
    @State private var token = ""
    @State private var answers: [String: String] = [:]
    @State private var clientID = ""
    @State private var clientSecret = ""
    @State private var editsClient = false
    @State private var work: Task<Void, Never>?
    @State private var problem: ShellError?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let connector, let manager = model.services.connections {
                HStack(spacing: 12) {
                    Image(systemName: connector.symbol).font(.title).foregroundStyle(.tint).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(connection == nil ? "Connect \(connector.name)" : changesAnswers ? "Change \(connector.name)" : "Reconnect \(connector.name)").font(.title3.bold())
                            .accessibilityAddTraits(.isHeader)
                        Text(verbatim: connection?.label ?? connector.summary).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        if connection == nil, let status = connector.status { Text(verbatim: status.title).font(.callout).foregroundStyle(.secondary) }
                    }
                }
                switch connector.auth {
                case _ where changesAnswers: answersForm(connector, manager)
                case .token where connector is any FormConnector: answersForm(connector, manager)
                case .token(let label, let help, let helpURL): tokenForm(connector, manager, label: label, help: help, helpURL: helpURL)
                case .oauth(let provider):
                    if editsClient || !manager.hasOAuthClient(connectorID: connector.id) { clientForm(connector, manager, provider) }
                    else { signInForm(connector, manager, provider) }
                }
            } else {
                Text("This version of \(model.identity.name) cannot connect to this service.")
                buttons {}
            }
        }
        .padding(24)
        .frame(width: connector is any FormConnector ? 540 : 460)
        .onAppear { if let connection { answers = (try? model.services.connections?.answers(of: connection)) ?? [:] } }
        .onDisappear { work?.cancel() }
    }

    // MARK: Token

    private func tokenForm(_ connector: any Connector, _ manager: any ConnectionManaging, label: String, help: String, helpURL: URL?) -> some View {
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        return Group {
            Text(verbatim: help).fixedSize(horizontal: false, vertical: true)
            if let helpURL { Link("Where to find it", destination: helpURL) }
            SecureField(label, text: $token, prompt: Text(verbatim: label)).textFieldStyle(.roundedBorder).labelsHidden()
            footnote(model.secretsNote)
            buttons {
                Button(connection == nil ? "Connect" : "Reconnect") {
                    run(connector) {
                        if let connection { try await manager.reconnect(connection, token: value) }
                        else { try await manager.connect(connectorID: connector.id, token: value) }
                    }
                }
                .keyboardShortcut(.defaultAction).disabled(value.isEmpty || work != nil)
            }
        }
    }

    // MARK: Setup form

    private func fields(_ connector: any Connector) -> [ConnectorField] { (connector as? any FormConnector)?.fields ?? [] }

    /// Only what differs from the standard answer, so a date like 30 days ago moves on with time.
    private func given(_ fields: [ConnectorField]) -> [String: String] {
        let trimmed = answers.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        return trimmed.filter { key, value in !value.isEmpty && fields.contains { $0.key == key && $0.defaultValue != value } }
    }

    private func isComplete(_ fields: [ConnectorField]) -> Bool {
        let given = given(fields)
        return fields.allSatisfy { !$0.isRequired || $0.defaultValue != nil || given[$0.key] != nil || ($0.kind == .secret && connection != nil) }
    }

    private func answersForm(_ connector: any Connector, _ manager: any ConnectionManaging) -> some View {
        let fields = fields(connector)
        return Group {
            if let url = (connector as? any FormConnector)?.helpURL { Link("Where to find your key and access", destination: url) }
            SetupForm(fields: fields, answers: $answers, isNew: connection == nil)
            footnote(model.secretsNote)
            buttons {
                Button(connection == nil ? "Connect" : changesAnswers ? "Save" : "Reconnect") {
                    run(connector) {
                        if let connection { try await manager.change(connection, answers: given(fields)) }
                        else { try await manager.connect(connectorID: connector.id, answers: given(fields)) }
                    }
                }
                .keyboardShortcut(.defaultAction).disabled(!isComplete(fields) || work != nil)
            }
        }
    }

    // MARK: OAuth

    private func signInForm(_ connector: any Connector, _ manager: any ConnectionManaging, _ provider: OAuthProvider) -> some View {
        let fields = fields(connector)
        return Group {
            if !fields.isEmpty { SetupForm(fields: fields, answers: $answers, isNew: connection == nil) }
            Text("macOS opens the sign-in page of \(provider.authorizeURL.host() ?? connector.name). \(model.identity.name) never sees your password.")
                .fixedSize(horizontal: false, vertical: true)
            if !provider.scopes.isEmpty {
                LabeledContent("Asks for") { Text(verbatim: provider.scopes.joined(separator: ", ")).textSelection(.enabled) }
            }
            Button("Change client ID…") { editsClient = true }.buttonStyle(.link).disabled(work != nil)
            buttons {
                Button("Sign In") { signIn(connector, manager) }.keyboardShortcut(.defaultAction).disabled(!isComplete(fields) || work != nil)
            }
        }
    }

    private func clientForm(_ connector: any Connector, _ manager: any ConnectionManaging, _ provider: OAuthProvider) -> some View {
        let id = clientID.trimmingCharacters(in: .whitespacesAndNewlines), secret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        let redirect = manager.redirectAddress(connectorID: connector.id)
        return Group {
            Text("\(connector.name) needs an OAuth client of your own. Register one with the redirect address below, then paste its details here.")
                .fixedSize(horizontal: false, vertical: true)
            if let url = provider.registerURL { Link("Register a client", destination: url) }
            Form {
                if let redirect {
                    LabeledContent("Redirect address") { HStack {
                        Text(verbatim: redirect).font(.callout.monospaced()).textSelection(.enabled)
                        Button("Copy Redirect Address", systemImage: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(redirect, forType: .string)
                        }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).help("Copy")
                    } }
                }
                TextField("Client ID", text: $clientID)
                if provider.needsClientSecret { SecureField("Client secret", text: $clientSecret) }
            }
            footnote(model.secretsNote)
            buttons {
                Button(fields(connector).isEmpty ? "Save and Sign In" : "Save and Continue") {
                    do {
                        try manager.setOAuthClient(id: id, secret: provider.needsClientSecret ? secret : nil, connectorID: connector.id)
                        editsClient = false; clientSecret = ""
                        // A form comes next, when there is one.
                        if fields(connector).isEmpty { signIn(connector, manager) }
                    } catch { problem = ShellError.wrap(error) }
                }
                .keyboardShortcut(.defaultAction).disabled(id.isEmpty || (provider.needsClientSecret && secret.isEmpty) || work != nil)
            }
        }
    }

    private func signIn(_ connector: any Connector, _ manager: any ConnectionManaging) {
        let fields = fields(connector), answers = fields.isEmpty ? nil : given(fields)
        run(connector) {
            if let connection { try await manager.reconnect(connection, token: nil, answers: answers) }
            else { try await manager.signIn(connectorID: connector.id, answers: answers) }
        }
    }

    // MARK: Shared

    private func footnote(_ text: String) -> some View { Text(verbatim: text).fixedSize(horizontal: false, vertical: true).font(.callout).foregroundStyle(.secondary) }

    private func buttons(@ViewBuilder _ action: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let problem {
                Label { Text(verbatim: [problem.message, problem.recovery].compactMap(\.self).joined(separator: " ")) }
                    icon: { Image(systemName: "exclamationmark.triangle") }
                    .foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if work != nil { ProgressView().controlSize(.small).accessibilityLabel("Connecting") }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                action()
            }
        }
    }

    private func run(_ connector: any Connector, _ connect: @escaping @MainActor () async throws -> Connection) {
        problem = nil
        work = Task {
            defer { work = nil }
            do {
                let connected = try await connect()
                if connection == nil { model.track("connection_added", ["connector": .string(connector.id)]) }
                token = ""; answers = [:]
                window.sheet = nil
                window.toast = Toast(changesAnswers ? String(localized: "\(connector.name) changed") : String(localized: "\(connector.name) connected"), actionTitle: "Sync Now") { [model, window] in
                    model.syncNow(connected, in: window)
                }
            } catch is CancellationError {
            } catch { if !Task.isCancelled { problem = ShellError.wrap(error) } }
        }
    }
}
