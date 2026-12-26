# Everything in it

What the Starter app can do, where the code is and how to leave a part out. An app that you make from this repo starts with all of it.

## The window

| Feature | |
|---|---|
| Sidebar | Icons and counts. Drag its edge to make it wider, or far to the left to shrink it to icons. The width is kept. Control-Command-S does the same. |
| Tabs | macOS's own window tabs, in the toolbar's row. Command-T opens one; tabs can be dragged out to a window. |
| Back and Forward | Next to the sidebar button. Each tab has its own history. |
| Transparency | What is behind the window shines through the sidebar, the toolbar and a little through the page. A slider sets how much. |
| Command palette | Command-K. Pages, commands and your records in one list. |
| Chat pane | Command-J shows the chat beside any page. |
| Quick capture | Control-Option-Space opens a small box over any app and saves a note. |
| Menu bar icon | Off by default. Shows running work and changes that wait for you. |
| Links | `starter://projects/<id>` opens a record from any app. |
| Undo | Command-Z takes back changes to records, also deleted ones. |

Code: `Sources/ShellUI/Frame`, `Sources/ShellSidebar`. The pages and commands are yours, in [Configuration.swift](pages-and-commands.md).

## Pages

| Page | What it shows |
|---|---|
| Home | Numbers, a chart, first steps and recent work |
| Projects | A list with a detail pane, status, due dates and notes |
| Notes | The text editor |
| Integrations | Services to connect |
| Chat | Earlier chats, and a wide view of one |
| Settings | A page in the main window |

They are examples to change or delete. `Sources/ShellUI/Parts` has what they are made of: list with detail, empty, loading and error states, number cards, summaries, toasts. The gallery shows each part on its own.

## The text editor

It keeps Markdown, so other apps and AI tools can read every note.

| Feature | What it does |
|---|---|
| Text | Headings, lists, check lists, quotes, code, links and highlights. Control-Command with the up or down arrow moves a line. |
| Callouts | Colored boxes for notes, tips and warnings, written as on GitHub |
| Tables | Columns of numbers, dates, check boxes, links, photos and statuses, with widths, sorting and colors |
| Charts | Any table with numbers as bars, a line, an area or a pie. The chart follows the table. |
| Photos, videos and sounds | Added from a file, dropped or pasted. The app keeps its own copy. |
| YouTube, Vimeo and Loom | Paste the address on an empty line. The video plays in a small window above the note, and nothing loads before that. |
| Links between notes | Type `[[` and the start of a name |
| Sections | Text that opens and closes |
| `/` menu and find | Everything a note can hold, and any word in it |
| Pasting and export | From web pages and Word, and to PDF, HTML and Markdown |

Code: `Sources/ShellEditor` and `web/editor`. The [notes about it](architecture.md#the-notes-editor).

## Data

- **Records** in SQLite: projects, notes, chats, jobs. The command palette and Spotlight find projects and notes, and the Chat page searches chats.
- **Large tables** in DuckDB, from a sync. The chat reads them with `list_tables` and `query_data`.
- **Backups** before every update and restore, and on request. The last 20 are kept.
- **Export** of everything as JSON and CSV, and **Delete all my data**.

Code: `Sources/ShellStore`, `Sources/ShellData`. [Data and backups](data-and-backups.md)

## Integrations

GitHub, Notion, and CSV or JSON files on the web. They are examples: the boilerplate brings the parts, and you add the services that your app needs.

| Part | |
|---|---|
| Integrations page | Search, categories, what each service needs, and what is connected |
| Setup form | Drawn from a connector's questions, tried with the service before anything is saved |
| Sign-in | API keys, tokens, user name and password, and the browser with PKCE |
| Runner | Reads a service from one JSON file: requests, pages, limits, retries and columns |
| Sync | Shows progress and can be stopped. A connector file can go on from the last sync and ask only for what is new. |

[Connections](connections.md) has the format, with a whole example.

Code: `Sources/ShellIntegrations`.

## AI

| Feature | |
|---|---|
| Chat | With Claude Code or Codex on the Mac, an Anthropic API key, or Apple Intelligence. The person chooses the model. |
| Files in the chat | Pictures, PDFs, Word and text files, by dropping, pasting or the plus button |
| Dictation | Into the chat, on the Mac |
| Tools | Eleven, for projects, notes, tables and connections. Reading is free, and every change waits for approval. |
| Outside AI tools | Claude Code, Codex and Claude Desktop can use the app through its MCP helper. One button connects each. Any other tool that speaks MCP, such as Antigravity, takes the setup text from the same page. |
| Titles and summaries | Written by Apple's model on the Mac |
| Writing Tools | In the Edit menu |

Code: `Sources/ShellAgent`, `Sources/ShellAppleIntelligence`, `Sources/ShellMCP`, `Sources/ShellSpeech`. [AI tools and approvals](ai-tools.md)

## macOS

| Feature | |
|---|---|
| Notifications | macOS's own. A click opens the right page, and changes can be approved from one. |
| Shortcuts and Siri | Create, find and open projects and notes, change a status, summarize a note, open a page |
| Spotlight | Finds projects and notes |
| Permissions | One page with what the app uses and why. It asks only when a feature needs it. |
| Theme | As macOS, light or dark, and eight accent colors or the one from macOS |
| Open at login | Off by default |
| Accessibility | Names for VoiceOver, the keyboard for everything, and solid backgrounds when people ask for them |

Code: `Sources/ShellSystem` and `Apps/Starter/Intents.swift`. [Settings and permissions](settings-and-permissions.md)

## Giving it to people

| Feature | |
|---|---|
| First run | Offers to move to Applications, says what the app does, and connects an AI tool |
| Updates | Checks by itself and asks before it installs. Signed with your key. |
| What's new | Your release notes, shown once after an update |
| Release script | Checks, signs, notarises, and makes the disk image and the update |
| Licence keys and trial | Checked on the Mac, without a server. After the trial the window asks for a key and offers only to quit, and Quick Capture stops. Shortcuts and outside AI tools still work. |
| Usage statistics, crash reports, feedback | To your own server, with a switch for people |
| Diagnostics | One file, without records or secrets |

Updates, licence keys, usage statistics, crash reports, the feedback form and the release script are off until you set them up in `App.env`. The rest works from the first build. Code: `Sources/ShellUpdates`, `Sources/ShellLicence`, `Sources/ShellTelemetry`, `scripts/release`. [Releasing](releasing.md)

## For the person who builds

| Script | |
|---|---|
| `scripts/setup` | Downloads DuckDB, once |
| `scripts/new-app` | Makes your app from this repo |
| `scripts/icon` | Makes the app icon from your logo |
| `scripts/build-app` | Builds the app. `preview` has sample records, `gallery` shows every part. |
| `scripts/check` | Everything that has to pass before a change goes in |
| `scripts/typecheck` | One module, in seconds |
| `scripts/agent` | Drives a test build: open a page, run a command, take a picture |
| `scripts/benchmark` | Measures a sync |
| `scripts/strings` | Collects text for translation |
| `scripts/licence` | Makes licence keys |
| `scripts/release` | Makes and publishes a version |

## Leaving things out

- **A page**: delete its line in `pages`.
- **A feature that needs a server**: leave its value in `App.env` empty.
- **Services**: edit `connectors` in `Apps/Starter/StarterApp.swift`.
- **A whole module**, with its code and package: [Removing a module](removing-a-module.md).

## Not included

User accounts, sync between Macs, an iPhone app, Intel Macs, the App Store, syncing on a timer, and a library of ready connectors.
