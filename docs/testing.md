# Testing

## While you work

```
scripts/typecheck ShellUI                    # one module in seconds, without a build
scripts/swiftw build --target ShellStore     # for the modules that need a package
scripts/swiftw test --filter ShellCoreTests  # the tests of one module
```

`scripts/typecheck` works for every module except `ShellStore`, `ShellMCP` and `ShellUpdates`. For your own code in `Apps`, use `scripts/swiftw build --product Starter`.

## Before a pull request

```
scripts/check
```

It looks for private data, checks the scripts, types and texts, runs all tests, and builds and verifies the app. It leaves a log of each step in `build/check`. The check of the scripts needs `shellcheck` and is skipped without it. The web pages are always compared with their sources; their own tests need `bun` and are skipped without it.

## Tests

Each module has a folder in `Tests`, with Swift Testing. `ShellTesting` has an in-memory version of every service, so tests of the interface need no files, network or Keychain:

```swift
import ShellCore
import ShellTesting
import Testing

@Test func aChangeWaitsForApproval() async throws {
    let tool = AgentTool(name: "add_note", description: "Adds a note.", inputSchema: ["type": "object"], changesData: true) { _, _ in "done" }
    let runner = ToolRunner(tools: [tool], store: InMemoryStore())
    let outcome = try await runner.call("add_note", arguments: [:], caller: ToolCaller(name: "Test"))
    guard case .needsApproval(let approval) = outcome else { Issue.record("It ran without approval"); return }
    #expect(approval.requestedBy == "Test")
}
```

No test signs in anywhere, asks a model over the network or writes to the settings of Claude Code, Codex or Claude Desktop. Keep it that way. The tests of Apple's model on the Mac need Apple Intelligence, and one uses Apple's dictation. They are skipped where these are missing.

## Pictures

`ShellUITests` can compare parts of the interface with pictures in `Tests/ShellUITests/Snapshots`. It does so only when you ask, because two Macs can draw a little differently, even with the same macOS. Record the pictures once on your Mac, and compare from then on:

```
SHELL_RECORD_SNAPSHOTS=1 scripts/swiftw test --filter ShellUITests    # makes the pictures
SHELL_COMPARE_SNAPSHOTS=1 scripts/swiftw test --filter ShellUITests   # compares with them
```

To have `scripts/check` compare them each time on this Mac, make an empty file `scripts/local/compare-pictures`. Git ignores that folder. After a change that you meant to make, record them again and look at each one before you commit.

## See it in the app

`scripts/build-app preview` has sample records and its own data. `scripts/build-app gallery` shows every part on its own.

A coding agent, or a script, can drive a debug or preview build:

```
export SHELL_DATA_DIR=/tmp/try SHELL_AGENT_CHANNEL=1
"build/Starter Preview.app/Contents/MacOS/Starter Preview" &
scripts/agent state
scripts/agent commands
scripts/agent open starter-preview://projects
scripts/agent screenshot projects.png
kill %1
```

Pictures show only the app's own windows and need no permission. `scripts/screenshots` takes the pictures of the README again, in light and dark. Most commands do nothing until the first-run screen is finished.

## Known limits

The tests use stand-ins for outside services and for parts of macOS. They do not cover what follows. Check the parts that your app needs before you give it to people.

- **Releases:** signing with a Developer ID, notarising, publishing, and an installed app that updates itself
- **Services:** browser sign-in, GitHub and Notion with a real account, and a file link to a real file
- **AI:** replies from a real model in the chat, also about files, and the MCP helper used from Claude Code, Codex and Claude Desktop, or from another MCP tool such as Antigravity
- **Your servers:** usage statistics, crash reports and feedback
- **macOS features, by hand:** Shortcuts, Siri and Spotlight, notification banners, the Touch ID prompt, Writing Tools, dictation into a real microphone, and VoiceOver
- **Keychain:** the data protection Keychain in a signed app
- **App Sandbox:** opening and using a build with `SANDBOX="yes"`
- **macOS 26:** the app is built for macOS 26 and later, but was run on macOS 27. Try it on macOS 26 too.
- **Removing modules:** all modules other than `ShellLicence`, `ShellTelemetry`, `ShellEngine` and `ShellUpdates`
