# Architecture

An app is one Swift package with a shared contract, `ShellCore`, and modules around it.

```mermaid
flowchart TD
    subgraph app [Your app]
        App["Starter<br>pages, commands, wiring"]
        MCP["StarterMCP<br>the helper program"]
        Core["StarterCore<br>records, tools"]
    end
    subgraph services [Service modules]
        S["ShellStore, ShellSecrets, ShellData, ShellIntegrations,<br>ShellAgent, ShellAppleIntelligence, ShellSpeech,<br>ShellMCP, ShellUpdates, ShellLicence,<br>ShellTelemetry, ShellSystem, ShellEngine"]
    end
    UI["ShellUI<br>window, palette, chat, settings"]
    Parts["ShellSidebar, ShellChatUI,<br>ShellCharts, ShellEditor,<br>ShellWeb"]
    SC["ShellCore<br>types and protocols"]
    App --> UI
    App --> Core
    MCP --> Core
    App --> S
    Core --> S
    UI --> Parts
    UI --> SC
    S --> SC
```

## Three rules

1. **Service modules do not know each other.** Each one implements protocols from `ShellCore`. That is why you can leave one out.
2. **The interface only knows protocols.** `ShellUI` never imports a service module. It gets a `ShellServices` value. Where a service is `nil`, its part of the interface is not shown or says that it is off.
3. **The app does the wiring.** `Apps/Starter/StarterApp.swift` makes every service and hands them over. It is the only place that knows them all.

## Where things are

| Folder | What is in it |
|---|---|
| `Apps/Starter` | The app: `Configuration.swift` lists its pages and commands, `StarterApp.swift` puts it together, `Pages` has the pages |
| `Apps/StarterCore` | What the app and the helper share: records, migrations, tools, sample records |
| `Apps/StarterMCP` | The helper program that other AI tools start |
| `Apps/Gallery` | Every part of the interface with sample data |
| `Sources` | The modules |
| `web` | The source of the text editor, which is a web page. Its built files are in `Sources/ShellEditor/Resources`. |
| `Tests` | Tests, one folder per module |
| `Apps/Definitions` | [More apps](several-apps.md) from the same code |
| `App.env` | The app's name, addresses and keys. No secrets. |
| `scripts` | Setup, build, check and release |

## Two programs, one set of files

The helper sits inside the app bundle. Claude Code, Codex or Claude Desktop starts it. It opens the same SQLite and DuckDB files as the app, so it works while the app is closed.

- `RecordStore.changes` reports writes by the other program too, so pages stay up to date.
- The helper never reads secrets. When it needs one, as for a sync, it saves a queued job and the app runs it.
- A lock file, `app.lock`, tells the helper whether the app is open. `main.swift` takes it before the store opens and hands it to `ShellAppDelegate(model, presence:)`. The helper never takes it.

## The notes editor

The editor for notes is a web page in the app. `NotesEditorModel` in `ShellEditor` talks to it with the messages in [web/editor/README.md](../web/editor/README.md). The page has no network and reads nothing but its own files and those in the `files` folder. It never writes: it reports each change, and the app saves it.

A note has two forms. `text` is Markdown, which search, export and AI tools read. `document` is the editor's own form, with what Markdown cannot say, such as the width of a column. A chart is a table with a line such as `<!-- chart: bar -->` above it, which other apps leave out. When a tool changes only the Markdown, the Markdown counts.

## Threads

Interface modules run on the main actor by default. Service modules do not, and their types are `Sendable`. The package uses Swift 6 language mode, so the compiler reports data races as errors.

## A program of your own

If part of your app is in another language, such as Rust, build it yourself and set `ENGINE_BINARY` in `App.env` to its path. `scripts/build-app` puts it in the app as it is, so remove its debug symbols yourself, and `ShellEngine` starts it, checks on it and restarts it when it stops. What the program has to do is in the comment above `EngineClient` in `Sources/ShellEngine/EngineClient.swift`. Without `ENGINE_BINARY`, nothing is started.
