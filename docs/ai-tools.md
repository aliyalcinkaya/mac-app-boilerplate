# AI tools and approvals

The app has one list of tools. The chat in the app and AI tools outside it use the same list, with the same rule: **reading is free, and every change waits for the person.**

## How a change is approved

1. An AI tool calls a tool that changes something, such as `save_project`.
2. The app shows a card with one sentence that says what will happen, and Approve and Reject.
3. Approve lets exactly that request run, once. With other arguments it needs a new approval.

A notification offers Approve only when it can show the whole sentence. Otherwise it offers only Reject.

A request can be approved for 60 minutes. Outside tools wait 45 seconds for the answer. After that they get a `decision_id` and call again with it once the person has decided. If the app is closed, the request waits until it opens, for the same 60 minutes.

`ToolRunner` in `Sources/ShellCore/Services.swift` holds this rule and is the only way a tool runs.

The card also names who asked. For outside tools that name is what they say about themselves, so read the sentence, not the name.

## Add a tool

Tools are in `Apps/StarterCore/StarterTools.swift`. Add one to `recordTools`:

```swift
AgentTool(name: "finish_project", description: "Marks one project as done.", inputSchema: schema(["id": id], required: ["id"]), changesData: true,
          summary: { String(localized: "Mark the project “\(name($0["id"]?.stringValue ?? "", Project.self, records))” as done") }) { arguments, _ in
    guard let project = try records.change(arguments["id"]?.stringValue ?? "", Project.self, { $0.status = .done }) else { throw missing(Project.self) }
    return .object(summary(project))
},
```

- **`changesData`** must be `true` for anything that writes, sends or deletes. This is the only thing that makes it wait for approval, so review it with care.
- **`writesToService`** is for a tool that writes to a connected service. It always waits for approval too, and Integrations then offers “Read and write”. The tool gets its connection with `ConnectionManager.connectionForAgent(id, toWrite: true, in: store)` each time it runs, which refuses one that is not set to that.
- **`summary`** is the sentence on the card. Name the thing that changes, not its id. A person decides on this sentence alone. Without one, the card shows the description and the arguments as JSON, and a notification offers no Approve.
- **`description`** is for the model. Say what the tool does and its limits.
- The name is a verb and an object. Do not change it later.
- Add the name to `toolsThatChangeDataNeedApproval` in `Tests/StarterCoreTests/StarterCoreTests.swift`. Put it at the same place as in the list of tools, and raise the count on the line below. That test lists every tool that changes something, so that a new one is always looked at.
- The last word of the name says which page the tool belongs to. For a new word, add a line to `page(of:)` in `StarterTools.swift`.
- Throw `ShellError` with a sentence that tells the model what to do instead.
- Change a record with `records.change`. It reads and saves in one step, so that something the person typed meanwhile is not lost.
- Tools run in the helper too, where there is no interface and no Keychain. For work that needs a secret, save a queued `Job` as `sync_connection` does, and let `runQueued` in `Configuration.swift` do it.

A tool that replaces a text the person wrote, such as `save_note`, takes the `version` that `get_note` gave, and refuses when the text has changed since. The previous text stays in the record, and the page offers to bring it back.

## The tools for data

`list_tables` shows the tables that AI tools may see, with their columns. `query_data` runs one SELECT over them. PIVOT needs a fixed list of values, as in `IN ('a', 'b')`. SHOW, DESCRIBE, SUMMARIZE, EXPLAIN, views, files and DuckDB's own system tables are refused. A query that takes longer than 60 seconds is stopped, because no sync can write while it runs.

A tool of your own that runs SQL from a model uses `warehouse.query(sql, limit:, onlyTables:)`. Without `onlyTables` a query can read every table. It has no time limit of its own: put it in `stopping(after:)`, as `query_data` does.

## The chat

| Runtime | What it needs | How it is limited |
|---|---|---|
| Claude Code | Installed and signed in on this Mac | Its own tools are off. It only gets the app's tools. |
| Codex | Installed and signed in on this Mac | Its shell, browser and web tools are off, and a read-only sandbox stops it from changing files. A few of its own tools stay on. Codex also adds the person's own `AGENTS.md` to each chat. |
| API key | An Anthropic key, kept in the Keychain | It only gets the app's tools. |
| Apple Intelligence | A Mac that supports it, with Apple Intelligence turned on | It only gets the tools named in `StarterApp.swift`. |

Claude Code and Codex use the person's own plan and sign-in. The app never sees that sign-in. What people type, and what the tools return, goes to the company behind the model they chose.

Apple Intelligence runs on the Mac: nothing that people type leaves it, and it costs nothing. It is a small model with room for about 4,096 tokens. The app shortens long chats and tool results to fit, and tells the model how much was left out. Offer it few tools, the most important first, and check its answers. It also writes chat titles and note summaries, whichever agent answers in the chat. People can switch that off in Settings, AI.

A text that the small model saw only in part is never saved over the whole one. When a tool that changes data gets words from a result that was cut, the change is refused before anyone is asked. This holds for every tool, also yours, and needs nothing from it. The code is in `Sources/ShellAppleIntelligence/PartlySeen.swift`.

### Files and models

People add pictures, PDFs and documents with the plus button, by dropping them or with Command-V. A picture is made smaller, and loses the place where it was taken. Of a PDF, Word or text file the chat keeps the text. The copies are in `app.sqlite` with the message, so the original may go, and they are part of backups and of an export.

Text files become part of the message, so every runtime can take them. For pictures a runtime says `takesImages`, and gets them in `AgentRequest.images` and `earlierImages`. Apple Intelligence takes none, and the chat says so before anything is sent.

A runtime that offers a choice of models gives them in `models()`. The chat then shows a second menu, keeps the choice for each runtime, and sends it as `AgentRequest.model`.

To add another runtime, write a type that is an `AgentRuntime` and add it to `runtimes` in `StarterApp.swift`. `APIKeyRuntime.swift` is the example.

## Shortcuts and Siri

Actions for Shortcuts and Siri are in `Apps/Starter/Intents.swift`. A person starts them, so they do not show the approval card. An action that deletes something must call `requestConfirmation` first.

## Outside AI tools

Settings, AI connects the app to Claude Code, Codex and Claude Desktop with one button. For Claude Code and Codex it runs their own `mcp add` command. For Claude Desktop it edits `claude_desktop_config.json` and keeps a copy of the file from before. Claude Desktop then has to be opened again.

For any other tool that speaks MCP, such as Antigravity, the same page has the text to paste into the tool's MCP settings. It names the helper inside the app, so it has to change when the app moves.

People choose when outside tools may use the app: Always, While the app is open, or Never. Always is the default. The helper reads this at every call. The chat in the app is not affected: the helper sees from the programs above it that the app started it.

Try the helper without any AI tool. This lists its tools and uses a separate data folder:

```
(printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}' '{"jsonrpc":"2.0","method":"notifications/initialized"}' '{"jsonrpc":"2.0","id":2,"method":"tools/list"}'; sleep 2) \
  | SHELL_DATA_DIR=/tmp/try "build/Starter.app/Contents/MacOS/starter-mcp"
```
