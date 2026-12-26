# Removing a module

Most modules need no removal. When its value in `App.env` is empty, a feature is off and has no effect. Remove a module when you want its code and its package out of the app.

## The steps

1. In `Apps/Starter/StarterApp.swift`, remove the import, the place where it is made, and its argument to `ShellServices`. Everything that may be left out has a default there.
2. In `Package.swift`, remove its `.target` line, its name in `serviceNames`, and its package when nothing else uses it.
3. Delete its folders in `Sources` and `Tests`.
4. Delete `.build/artifacts` when you removed Sparkle, so that `scripts/build-app` does not copy the old one.
5. Run `scripts/strings`, which takes the module's texts out of the catalog, then `scripts/check`.

The compiler finds the code you missed.

## What each one needs

| Module | Also take out | What happens |
|---|---|---|
| `ShellLicence` | The `updatesUntil:` argument of `SparkleUpdater`, `scripts/licence` and `scripts/licence.swift` | No License section and no trial |
| `ShellTelemetry` | The `telemetry` property and `telemetry.start()` | Nothing is ever collected |
| `ShellEngine` | The `engine` property, `engine?.start()`, and in `Configuration.swift` the `engine` parameter, the two lines about `stopped` in `beforeQuitting` (keep `NotesEditorModel.flushAll()`, which saves what was just typed), the engine section in `settings` and `EngineSettings` | |
| `ShellUpdates` | The `updater` property, `updater.start(...)`, and the Sparkle package | Settings, Updates says that this copy does not update itself |
| `ShellAppleIntelligence` | `OnDeviceRuntime` in `runtimes`, the `textAssistant:` argument, and in `Apps/Starter/Intents.swift` `SummarizeNoteIntent` with its entry in `StarterShortcuts` and its test | No Apple Intelligence in the chat, no written titles and no summary button |
| `ShellSpeech` | The `dictation:` argument, the microphone `PermissionNeed`, `com.apple.security.device.audio-input` in both files in `Resources`, and `NSMicrophoneUsageDescription` and the line that removes the entitlement from the helper in `scripts/build-app` | No microphone button |

## The others

| Module | What to know |
|---|---|
| `ShellWeb` | `ShellEditor` is built on it. |
| `ShellAgent` | Pass empty lists for `runtimes` and `mcpClients`, and remove the `chat` page. The chat pane, its button and Toggle Chat go by themselves. |
| `ShellIntegrations` | `Apps/StarterCore` uses it too: its tools and `AppCore.swift` need changes as well. |
| `ShellData` | `Apps/StarterCore` and `Library.swift` use it, and `ShellIntegrations` needs its `Warehouse`, so that one goes too. DuckDB adds 65 MB to the app until you also take out the `CDuckDB` target in `Package.swift`, `scripts/setup`, and the lines about DuckDB in `scripts/build-app`, `scripts/swiftw`, `scripts/check` and `.github/workflows/check.yml`. |
| `ShellMCP` | It is the helper that connects the app's tools to Claude Code, Codex and other AI tools. Without it the chat has only the API key and Apple Intelligence. Also take out `serve()` in `AppCore.swift`, the `StarterMCP` target, the `starter-mcp` product and the `swift-sdk` package in `Package.swift`, and the folder `Apps/StarterMCP`. Set `HELPER_PRODUCT=""` in `App.env`. |
| `ShellStore`, `ShellSecrets`, `ShellSystem` | The interface needs these protocols. Replace them with your own types instead of removing them. |
| `ShellSidebar`, `ShellChatUI`, `ShellCharts`, `ShellEditor`, `ShellWeb` | `ShellUI` is built on them, and the editor on `ShellWeb`. |

## Only a page

To leave out only a page, remove it from `pages` in `Configuration.swift`. In the same file, take out its commands, its first steps and its rows in `menuBarRows`. For the notes page take out `capture` too, or quick capture saves notes that no page can open.

In `Apps/Starter/Intents.swift`, remove its case in `PageChoice` and the actions about its records. When there are more apps in `Apps/Definitions`, such as the example `Jotter.env`, take the page out of their `PAGES` too.
