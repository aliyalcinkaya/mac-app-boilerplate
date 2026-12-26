import Foundation
import ShellCore

/// Adds the app to Claude Code for every project of this person, with Claude Code's own command.
public struct ClaudeCodeSetup: MCPClientSetup {
    public let id = "claude"
    public let name = "Claude Code"
    private let client: CommandLineClient

    public init(server: MCPServerInfo, shell: ShellEnvironment = .user) {
        client = CommandLineClient(name: name, tool: "claude", server: server, shell: shell)
    }

    public func isInstalled() async -> Bool { await client.isInstalled() }

    public func isConnected() async -> Bool {
        guard let answer = try? await client.run(["mcp", "get", client.server.name]), answer.status == 0 else { return false }
        // An entry that starts another copy of the app does not count.
        return answer.text.split(separator: "\n").contains { $0.trimmingCharacters(in: .whitespaces) == "Command: \(client.server.command)" }
    }

    public func connect() async throws {
        // Claude Code refuses to replace an entry, such as one left by an older copy of the app.
        _ = try await client.run(["mcp", "remove", "--scope", "user", client.server.name])
        let variables = MCPServerInfo.environment().sorted { $0.key < $1.key }.flatMap { ["-e", "\($0.key)=\($0.value)"] }
        try await client.change(["mcp", "add", "--scope", "user", client.server.name] + variables + ["--", client.server.command] + client.server.arguments)
    }

    public func disconnect() async throws {
        try await client.change(["mcp", "remove", "--scope", "user", client.server.name])
    }
}

/// Adds the app to Codex, with Codex's own command.
public struct CodexSetup: MCPClientSetup {
    public let id = "codex"
    public let name = "Codex"
    private let client: CommandLineClient

    public init(server: MCPServerInfo, shell: ShellEnvironment = .user) {
        client = CommandLineClient(name: name, tool: "codex", server: server, shell: shell)
    }

    public func isInstalled() async -> Bool { await client.isInstalled() }

    public func isConnected() async -> Bool {
        guard let answer = try? await client.run(["mcp", "get", "--json", client.server.name]), answer.status == 0,
              let entry = try? JSONValue(parsing: answer.text) else { return false }
        return entry["transport"]?["command"]?.stringValue == client.server.command && entry["enabled"]?.boolValue != false
    }

    public func connect() async throws {
        let variables = MCPServerInfo.environment().sorted { $0.key < $1.key }.flatMap { ["--env", "\($0.key)=\($0.value)"] }
        try await client.change(["mcp", "add", client.server.name] + variables + ["--", client.server.command] + client.server.arguments)
    }

    public func disconnect() async throws { try await client.change(["mcp", "remove", client.server.name]) }
}

private struct CommandLineClient: Sendable {
    var name: String
    var tool: String
    var server: MCPServerInfo
    var shell: ShellEnvironment

    func isInstalled() async -> Bool { await shell.find(tool) != nil }

    func run(_ arguments: [String]) async throws -> ChildProcess.Output {
        guard let executable = await shell.find(tool) else {
            throw ShellError(.unavailable, String(localized: "\(name) is not installed on this Mac."))
        }
        return try await ChildProcess.output(of: executable, arguments, environment: await shell.variables())
    }

    func change(_ arguments: [String]) async throws {
        let answer = try await run(arguments)
        guard answer.status != 0 else { return }
        let said = (answer.errors.isEmpty ? answer.text : answer.errors).trimmingCharacters(in: .whitespacesAndNewlines)
        throw ShellError(.failed, String(localized: "\(name) did not make the change."), recovery: said.isEmpty ? nil : said)
    }
}

/// Adds the app to Claude Desktop, which has no command for it: this edits its settings file and keeps a copy of the
/// one before. Claude Desktop reads the file when it opens.
public struct ClaudeDesktopSetup: MCPClientSetup {
    public let id = "claude-desktop"
    public let name = "Claude Desktop"
    private let server: MCPServerInfo
    private let file: URL

    public init(server: MCPServerInfo, folder: URL = .applicationSupportDirectory.appending(path: "Claude", directoryHint: .isDirectory)) {
        self.server = server
        // Through a link to the real file, or saving would replace the link.
        file = folder.appending(path: "claude_desktop_config.json").resolvingSymlinksInPath()
    }

    /// Claude Desktop makes its folder the first time it opens.
    public func isInstalled() async -> Bool { FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path) }

    public func isConnected() async -> Bool {
        let servers = (try? read())?["mcpServers"] as? [String: Any]
        return (servers?[server.name] as? [String: Any])?["command"] as? String == server.command
    }

    public func connect() async throws {
        let entry = JSONValue.object(server.json(environment: MCPServerInfo.environment())).canonicalText
        let value = try JSONSerialization.jsonObject(with: Data(entry.utf8))
        try edit { $0[server.name] = value }
    }

    public func disconnect() async throws { try edit { $0[server.name] = nil } }

    private func read() throws -> [String: Any] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        let data = try Data(contentsOf: file)
        if data.allSatisfy({ [9, 10, 13, 32].contains($0) }) { return [:] }
        guard let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              config["mcpServers"] == nil || config["mcpServers"] is [String: Any] else {
            throw ShellError(.invalid, String(localized: "Claude Desktop’s settings file is not valid, so nothing was changed."),
                             recovery: String(localized: "Fix or remove \(file.path), then try again."))
        }
        return config
    }

    private func edit(_ change: (inout [String: Any]) -> Void) throws {
        var config = try read()
        var servers = config["mcpServers"] as? [String: Any] ?? [:]
        change(&servers)
        config["mcpServers"] = servers
        let files = FileManager.default
        let data = try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        // The file can hold other servers' keys, so it keeps its permissions.
        let permissions = try? files.attributesOfItem(atPath: file.path)[.posixPermissions]
        if files.fileExists(atPath: file.path) {
            let backup = file.appendingPathExtension("backup")
            try? files.removeItem(at: backup)
            try files.copyItem(at: file, to: backup)
        }
        try data.write(to: file, options: .atomic)
        try files.setAttributes([.posixPermissions: permissions ?? 0o600], ofItemAtPath: file.path)
    }
}
