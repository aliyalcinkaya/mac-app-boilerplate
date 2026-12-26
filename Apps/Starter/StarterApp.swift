import AppIntents
import AppKit
import ShellAgent
import ShellAppleIntelligence
import ShellCore
import ShellData
import ShellEditor
import ShellEngine
import ShellIntegrations
import ShellLicence
import ShellSecrets
import ShellSpeech
import ShellStore
import ShellSystem
import ShellTelemetry
import ShellUI
import ShellUpdates
import StarterCore

/// Puts the app together from the modules it links. Take a module out here to leave its feature out; its UI goes with it.
final class StarterApp {
    let model: AppModel
    let library: Library
    private let core: AppCore
    private let updater: SparkleUpdater
    private let telemetry: Telemetry
    /// A program of the app's own, such as one written in Rust. Only when App.env names one.
    private let engine: EngineClient?
    #if DEBUG
    private var testChannel: AgentTestChannel?
    #endif

    init() throws {
        core = try AppCore()
        let core = core, identity = core.identity, paths = core.paths, store = core.store, warehouse = core.warehouse, bundle = Bundle.main
        let secrets = KeychainStore(identity: identity, paths: paths)
        // The licence keeps its own store, so deleting all data neither removes a paid key nor starts a new trial.
        let licence = try bundle.setting("ShellLicenceKey").map {
            try LicenceManager(publicKey: $0, secrets: KeychainStore(identity: identity, paths: paths, suffix: "licence"))
        }
        let syncs = paths.root.appending(path: "Connections", directoryHint: .isDirectory)
        let chats = paths.root.appending(path: "Agent", directoryHint: .isDirectory)
        // What a turn of Claude Code or Codex left behind when the app quit in the middle of it, such as copies of attached pictures.
        for item in (try? FileManager.default.contentsOfDirectory(at: chats, includingPropertiesForKeys: nil)) ?? []
        where item.lastPathComponent.hasPrefix("pictures-") || item.lastPathComponent.hasPrefix("instructions-") {
            try? FileManager.default.removeItem(at: item)
        }
        let copies = identity.recordCopies
        let vault = FileVault(store: store, paths: paths, identity: identity, parts: [
            VaultPart(paths.warehouse.lastPathComponent, backUp: { _ = try await warehouse.copyFile(to: $0) }, restore: { try await warehouse.replaceFile(with: $0) },
                      export: { try await warehouse.exportTables(to: $0) }, erase: { try await warehouse.deleteFile() }),
            .folder(paths.files),
            VaultPart("Connections", erase: { if FileManager.default.fileExists(atPath: syncs.path) { try FileManager.default.removeItem(at: syncs) } }),
            VaultPart("Agent", erase: { if FileManager.default.fileExists(atPath: chats.path) { try FileManager.default.removeItem(at: chats) } }),
            VaultPart("Record copies", erase: { if FileManager.default.fileExists(atPath: copies.path) { try FileManager.default.removeItem(at: copies) } }),
            VaultPart("secrets", erase: { try secrets.deleteAll() }),
        ], carryOver: AppCore.keepTablesHidden)

        let jobs = JobsLink()
        let connectionSecrets = ConnectionSecrets(secrets, clients: bundle.setting("ShellOAuthClients") ?? "")
        let connections = ConnectionManager(identity: identity, store: store, secrets: connectionSecrets, warehouse: warehouse, connectors: [
            GitHubConnector(signIn: connectionSecrets.hasClient("github") ? .oauth() : .token), NotionConnector(), FileConnector(),
        ] + ConnectorCatalog.all, syncs: syncs) { title, id, request, work in await jobs.run(title, id, request, work) }

        // Claude Code, Codex and outside AI tools reach the app through the helper beside it. A sandboxed app has none, and Settings says why.
        let server = bundle.setting("ShellHelper").flatMap { helper in
            bundle.executableURL.map { MCPServerInfo(name: identity.urlScheme, command: $0.deletingLastPathComponent().appending(path: helper).path) }
        }
        let tools = ToolRunner(tools: core.tools, store: store)
        updater = SparkleUpdater(paths: paths, store: store, updatesUntil: {
            if case .licensed(_, let until) = licence?.state() { until } else { nil }
        }, backUp: { _ = try await vault.backUp(reason: String(localized: "Before an update")) })
        telemetry = Telemetry(identity: identity, paths: paths, store: store)
        // Sample records stay out of the Mac's own search.
        let spotlight = bundle.isPreview ? nil : SystemSpotlight(identity: identity, paths: paths, connect: connectToEntity)
        library = Library(records: core.records, warehouse: warehouse, photos: PhotoFolder(paths.files), spotlight: spotlight)
        engine = bundle.setting("ShellEngine").flatMap { name in
            bundle.executableURL.map { EngineClient(EngineConfiguration(executable: $0.deletingLastPathComponent().appending(path: name), socket: paths.engineSocket)) }
        }

        let permissions = SystemPermissions(needs: [PermissionNeed(.notifications, reason: String(localized: "When a job finishes or needs approval.")),
                                                    PermissionNeed(.microphone, reason: String(localized: "When you dictate in the chat. The sound stays on this Mac."))])
        let services = ShellServices(
            store: store, vault: vault, secrets: secrets, warehouse: warehouse, connections: connections, tools: tools,
            runtimes: (server.map { [ClaudeCodeRuntime(server: $0, directory: chats), CodexRuntime(server: $0, directory: chats)] } ?? [])
                + [APIKeyRuntime(tools: tools, secrets: secrets),
                   // A small model: it gets the tools that matter most.
                   OnDeviceRuntime(tools: tools, store: store, only: ["list_projects", "save_project", "list_notes", "get_note", "save_note", "list_tables", "query_data"])],
            textAssistant: OnDeviceAssistant(), dictation: SpeechDictation(permissions: permissions),
            mcpClients: server.map { [ClaudeCodeSetup(server: $0), CodexSetup(server: $0), ClaudeDesktopSetup(server: $0)] } ?? [],
            mcpServer: server, updates: updater, licence: licence, telemetry: telemetry,
            permissions: permissions,
            loginItem: SystemLoginItem(), hotkeys: SystemHotkeys(), notifications: SystemNotifications(), spotlight: spotlight,
            diagnostics: SystemDiagnostics(identity: identity, paths: paths, store: store, settingKeys: SettingKey.all),
            feedback: SystemFeedback(identity: identity), mover: ApplicationMover(identity: identity, paths: paths), network: NetworkMonitor())
        model = AppModel(identity: identity, paths: paths, services: services,
                         configuration: .app(library, core: core, connections: connections, engine: engine, hasHelper: server != nil))
        jobs.center = model.jobs
        let library = library, model = model
        AppDependencyManager.shared.add(dependency: library)
        AppDependencyManager.shared.add(dependency: model)
    }

    /// What runs beside the windows. The delegate starts the model itself.
    func start(_ delegate: ShellAppDelegate) {
        library.start(core.store, jobs: model.jobs)
        updater.start(jobs: model.jobs)
        telemetry.start()
        engine?.start()
        if Bundle.main.isPreview {
            Task { [core, library] in
                do { try await SampleData.fill(core.records, core.warehouse) } catch { ShellLog.logger("app").error("No sample data: \(error.localizedDescription, privacy: .public)") }
                await library.refreshTables()
            }
        }
        #if DEBUG
        openTestChannel(delegate)
        #endif
    }

    #if DEBUG
    /// Undo and Redo go to the text in focus first, as from the menu. Whether it can do it, or nil when nothing in focus answers.
    private static func edit(_ action: String, _ window: WindowModel?, perform: Bool = false) -> Bool? {
        let action = Selector(action)
        guard let target = sequence(first: window?.window?.firstResponder, next: { $0?.nextResponder }).compactMap(\.self).first(where: { $0.responds(to: action) }),
              !(target is NSWindow), let judge = target as? any NSUserInterfaceValidations else { return nil }
        let can = judge.validateUserInterfaceItem(NSMenuItem(title: "", action: action, keyEquivalent: ""))
        if can, perform { target.perform(action, with: nil) }
        return can
    }

    /// What scripts/agent can do with a debug build.
    private func openTestChannel(_ delegate: ShellAppDelegate) {
        let handlers = AgentTestHandlers(
            commands: { [model] in
                let undo = delegate.frontWindow?.undoManager
                return model.commands.map { AgentTestCommand(id: $0.id, title: String(localized: $0.title), isEnabled: delegate.canRun(commandID: $0.id)) }
                    + [AgentTestCommand(id: "undo", title: undo?.undoMenuItemTitle ?? "Undo", isEnabled: Self.edit("undo:", delegate.frontWindow) ?? (undo?.canUndo == true)),
                       AgentTestCommand(id: "redo", title: undo?.redoMenuItemTitle ?? "Redo", isEnabled: Self.edit("redo:", delegate.frontWindow) ?? (undo?.canRedo == true))]
            },
            run: { id in
                let undo = delegate.frontWindow?.undoManager
                if ["undo", "redo"].contains(id), Self.edit("\(id):", delegate.frontWindow, perform: true) != nil { return }
                if id == "undo", undo?.canUndo == true { undo?.undo(); return }
                if id == "redo", undo?.canRedo == true { undo?.redo(); return }
                guard delegate.run(commandID: id) else { throw ShellError(.unavailable, "“\(id)” is unknown or not available now.") }
            },
            open: { [model] route in
                guard route.page == "settings" || model.page(route.page) != nil else { throw ShellError(.notFound, "There is no page “\(route.page)”.") }
                model.openRoute?(route, false)
            },
            state: { [model, library] in
                let window = delegate.frontWindow
                return [
                    "page": window.map { .string($0.route.page) } ?? .null, "item": window?.route.item.map(JSONValue.string) ?? .null,
                    "sheet": window?.sheet.map { .string("\($0)") } ?? .null, "toast": window?.toast.map { .string($0.text) } ?? .null,
                    "canUndo": .bool(Self.edit("undo:", window) ?? (window?.undoManager?.canUndo == true)),
                    "canRedo": .bool(Self.edit("redo:", window) ?? (window?.undoManager?.canRedo == true)),
                    "projects": .number(Double(library.projects.count)), "notes": .number(Double(library.notes.count)),
                    "tables": .array(library.tables.map { .string($0.name) }), "connections": .number(Double(model.connections.count)),
                    "approvals": .array(model.pendingApprovals.map { .string($0.summary) }),
                    "jobs": .array(model.jobs.jobs.map { .string("\($0.title): \($0.state.rawValue)") }),
                    "firstRunDone": .bool(model.settings.firstRunDone), "theme": .string(model.settings.theme.rawValue), "online": .bool(model.isOnline),
                ]
            })
        do { testChannel = try AgentTestChannel(identity: core.identity, paths: core.paths, handlers: handlers) }
        catch { ShellLog.logger("app").error("No test channel: \(error.localizedDescription, privacy: .public)") }
    }
    #endif
}

/// The connection manager needs the job center, which the model makes after it.
final class JobsLink {
    var center: JobCenter?
    func run(_ title: String, _ id: String, _ request: String, _ work: @escaping ConnectionManager.JobWork) {
        guard let center else { preconditionFailure("A sync started before the app was put together") }
        center.run(title, id: id, request: request, route: Route("integrations"), work: work)
    }
}

/// The secrets of connections, with the app maker's own OAuth clients from App.env behind them: `github=client id` or
/// `github=client id:client secret`, separated by spaces. A client counts while the person has set none. It is never saved, so deleting
/// all data does not lose it.
nonisolated struct ConnectionSecrets: SecretStore {
    private let secrets: any SecretStore
    private let clients: [String: String]

    init(_ secrets: any SecretStore, clients text: String) {
        self.secrets = secrets
        clients = Dictionary(text.split(separator: " ").compactMap { entry in
            let parts = entry.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { return nil }
            let client = parts[1].split(separator: ":", maxSplits: 1).map(String.init)
            guard let id = client.first else { return nil }
            // As ConnectionManager saves one.
            let saved: JSONValue = .object(["id": .string(id)].merging(client.count > 1 ? ["secret": .string(client[1])] : [:]) { $1 })
            return (SecretKey.oauthClient(parts[0]), saved.canonicalText)
        }) { $1 }
    }

    func hasClient(_ connectorID: String) -> Bool { clients[SecretKey.oauthClient(connectorID)] != nil }

    var storageNote: String? { secrets.storageNote }
    func secret(for key: String) throws -> String? { try secrets.secret(for: key) ?? clients[key] }
    func set(_ secret: String, for key: String) throws { try secrets.set(secret, for: key) }
    func delete(_ key: String) throws { try secrets.delete(key) }
    func deleteAll() throws { try secrets.deleteAll() }
    func reveal(_ key: String, reason: String) async throws -> String? { try await secrets.reveal(key, reason: reason) }
}
