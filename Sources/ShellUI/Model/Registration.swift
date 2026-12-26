import AppKit
import ShellCore
import SwiftUI

/// A page the app registers. The sidebar, palette, deep links and menus all come from this list.
public struct ShellPage: Identifiable {
    public var id: String
    public var title: LocalizedStringResource
    public var symbol: String
    /// Hidden pages still open by link, palette or command.
    public var inSidebar: Bool
    /// A count beside the title; nil or 0 shows none.
    public var count: @MainActor (AppModel) -> Int?
    public var content: @MainActor (Route) -> AnyView

    public init(_ id: String, title: LocalizedStringResource, symbol: String, inSidebar: Bool = true,
                count: @escaping @MainActor (AppModel) -> Int? = { _ in nil },
                @ViewBuilder content: @escaping @MainActor (Route) -> some View) {
        self.id = id; self.title = title; self.symbol = symbol; self.inSidebar = inSidebar; self.count = count
        self.content = { AnyView(content($0)) }
    }
}

/// The menu a command appears in.
public enum ShellMenu: String, CaseIterable { case app, file, edit, view, window, help }

/// One command: a menu item, a palette row and a rebindable shortcut.
public struct ShellCommand: Identifiable {
    public var id: String
    public var title: LocalizedStringResource
    public var symbol: String
    /// Nil keeps it out of the menu bar; the palette still finds it.
    public var menu: ShellMenu?
    public var shortcut: KeyShortcut?
    /// Works from any app, through the global hotkey service.
    public var isGlobal: Bool
    public var isEnabled: @MainActor (AppModel, WindowModel?) -> Bool
    public var isOn: (@MainActor (AppModel, WindowModel?) -> Bool)?
    public var run: @MainActor (AppModel, WindowModel?) -> Void

    public init(_ id: String, title: LocalizedStringResource, symbol: String, menu: ShellMenu?, shortcut: KeyShortcut? = nil,
                isGlobal: Bool = false, isEnabled: @escaping @MainActor (AppModel, WindowModel?) -> Bool = { _, _ in true },
                isOn: (@MainActor (AppModel, WindowModel?) -> Bool)? = nil,
                run: @escaping @MainActor (AppModel, WindowModel?) -> Void) {
        self.id = id; self.title = title; self.symbol = symbol; self.menu = menu; self.shortcut = shortcut
        self.isGlobal = isGlobal; self.isEnabled = isEnabled; self.isOn = isOn; self.run = run
    }
}

/// A section on the Settings page. The shell adds its own; an app adds more.
public struct SettingsSection: Identifiable {
    public var id: String
    public var title: LocalizedStringResource
    public var symbol: String
    public var content: @MainActor () -> AnyView
    public init(_ id: String, title: LocalizedStringResource, symbol: String, @ViewBuilder content: @escaping @MainActor () -> some View) {
        self.id = id; self.title = title; self.symbol = symbol; self.content = { AnyView(content()) }
    }
}

/// A setup task on Home. It ticks itself when `isDone` says so, or when the person marks it.
public struct FirstStep: Identifiable {
    public var id: String
    public var title: LocalizedStringResource
    public var detail: LocalizedStringResource
    public var isDone: @MainActor (AppModel) -> Bool
    public var action: @MainActor (AppModel, WindowModel) -> Void
    public init(_ id: String, title: LocalizedStringResource, detail: LocalizedStringResource,
                isDone: @escaping @MainActor (AppModel) -> Bool, action: @escaping @MainActor (AppModel, WindowModel) -> Void) {
        self.id = id; self.title = title; self.detail = detail; self.isDone = isDone; self.action = action
    }
}

/// Everything the UI talks to. The app builds it once from the modules it links; a nil module hides its UI.
public struct ShellServices {
    public var store: any RecordStore
    public var vault: any DataVault
    public var secrets: any SecretStore
    public var warehouse: (any Warehouse)?
    public var connections: (any ConnectionManaging)?
    public var tools: ToolRunner
    public var runtimes: [any AgentRuntime]
    /// Names chats and summarizes notes.
    public var textAssistant: (any TextAssistant)?
    /// Speech to text, behind the microphone button in the chat.
    public var dictation: (any Dictation)?
    public var mcpClients: [any MCPClientSetup]
    public var mcpServer: MCPServerInfo?
    public var updates: (any UpdateControlling)?
    public var licence: (any LicenceManaging)?
    public var telemetry: (any TelemetrySending)?
    public var permissions: any PermissionManaging
    public var loginItem: any LoginItemControlling
    public var hotkeys: any HotkeyRegistering
    public var notifications: any NotificationDelivering
    public var spotlight: (any SpotlightIndexing)?
    public var diagnostics: any DiagnosticsCollecting
    public var feedback: any FeedbackSending
    public var mover: (any ApplicationMoving)?
    public var network: any ConnectionMonitoring

    public init(store: any RecordStore, vault: any DataVault, secrets: any SecretStore, warehouse: (any Warehouse)? = nil,
                connections: (any ConnectionManaging)? = nil, tools: ToolRunner, runtimes: [any AgentRuntime] = [],
                textAssistant: (any TextAssistant)? = nil, dictation: (any Dictation)? = nil,
                mcpClients: [any MCPClientSetup] = [], mcpServer: MCPServerInfo? = nil, updates: (any UpdateControlling)? = nil,
                licence: (any LicenceManaging)? = nil, telemetry: (any TelemetrySending)? = nil, permissions: any PermissionManaging,
                loginItem: any LoginItemControlling, hotkeys: any HotkeyRegistering, notifications: any NotificationDelivering,
                spotlight: (any SpotlightIndexing)? = nil, diagnostics: any DiagnosticsCollecting, feedback: any FeedbackSending,
                mover: (any ApplicationMoving)? = nil, network: any ConnectionMonitoring) {
        self.store = store; self.vault = vault; self.secrets = secrets; self.warehouse = warehouse; self.connections = connections
        self.tools = tools; self.runtimes = runtimes; self.textAssistant = textAssistant; self.dictation = dictation; self.mcpClients = mcpClients; self.mcpServer = mcpServer; self.updates = updates
        self.licence = licence; self.telemetry = telemetry; self.permissions = permissions; self.loginItem = loginItem
        self.hotkeys = hotkeys; self.notifications = notifications; self.spotlight = spotlight; self.diagnostics = diagnostics
        self.feedback = feedback; self.mover = mover; self.network = network
    }
}

/// What the app supplies: its pages and extras.
public struct ShellConfiguration {
    public var pages: [ShellPage]
    public var commands: [ShellCommand]
    public var settings: [SettingsSection]
    public var firstSteps: [FirstStep]
    /// Records for global search and Spotlight.
    public var search: @Sendable (_ query: String) async -> [SearchResult]
    /// Text caught by quick capture, from any app. Return false when it could not be saved: the box then stays open with the text.
    public var capture: (@MainActor (AppModel, String) -> Bool)?
    /// Runs a queued job the MCP helper asked for. Returns false when it does not know the request.
    public var runQueued: @MainActor (AppModel, Job) -> Bool
    /// What the menu bar icon shows of the app itself. Without rows a click shows a plain menu.
    public var menuBarRows: @MainActor (AppModel) -> [MenuBarRow]
    public var agentPrompt: String
    /// Shown in an empty chat; a click sends one.
    public var chatSuggestions: [LocalizedStringResource]
    /// One line on what the app does, for the first-run screen.
    public var welcome: LocalizedStringResource?
    /// Markdown shown once after an update, newest first.
    public var whatsNew: String
    /// How much shows through the sidebar and the toolbar until the person moves the slider in Settings: 0 is solid, 1 is clear.
    public var sidebarTransparency: Double
    /// The app's own cleanup, such as stopping an engine. Quitting waits for it, at most four seconds for everything together.
    public var beforeQuitting: @MainActor () async -> Void
    public init(pages: [ShellPage], commands: [ShellCommand] = [], settings: [SettingsSection] = [], firstSteps: [FirstStep] = [],
                search: @escaping @Sendable (String) async -> [SearchResult] = { _ in [] },
                capture: (@MainActor (AppModel, String) -> Bool)? = nil,
                runQueued: @escaping @MainActor (AppModel, Job) -> Bool = { _, _ in false },
                menuBarRows: @escaping @MainActor (AppModel) -> [MenuBarRow] = { _ in [] }, agentPrompt: String = "",
                chatSuggestions: [LocalizedStringResource] = [], welcome: LocalizedStringResource? = nil, whatsNew: String = "", sidebarTransparency: Double = 1,
                beforeQuitting: @escaping @MainActor () async -> Void = {}) {
        self.pages = pages; self.commands = commands; self.settings = settings; self.firstSteps = firstSteps
        self.search = search; self.capture = capture; self.runQueued = runQueued; self.menuBarRows = menuBarRows; self.agentPrompt = agentPrompt
        self.chatSuggestions = chatSuggestions; self.welcome = welcome; self.whatsNew = whatsNew; self.sidebarTransparency = sidebarTransparency
        self.beforeQuitting = beforeQuitting
    }
}
