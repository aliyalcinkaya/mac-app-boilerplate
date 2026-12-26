import Foundation
import Observation

/// Light, dark or as macOS.
public enum ThemeChoice: String, Codable, Sendable, CaseIterable { case system, light, dark }
/// The app's accent color.
public enum AccentChoice: String, Codable, Sendable, CaseIterable { case system, blue, purple, pink, red, orange, yellow, green, graphite }

/// A key press. `key` is a character ("k", ",") or a name: space, return, delete, escape, tab, up, down, left, right.
public struct KeyShortcut: Codable, Sendable, Hashable {
    public var key: String
    public var command, option, control, shift: Bool
    public init(_ key: String, command: Bool = true, option: Bool = false, control: Bool = false, shift: Bool = false) {
        self.key = key.lowercased(); self.command = command; self.option = option; self.control = control; self.shift = shift
    }
    /// In Apple's order: ⌃⌥⇧⌘K.
    public var display: String {
        let names = ["space": "Space", "return": "↩", "delete": "⌫", "escape": "⎋", "tab": "⇥", "up": "↑", "down": "↓", "left": "←", "right": "→"]
        return (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") + (names[key] ?? key.uppercased())
    }
}

/// Setting keys that more than one module uses.
public enum SettingKey {
    public static let mcpAccess = "mcp.access"
    public static let sidebarTransparency = "sidebar.transparency"
    public static let usageStatistics = "telemetry.usage"
    public static let crashReports = "telemetry.crashes"
    /// The updater keeps this one.
    public static let checksForUpdates = "updates.check-automatically"
    /// All of them, for diagnostics.
    public static let all = ["theme", "accent", "sidebar.compact", "sidebar.width", sidebarTransparency, "chat.visible", "menubar.icon", "agent.runtime", "agent.models", "assistant.on",
                             mcpAccess, usageStatistics, crashReports, checksForUpdates, "shortcuts", "first-run.done", "tips.dismissed", "steps.finished", "version.last-seen"]
}

/// Every shell setting, saved as it changes. Views bind to it directly.
@MainActor @Observable public final class ShellSettings {
    public static let sidebarWidths: ClosedRange<Double> = 160...400
    public static let defaultSidebarWidth = 190.0

    public var theme: ThemeChoice { didSet { save(theme, "theme") } }
    public var accent: AccentChoice { didSet { save(accent, "accent") } }
    public var sidebarCompact: Bool { didSet { save(sidebarCompact, "sidebar.compact") } }
    public var sidebarWidth: Double { didSet { save(sidebarWidth, "sidebar.width") } }
    /// How much of what is behind the window shows through the sidebar and the toolbar: 0 is solid, 1 is clear.
    public var sidebarTransparency: Double { didSet { save(sidebarTransparency, SettingKey.sidebarTransparency) } }
    public var chatVisible: Bool { didSet { save(chatVisible, "chat.visible") } }
    public var menuBarIcon: Bool { didSet { save(menuBarIcon, "menubar.icon") } }
    public var agentRuntime: String { didSet { save(agentRuntime, "agent.runtime") } }
    /// The model chosen for an agent, by the agent's id. An agent without one picks its own.
    public var agentModels: [String: String] { didSet { save(agentModels, "agent.models") } }
    /// Whether the text assistant names chats and summarizes notes.
    public var assistantOn: Bool { didSet { save(assistantOn, "assistant.on") } }
    public var mcpAccess: MCPAccess { didSet { save(mcpAccess, SettingKey.mcpAccess) } }
    public var usageStatistics: Bool { didSet { save(usageStatistics, SettingKey.usageStatistics) } }
    public var crashReports: Bool { didSet { save(crashReports, SettingKey.crashReports) } }
    /// Command id to the person's own shortcut. A stored nil means "no shortcut".
    public var shortcuts: [String: KeyShortcut?] { didSet { save(shortcuts, "shortcuts") } }
    public var firstRunDone: Bool { didSet { save(firstRunDone, "first-run.done") } }
    public var dismissedTips: Set<String> { didSet { save(dismissedTips, "tips.dismissed") } }
    public var finishedSteps: Set<String> { didSet { save(finishedSteps, "steps.finished") } }
    public var lastSeenVersion: String? { didSet { save(lastSeenVersion, "version.last-seen") } }
    /// Set when a save failed; the UI shows it once.
    public private(set) var saveError: String?

    @ObservationIgnored private let store: any KeyValueStore
    @ObservationIgnored private let defaultTransparency: Double

    /// `sidebarTransparency` counts until the person chooses one.
    public init(store: any KeyValueStore, sidebarTransparency defaultTransparency: Double = 1) {
        self.store = store; self.defaultTransparency = defaultTransparency
        func read<T: Decodable>(_ key: String, _ fallback: T) -> T { ((try? store.value(T.self, forKey: key)) ?? nil) ?? fallback }
        theme = read("theme", .system); accent = read("accent", .system)
        sidebarCompact = read("sidebar.compact", false); sidebarWidth = read("sidebar.width", Self.defaultSidebarWidth)
        sidebarTransparency = min(1, max(0, read(SettingKey.sidebarTransparency, defaultTransparency)))
        chatVisible = read("chat.visible", true); menuBarIcon = read("menubar.icon", false)
        agentRuntime = read("agent.runtime", "claude"); agentModels = read("agent.models", [:]); assistantOn = read("assistant.on", true); mcpAccess = read(SettingKey.mcpAccess, .always)
        usageStatistics = read(SettingKey.usageStatistics, true); crashReports = read(SettingKey.crashReports, true)
        shortcuts = read("shortcuts", [:]); firstRunDone = read("first-run.done", false)
        dismissedTips = read("tips.dismissed", []); finishedSteps = read("steps.finished", [])
        lastSeenVersion = read("version.last-seen", nil)
    }

    /// Takes over what the store holds now, after a restore or a delete; defaults when it is empty.
    public func reload() {
        let now = ShellSettings(store: store, sidebarTransparency: defaultTransparency)
        theme = now.theme; accent = now.accent
        sidebarCompact = now.sidebarCompact; sidebarWidth = now.sidebarWidth; sidebarTransparency = now.sidebarTransparency
        chatVisible = now.chatVisible; menuBarIcon = now.menuBarIcon
        agentRuntime = now.agentRuntime; agentModels = now.agentModels; assistantOn = now.assistantOn; mcpAccess = now.mcpAccess
        usageStatistics = now.usageStatistics; crashReports = now.crashReports
        shortcuts = now.shortcuts; dismissedTips = now.dismissedTips; finishedSteps = now.finishedSteps
        lastSeenVersion = now.lastSeenVersion; firstRunDone = now.firstRunDone
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        do { try store.setValue(value, forKey: key); saveError = nil }
        catch { saveError = error.localizedDescription }
    }
}
