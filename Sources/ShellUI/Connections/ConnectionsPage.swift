import AppKit
import ShellCore
import SwiftUI

/// Every service the app can connect to, with the connected ones first. `<page>/<connection or connector id>` opens one directly.
public struct ConnectionsPage: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowModel.self) private var window
    @State private var search = ""
    @State private var category: ConnectorCategory?
    @State private var selection: Set<String> = []
    public init() {}

    public var body: some View {
        let connectors = model.services.connections?.connectors ?? []
        if connectors.isEmpty && model.connections.isEmpty {
            EmptyState("No integrations", symbol: "square.grid.2x2", message: "\(model.identity.name) has no services to connect to.")
        } else {
            let sections = Self.sections(connectors, model.connections, search: search, category: category)
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    TextField("Search integrations", text: $search, prompt: Text("Search \(connectors.count) services"))
                        .textFieldStyle(.roundedBorder).frame(maxWidth: 280)
                    Picker("Category", selection: $category) {
                        Text("All categories").tag(ConnectorCategory?.none)
                        Divider()
                        ForEach(ConnectorCategory.allCases.filter { kind in connectors.contains { $0.category == kind } }) { Text(verbatim: $0.title).tag(Optional($0)) }
                    }
                    .labelsHidden().fixedSize()
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                Divider()
                if sections.isEmpty {
                    ContentUnavailableView.search(text: search)
                } else {
                    ListDetailPage("integrations", label: "Integrations", sections: sections, selection: Binding(get: { selection }, set: { select($0) })) { item in
                        IntegrationRow(item: item)
                    } detail: { item in
                        switch item {
                        case .connection(let connection, let connector): ConnectionDetail(connection: connection, connector: connector)
                        case .service(let connector): ServiceDetail(connector: connector)
                        }
                    } menu: { ids in
                        if let id = ids.first, ids.count == 1, let connection = model.connections.first(where: { $0.id == id }) {
                            Button("Sync Now") { model.syncNow(connection, in: window) }.disabled(connection.status == .expired || model.syncJob(connection) != nil)
                        } else if let id = ids.first, ids.count == 1 {
                            Button("Connect…") { window.sheet = .connect(connectorID: id) }
                        }
                    }
                }
            }
            .onChange(of: window.visits, initial: true) {
                guard let item = window.route.item else { return }
                let id = Self.find(item, in: model.connections)
                // Whatever is searched for must not hide what a link asks for. A row picked here is already in the list, so the search stays.
                if !sections.contains(where: { $0.items.contains { $0.id == id } }) { search = ""; category = nil }
                selection = [id]
            }
            .onChange(of: model.connections, initial: true) { old, now in follow(old, now, connectors) }
            .onChange(of: [search, category?.id ?? ""]) { if let first = sections.first?.items.first, !sections.contains(where: { $0.items.contains { selection.contains($0.id) } }) { selection = [first.id] } }
        }
    }

    /// The connected ones, then the others by category. Nothing here reads a connector's form, so it stays quick with hundreds.
    static func sections(_ connectors: [any Connector], _ connections: [Connection], search: String, category: ConnectorCategory?) -> [ListSection<IntegrationItem>] {
        let words = search.split(whereSeparator: \.isWhitespace), byID = Dictionary(connectors.map { ($0.id, $0) }) { first, _ in first }
        func fits(_ connector: (any Connector)?, _ texts: String...) -> Bool {
            (category == nil || connector?.category == category) && words.allSatisfy { word in texts.contains { $0.localizedStandardContains(word) } }
        }
        let connected = connections.map { IntegrationItem.connection($0, byID[$0.connectorID]) }.filter { item in
            guard case .connection(let connection, let connector) = item else { return false }
            return fits(connector, connector?.name ?? connection.connectorID, connection.label, connector?.category.title ?? "")
        }
        let taken = Set(connections.map(\.connectorID))
        let others = Dictionary(grouping: byID.values.filter { !taken.contains($0.id) && fits($0, $0.name, $0.summary, $0.category.title) }, by: \.category)
        return ([ListSection("connected", title: String(localized: "Connected"), items: connected)] + ConnectorCategory.allCases.map { kind in
            ListSection(kind.id, title: kind.title, items: (others[kind] ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.map(IntegrationItem.service))
        }).filter { !$0.items.isEmpty }
    }

    /// A link to a service that is connected opens its connection.
    static func find(_ id: String, in connections: [Connection]) -> String { connections.first { $0.id == id || $0.connectorID == id }?.id ?? id }

    private func select(_ ids: Set<String>) {
        selection = ids
        if ids.count == 1, let id = ids.first { window.go(Route(window.route.page, item: id)) }
    }

    /// Stays with a service when it is connected or disconnected.
    private func follow(_ old: [Connection], _ now: [Connection], _ connectors: [any Connector]) {
        let added = now.first { connection in !old.contains { $0.id == connection.id } }
        selection = Set(selection.map { id in
            if old.count < now.count, let added, added.connectorID == id || old.contains(where: { $0.id == id && $0.connectorID == added.connectorID }) { return added.id }
            if let gone = old.first(where: { $0.id == id }), !now.contains(where: { $0.id == id }) { return Self.find(gone.connectorID, in: now) }
            return Self.find(id, in: now)
        })
        if selection.isEmpty, let first = Self.sections(connectors, now, search: search, category: category).first?.items.first { selection = [first.id] }
    }
}

/// One row of the list.
enum IntegrationItem: Identifiable {
    /// Without a connector when this version of the app no longer has it.
    case connection(Connection, (any Connector)?), service(any Connector)
    var id: String { switch self { case .connection(let connection, _): connection.id; case .service(let connector): connector.id } }
}

private struct IntegrationRow: View {
    @Environment(AppModel.self) private var model
    let item: IntegrationItem

    var body: some View {
        switch item {
        case .connection(let connection, let connector):
            row(connector?.symbol ?? "questionmark.app", connector?.name ?? connection.connectorID, connection.label) {
                if model.syncJob(connection) != nil { ProgressView().controlSize(.small).accessibilityLabel("Syncing") }
                else { Image(systemName: connection.status.symbol).foregroundStyle(connection.status.color).accessibilityLabel(Text(connection.status.title)) }
            }
        case .service(let connector): row(connector.symbol, connector.name, connector.status?.title ?? connector.summary) { EmptyView() }
        }
    }

    private func row(_ symbol: String, _ name: String, _ detail: String, @ViewBuilder state: () -> some View) -> some View {
        HStack(spacing: 8) {
            Label {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: name).lineLimit(1)
                    Text(verbatim: detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
            } icon: { Image(systemName: symbol) }
            Spacer(minLength: 4)
            state()
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

private struct DetailHeader<Buttons: View>: View {
    let symbol: String, name: String, detail: String
    @ViewBuilder let buttons: Buttons
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol).font(.title).foregroundStyle(.tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: name).font(.title2.bold()).textSelection(.enabled).accessibilityAddTraits(.isHeader)
                Text(verbatim: detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            Spacer(minLength: 8)
            buttons.fixedSize()
        }
        .padding(.horizontal, 20).padding(.top, 20)
    }
}

/// A service that is not connected: what it is, and what a person needs to connect it.
private struct ServiceDetail: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowModel.self) private var window
    let connector: any Connector

    var body: some View {
        VStack(spacing: 0) {
            DetailHeader(symbol: connector.symbol, name: connector.name, detail: connector.summary) {
                Button("Connect…") { window.sheet = .connect(connectorID: connector.id) }.buttonStyle(.borderedProminent)
                    .accessibilityLabel(Text("Connect \(connector.name)"))
            }
            Form {
                Section("What you need") { needs }
                Section("About") {
                    LabeledContent("Category") { Text(verbatim: connector.category.title) }
                    if let status = connector.status {
                        LabeledContent {
                            Text(verbatim: status.title)
                        } label: { Text("Status"); Text(status.explanation) }
                    }
                    if let tables = (connector as? any FormConnector)?.fields.first(where: { $0.kind == .list && !$0.options.isEmpty }) {
                        LabeledContent("Reads") { Text(verbatim: tables.options.map(\.label).joined(separator: ", ")).textSelection(.enabled).multilineTextAlignment(.leading) }
                    }
                    LabeledContent("Changes") { Text("None. It only reads.") }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
    }

    @ViewBuilder private var needs: some View {
        let fields = (connector as? any FormConnector)?.fields.filter { $0.isRequired && $0.defaultValue == nil } ?? []
        switch connector.auth {
        case .oauth(let provider):
            Text("An account with \(connector.name). You sign in on its own page, in the browser.")
            if model.services.connections?.hasOAuthClient(connectorID: connector.id) == false {
                Text("An OAuth client of your own. You register one with \(connector.name) once, and the next step shows the address to give it.")
                if let url = provider.registerURL { Link("Register a client", destination: url) }
            }
        case .token(let label, let help, let helpURL):
            if fields.isEmpty { need(label, help) }
            if let url = (connector as? any FormConnector)?.helpURL ?? helpURL { Link("Where to find it", destination: url) }
        }
        ForEach(fields) { need($0.label, $0.help) }
    }

    private func need(_ label: String, _ help: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: label)
            if !help.isEmpty { Text(verbatim: help).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
        }
    }
}

struct ConnectionDetail: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowModel.self) private var window
    let connection: Connection
    /// Nil when this version of the app no longer has the connector.
    let connector: (any Connector)?
    @State private var secret: String?
    @State private var tables: [String] = []

    private var name: String { connector?.name ?? connection.connectorID }
    private var syncing: Job? { model.syncJob(connection) }

    var body: some View {
        VStack(spacing: 0) {
            DetailHeader(symbol: connector?.symbol ?? "questionmark.app", name: name, detail: connection.label) {
                if connection.status == .expired {
                    Button("Reconnect…") { window.sheet = .reconnect(connectionID: connection.id) }.buttonStyle(.borderedProminent)
                } else if let syncing {
                    Button("Stop") { model.jobs.cancel(syncing.id) }
                } else {
                    Button("Sync Now") { model.syncNow(connection, in: window) }.buttonStyle(.borderedProminent).disabled(connector == nil)
                }
            }
            Form {
                Section("Sync") {
                    LabeledContent("Status") {
                        Label { Text(connection.status.title) } icon: { Image(systemName: connection.status.symbol).foregroundStyle(connection.status.color) }
                    }
                    if connection.status != .connected, let error = connection.lastError {
                        Text(verbatim: error).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                    if let syncing {
                        ProgressView(value: syncing.progress) { Text(verbatim: syncing.detail ?? String(localized: "Syncing…")).lineLimit(1) }.progressViewStyle(.linear)
                    } else {
                        LabeledContent("Last synced") {
                            if let date = connection.lastSyncedAt {
                                TimelineView(.periodic(from: .now, by: 60)) { _ in Text(date, format: .relative(presentation: .named)) }
                                    .help(Text(date, format: .dateTime))
                            } else { Text("Not synced yet") }
                        }
                    }
                }
                Section("Tables") {
                    if tables.isEmpty { Text("The first sync makes them.").foregroundStyle(.secondary) }
                    ForEach(tables, id: \.self) { Text(verbatim: $0).textSelection(.enabled) }
                }
                Section("Settings") {
                    Picker(selection: access) {
                        Text("Off").tag(AgentAccess.off)
                        Text("Read").tag(AgentAccess.read)
                        if model.canWriteToServices { Text("Read and write").tag(AgentAccess.readWrite) }
                    } label: { Text("Agent access"); Text("What AI tools may do with this connection. Changes still need your approval.") }
                    if connector is any FormConnector {
                        LabeledContent("Setup") { Button("Change…") { window.sheet = .connectionSettings(connectionID: connection.id) } }
                    } else if connector != nil {
                        LabeledContent("Sign-in") { Button("Reconnect…") { window.sheet = .reconnect(connectionID: connection.id) } }
                    }
                    if case .token = connector?.auth {
                        LabeledContent("Saved key") {
                            Button("Show…", action: reveal).help("Show the saved key, after Touch ID").accessibilityLabel("Show Saved Key")
                                .popover(isPresented: Binding { secret != nil } set: { if !$0 { secret = nil } }) { SecretView(secret: secret ?? "") }
                        }
                    }
                    if connector != nil {
                        LabeledContent("Another account") { Button("Connect…") { window.sheet = .connect(connectorID: connection.connectorID) }.accessibilityLabel("Connect Another Account") }
                    }
                    LabeledContent {
                        Button("Disconnect") { model.disconnect(connection, name: name, in: window) }
                    } label: { Text("Disconnect"); Text("Removes the sign-in. The tables stay on this Mac.") }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
        // A sync may add tables, and it ends with a new date or a new problem.
        .task(id: connection) { tables = (try? model.services.connections?.tables(of: connection)) ?? [] }
    }

    private var access: Binding<AgentAccess> {
        Binding { model.shownAccess(connection) } set: { model.setAccess($0, for: connection, in: window) }
    }

    private func reveal() {
        Task {
            do {
                let key = SecretKey.connection(connection.id)
                if let value = try await model.services.secrets.reveal(key, reason: String(localized: "show the saved key for \(name)")) { secret = Self.shown(value, connector) }
                else { window.toast = Toast(String(localized: "There is no saved key for \(name). Reconnect to save one.")) }
            } catch let error as ShellError where error.kind == .notAllowed {
                // Touch ID was cancelled; nothing to say.
            } catch { window.toast = Toast(ShellError.wrap(error).message) }
        }
    }

    /// Saved as JSON, with its expiry or with every answer of a form. Of a form only the secret answers are shown.
    static func shown(_ saved: String, _ connector: (any Connector)?) -> String {
        guard let credential = try? JSONValue(parsing: saved) else { return saved }
        let secrets = (connector as? any FormConnector)?.fields.filter { $0.kind == .secret } ?? []
        let answers = secrets.compactMap { field in (credential["answers"]?[field.key]?.stringValue).map { (field.label, $0) } }
        return switch answers.count {
        case 0: credential["accessToken"]?.stringValue ?? saved
        case 1: answers[0].1
        default: answers.map { "\($0.0): \($0.1)" }.joined(separator: "\n")
        }
    }
}

private extension Connection.Status {
    var title: LocalizedStringKey {
        switch self { case .connected: "Connected"; case .expired: "Sign-in expired"; case .error: "Last sync failed" }
    }
    var symbol: String { self == .connected ? "checkmark.circle.fill" : "exclamationmark.triangle.fill" }
    var color: Color { switch self { case .connected: .green; case .expired: .orange; case .error: .red } }
}

private extension ConnectorStatus {
    var explanation: LocalizedStringKey {
        switch self {
        case .recorded: "Tested with saved replies of this service, not with a real account."
        case .untested: "Not tested with a real account."
        }
    }
}

/// A saved key, on screen for 30 seconds at most.
private struct SecretView: View {
    @Environment(\.dismiss) private var dismiss
    let secret: String
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: secret).font(.body.monospaced()).textSelection(.enabled).lineLimit(4).frame(maxWidth: 320, alignment: .leading)
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(secret, forType: .string)
                // Clipboard managers that follow this convention do not keep it.
                NSPasteboard.general.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
                dismiss()
            }
        }
        .padding(14)
        .task { if (try? await Task.sleep(for: .seconds(30))) != nil { dismiss() } }
    }
}

extension AppModel {
    func syncJob(_ connection: Connection) -> Job? { jobs.running.first { $0.request == "sync:\(connection.id)" } }

    /// Without a tool that writes to a service, "Read and write" would allow no more than "Read".
    var canWriteToServices: Bool { services.tools.tools.contains(where: \.writesToService) }
    func shownAccess(_ connection: Connection) -> AgentAccess {
        connection.agentAccess == .readWrite && !canWriteToServices ? .read : connection.agentAccess
    }

    func setAccess(_ access: AgentAccess, for connection: Connection, in window: WindowModel) {
        do { try services.connections?.setAgentAccess(access, for: connection.id) } catch { window.toast = Toast(ShellError.wrap(error).message) }
    }

    /// Takes the connection off the screen at once. Nothing is deleted while the toast and Edit › Undo still offer it back.
    func disconnect(_ connection: Connection, name: String, in window: WindowModel) {
        /// Its own target, so the end of this offer takes no other step off the Undo menu. The toast keeps it alive.
        final class Step {}
        let step = Step()
        leaving.insert(connection.id)
        let message = connection.agentAccess == .off
            ? String(localized: "\(name) disconnected. Synced data stays on this Mac, hidden from AI tools.")
            : String(localized: "\(name) disconnected. Synced data stays on this Mac.")
        window.toast = Toast(message, actionTitle: "Undo",
                             action: { [weak self] in self?.leaving.remove(connection.id) },
                             onClose: { [weak self, weak window] in
                                 window?.undoManager?.removeAllActions(withTarget: step)
                                 self?.finishDisconnecting(connection, name)
                             })
        window.undoManager?.registerUndo(withTarget: step) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                // First, because closing the toast carries out what is still leaving.
                self?.leaving.remove(connection.id)
                window?.toast = nil
            }
        }
        window.undoManager?.setActionName(String(localized: "Disconnect"))
    }

    private func finishDisconnecting(_ connection: Connection, _ name: String) {
        guard leaving.contains(connection.id), let manager = services.connections else { return }
        if let job = syncJob(connection) { jobs.cancel(job.id) }
        disconnecting[connection.id] = Task {
            do { try await manager.disconnect(connection) } catch {
                notify(AppNotice(title: String(localized: "\(name) is still connected"), body: ShellError.text(error), group: "connection:\(connection.id)"))
            }
            leaving.remove(connection.id)
            disconnecting[connection.id] = nil
        }
    }

    /// Goes on when the window closes, because it runs as a job.
    func syncNow(_ connection: Connection, in window: WindowModel) {
        guard let manager = services.connections else { return }
        askToNotify()
        Task { [weak window] in
            do { try await manager.sync(connection) }
            catch is CancellationError {}
            catch { window?.toast = Toast(ShellError.text(error)) }
        }
    }
}
