import Foundation
import ShellCore
import Testing
@testable import ShellAgent

struct MCPClientTests {
    @Test func claudeCodeReplacesAnOldEntry() async throws {
        let tool = try FakeTool("claude", """
            case "$2" in
            remove) rm "$FAKE/entry" 2>/dev/null;;
            add) [ -e "$FAKE/entry" ] && { echo "already exists" >&2; exit 1; }; cp "$FAKE/args$n" "$FAKE/entry";;
            get) [ -e "$FAKE/entry" ] || exit 1; printf 'starter:\\n  Command: %s\\n' "$(sed -n '/^--$/{n;p;}' "$FAKE/entry")";;
            esac
            """)
        try tool.write("entry", "--\n/old/copy/helper\n")
        let setup = ClaudeCodeSetup(server: testServer, shell: tool.shell)
        #expect(await setup.isInstalled())
        #expect(await setup.isConnected() == false, "another copy of the app does not count")
        try await setup.connect()
        #expect(await setup.isConnected())
        #expect(tool.arguments(3) == ["mcp", "add", "--scope", "user", "starter", "--", testServer.command, "--mcp"])
        try await setup.disconnect()
        #expect(await setup.isConnected() == false)
        await #expect(throws: ShellError.self) { try await setup.disconnect() }
    }

    @Test func codexUsesItsOwnCommands() async throws {
        let tool = try FakeTool("codex", """
            case "$2" in
            get) echo '{"name":"starter","enabled":true,"transport":{"type":"stdio","command":"/Applications/Star ter.app/helper","args":["--mcp"]}}';;
            remove) echo 'no such server' >&2; exit 1;;
            esac
            """)
        let setup = CodexSetup(server: testServer, shell: tool.shell)
        try await setup.connect()
        #expect(tool.arguments() == ["mcp", "add", "starter", "--", testServer.command, "--mcp"])
        #expect(await setup.isConnected())
        let error = await #expect(throws: ShellError.self) { try await setup.disconnect() }
        #expect(error?.recovery == "no such server")
    }

    @Test func claudeDesktopKeepsEverythingElse() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let setup = ClaudeDesktopSetup(server: testServer, folder: folder)
        #expect(await setup.isInstalled() == false)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "claude_desktop_config.json"), backup = folder.appending(path: "claude_desktop_config.json.backup")
        let before = #"{"preferences":{"big":12345678901234567,"on":true},"mcpServers":{"other":{"command":"/x","env":{"K":"V"}}}}"#
        try before.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)

        try await setup.connect()
        #expect(await setup.isConnected())
        let after = try String(contentsOf: file, encoding: .utf8)
        let json = try JSONValue(parsing: after)
        #expect(json["mcpServers"]?["other"]?["env"]?["K"]?.stringValue == "V" && after.contains("12345678901234567") && json["preferences"]?["on"]?.boolValue == true)
        #expect(try String(contentsOf: backup, encoding: .utf8) == before)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        try await setup.disconnect()
        #expect(try JSONValue(parsing: String(contentsOf: file, encoding: .utf8)) == JSONValue(parsing: before))

        try "{ broken".write(to: file, atomically: true, encoding: .utf8)
        await #expect(throws: ShellError.self) { try await setup.connect() }
        #expect(try String(contentsOf: file, encoding: .utf8) == "{ broken", "a file it cannot read is left alone")
    }
}
