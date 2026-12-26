# Mac app boilerplate

**Bring your idea to life faster.**

A Swift app for the Mac with 39 features that most apps use, already written and joined up. Copy it, put in your name, logo and pages, and spend your time on your idea. Your coding agent starts from an app that works and from patterns that are already proven, instead of working everything out from an empty folder.

It is native, with Apple's own controls. Data stays on the Mac: there is no account and no server to run. It is free and open source, also for apps that you sell.

[![Play the tour on YouTube](docs/images/tour-youtube.jpg)](https://youtu.be/I-W1LLj-ZNk)

**[Watch the tour on YouTube](https://youtu.be/I-W1LLj-ZNk)**, a minute and a half on ten features that most apps use.

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/home-dark.png"><img src="docs/images/home-light.png" alt="The Starter app on its Home page"></picture>

| | |
|---|---|
| <picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/notes-dark.png"><img src="docs/images/notes-light.png" alt="The text editor with a note"></picture><br>Notes: a full text editor | <picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/projects-dark.png"><img src="docs/images/projects-light.png" alt="A project with its status, due date and text"></picture><br>Projects: records with fields and text |
| <picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/chat-dark.png"><img src="docs/images/chat-light.png" alt="A new chat with suggestions for what to ask"></picture><br>Chat: ask an AI agent about what is in the app | <picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/integrations-dark.png"><img src="docs/images/integrations-light.png" alt="The list of services with File link open"></picture><br>Integrations: bring data in from other services |
| <picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/palette-dark.png"><img src="docs/images/palette-light.png" alt="The command palette over the Home page"></picture><br>Command palette: search pages, commands and records | <picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/settings-dark.png"><img src="docs/images/settings-light.png" alt="General settings with theme, accent color and transparency"></picture><br>Settings: theme, accent color and transparency |
| <picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/shortcuts-dark.png"><img src="docs/images/shortcuts-light.png" alt="The list of keyboard shortcuts"></picture><br>Shortcuts: every command, with keys people can change | |

The pictures show the Starter app with its sample records.

## Contents

[What you get](#what-you-get) · [Start in ten minutes](#start-in-ten-minutes) · [Make it yours](#make-it-yours) · [How it is built](#how-it-is-built) · [What you supply](#what-you-supply) · [Modules](#modules) · [Documentation](#documentation) · [Questions](#questions)

## What you get

Ten of the 39 features, which most apps use from the first day:

- **A sidebar that collapses.** People drag it wider, or shrink it to icons.
- **Tabs and history.** macOS's own window tabs, in the toolbar, with Back and Forward in each.
- **Menu bar and shortcuts.** A full menu bar, and shortcuts that people can change.
- **Quick Capture.** Control-Option-Space opens a small box over any app and saves a note.
- **Notifications.** macOS's own. A click opens the right page, and changes can be approved from one.
- **Permissions.** One page with what the app uses and why. It asks only when a feature needs it.
- **Accessibility.** Names for VoiceOver, the keyboard for everything, and solid backgrounds when people ask for them.
- **Backups.** Before every update and restore, and on request.
- **Secrets.** Passwords and tokens go in the Keychain, never in files.
- **AI.** A chat that runs on Claude Code, Codex, an Anthropic API key or Apple Intelligence. Claude Code, Codex and Claude Desktop connect to your app with one button. Any other tool that speaks MCP, such as Antigravity, takes the setup text from Settings.

All 39, by area. Every row is in this repo, with its code. What needs a key, certificate or server of yours is off until you add it: see [What you supply](#what-you-supply).

| Feature | What your app has |
|---|---|
| **The window** | |
| Sidebar | Icons and counts. People drag it wider, or shrink it to icons. |
| Tabs and history | macOS's own window tabs, in the toolbar, with Back and Forward in each |
| See-through window | The desktop shines through the sidebar and toolbar, and a slider sets how much |
| Command palette | Command-K finds pages, commands and records |
| Menus and shortcuts | A full menu bar, and shortcuts that people can change |
| Quick capture | A small box over any app that saves a note |
| Menu bar icon | Running work and changes that wait for an answer |
| Light and dark | As macOS or chosen by hand, with accent colors |
| **Pages to start from** | |
| Home | Numbers, a chart, first steps and recent work |
| Projects | A list with details, status and due dates |
| Notes | A rich text editor: tables, charts, photos, videos, check lists, callouts, links between notes and a `/` menu, kept as Markdown |
| Settings | General, shortcuts, AI, updates, permissions, privacy and data |
| **Data** | |
| Records | SQLite, with search and undo |
| Synced data | Tables in DuckDB that connected services fill and the chat can query |
| Backups | Before every update and restore, and on request |
| Export and delete | Everything as JSON and CSV, and Delete all my data |
| Secrets | Passwords and tokens in the Keychain, never in files |
| **Connected services** | |
| Integrations page | Search, a setup form for each service, sync progress and Stop |
| Examples | GitHub, Notion, and CSV or JSON files on the web |
| Add a service | One JSON file says how to sign in and what to read. Page by page reading, limits and retries are done for you. |
| Browser sign-in | OAuth with your own client |
| **AI** | |
| Chat | Beside any page, with Claude Code, Codex, an Anthropic API key or Apple Intelligence |
| Files and dictation | Pictures, PDFs, Word and text files, and speech turned into text on the Mac |
| Tools with approval | Eleven tools let the chat read and change the app's data. Every change waits for a yes. |
| MCP helper | Claude Code, Codex and Claude Desktop use your app from outside, connected with one button. Other MCP tools take the setup text. |
| **macOS** | |
| Notifications | macOS's own, and a click opens the right page |
| Shortcuts, Siri and Spotlight | Create, find and open records from outside the app |
| Permissions | One page with what the app uses and why. It asks only when needed. |
| Accessibility | Names for VoiceOver, the keyboard, and solid backgrounds on request |
| **Giving it to people** | |
| First run | Moves the app to Applications, explains it and connects an AI tool |
| Updates and release notes | Checks by itself and asks before it installs, with Sparkle |
| Release script | Signs, notarises, and makes the disk image and the update |
| Trial and licence keys | Checked on the Mac, without a server |
| Usage statistics, crash reports and feedback | Sent to your own server, with a switch for people |
| **For you, the builder** | |
| New app in one command | `scripts/new-app` copies everything under your name |
| Icon from your logo | `scripts/icon` takes an SVG or PNG |
| Gallery | An app that shows every part of the interface on its own |
| Tests | More than 500, and one command that runs every check |
| Guides | One for each part, and `AGENTS.md` for coding agents |

[Everything in it](docs/features.md) has more on each feature, where its code is and how to leave it out. [Known limits](docs/testing.md#known-limits) lists what has not been tried with the real thing, such as a signed release and macOS 26.

**Not in it:** user accounts, sync between Macs, an iPhone app, Intel Macs, the App Store, syncing on a timer, and a library of ready connectors.

## Start in ten minutes

You need a Mac with Apple silicon and macOS 26 or later, and Xcode 27 or later, opened once so that its tools are installed. It is built and tested with Xcode 27.3.

Clone it with Git. A ZIP download is not enough to make your own app:

```bash
git clone https://github.com/aliyalcinkaya/mac-app-boilerplate.git   # scripts/new-app needs Git
cd mac-app-boilerplate
```

Build the Starter app:

```bash
scripts/setup              # downloads DuckDB, once
scripts/build-app preview  # builds the Starter app with sample records
open "build/Starter Preview.app"
```

The first build also downloads the Swift packages, about 450 MB, so it takes longer on a slow connection. The preview has its own name and data folder.

Then make your own app. It gets its own folder, and nothing in it depends on this repo. Its first build may download the packages again:

```bash
scripts/new-app Notebook --bundle-id com.example.notebook
cd ../notebook
scripts/build-app
open build/Notebook.app
```

`new-app` copies the files that Git tracks, so commit your changes first: it stops when there are files that Git does not track. A relative `--dir` is read from the folder you are in.

`scripts/build-app gallery` builds an app that shows every part of the interface on its own.

## Make it yours

| To change | Do this |
|---|---|
| The name | Set `APP_NAME` in `App.env` |
| The logo | `scripts/icon logo.svg --background "#E4572E"` |
| The pages in the sidebar | Edit `pages` in `Apps/Starter/Configuration.swift` |
| Commands and shortcuts | Edit `commands` in the same file |
| What the app stores | Edit `Apps/StarterCore/Records.swift` |
| What AI tools can do | Edit `Apps/StarterCore/StarterTools.swift` |
| Which services people can connect | [Add a JSON file](docs/connections.md#connectors-as-files), or edit the list in `Apps/Starter/StarterApp.swift` |
| How see-through it is at first | Add `sidebarTransparency: 0.5` to `ShellConfiguration(…)` in `Apps/Starter/Configuration.swift` |

Then run `scripts/build-app`. [Make it yours](docs/make-it-yours.md) goes through all of it: the logo in detail, the menu bar icon, colors, the first-run text, web addresses, and a list to check before you share the app.

Do you work with a coding agent? [AGENTS.md](AGENTS.md) tells it where each change goes and how to check it.

## How it is built

```
Apps/Starter        your app: pages, commands and wiring
Apps/StarterCore    what it stores, and the tools for AI
Apps/StarterMCP     the helper that other AI tools start
Sources             the modules
web                 the text editor
scripts             setup, icon, build, check, release
App.env             name, addresses and keys. No secrets.
```

Service modules only know the shared types in `ShellCore`, the interface only knows protocols, and your app joins them in one file. So you can leave a module out, or put your own in its place. [Architecture](docs/architecture.md) has the picture.

A sync reads about 6,000 rows per second when the service answers at once. [Performance](docs/performance.md) has the numbers and the script that measures them.

## What you supply

Everything here goes in `App.env`. While a value is empty the feature is off, and the app says so or hides it.

| For | You need |
|---|---|
| Giving the app to others | Apple Developer Program, a Developer ID certificate and a notary profile |
| Updates | An https address for the update feed and a signing key |
| Browser sign-in for a service | Your own OAuth client with that service |
| Usage statistics and crash reports | A server that takes the reports |
| Feedback | A server that takes the form |
| Selling licences | A key pair from `scripts/licence keys` |

[Releasing](docs/releasing.md) covers the first two. The chat needs Claude Code or Codex on the Mac, an API key, or a Mac with Apple Intelligence turned on. The person using the app supplies that.

## Modules

An app links the modules it needs. Every service module depends on `ShellCore` only.

| Module | What it does | Built on |
|---|---|---|
| `ShellCore` | The types and protocols that all others share | Foundation |
| `ShellStore` | Settings, chats, approvals and jobs in SQLite, and backups | GRDB |
| `ShellSecrets` | Passwords and tokens | Keychain |
| `ShellData` | Large tables, queries, import and export | DuckDB |
| `ShellIntegrations` | Connected services, browser sign-in and sync | |
| `ShellAgent` | Claude Code, Codex and API key chat, and connecting AI tools | |
| `ShellAppleIntelligence` | Chat, chat titles and note summaries with Apple's model on the Mac | Foundation Models |
| `ShellSpeech` | Dictation on the Mac | Speech |
| `ShellMCP` | Serves the app's tools to AI tools | MCP Swift SDK |
| `ShellUpdates` | Updates | Sparkle |
| `ShellLicence` | Trial and licence keys, checked on the Mac | CryptoKit |
| `ShellTelemetry` | Usage statistics and crash reports | MetricKit |
| `ShellSystem` | Permissions, notifications, login item, global shortcut, Spotlight, diagnostics | |
| `ShellEngine` | Runs a separate program of yours in the background | |
| `ShellUI` | The window, palette, chat, settings and page parts | SwiftUI, AppKit |
| `ShellSidebar`, `ShellChatUI` | The sidebar and the chat bubbles | SwiftUI |
| `ShellCharts` | Charts, tables and PDF, CSV and PNG export | Swift Charts |
| `ShellEditor` | A rich text editor for notes, with tables, charts, photos, videos and sections, kept as Markdown | A web page built from `web/editor` with Lexical and React |
| `ShellWeb` | A web page from a folder in the app | WebKit |
| `ShellTesting` | In-memory versions of every service, for tests and the gallery | |

## Documentation

**Start here**

- [Make it yours](docs/make-it-yours.md): name, logo, colors, pages, words
- [Everything in it](docs/features.md): each feature, and where it is
- [Architecture](docs/architecture.md): how the parts fit

**Build your app**

- [Pages and commands](docs/pages-and-commands.md)
- [Data and backups](docs/data-and-backups.md)
- [Connections](docs/connections.md)
- [Browser sign-in](docs/browser-sign-in.md)
- [AI tools and approvals](docs/ai-tools.md)
- [Settings and permissions](docs/settings-and-permissions.md)
- [Translations](docs/translations.md)
- [Removing a module](docs/removing-a-module.md)
- [Several apps from one codebase](docs/several-apps.md)

**Check and release**

- [Testing](docs/testing.md)
- [Performance](docs/performance.md)
- [Security](docs/security.md)
- [Releasing](docs/releasing.md)
- [When something does not work](docs/troubleshooting.md)

## Questions

**Does it send anything anywhere?** Only to the services that you or the person using it set up. Usage statistics have nowhere to go until you give an address.

**Can I sell an app made from it?** Yes. The licence allows it. Keep `LICENSE`, `NOTICE` and `docs/licences`: they credit the packages inside.

**Does it run on Intel or on older versions of macOS?** No. It needs Apple silicon and macOS 26.

**Can it go in the App Store?** Not as it is. The App Store does not allow Sparkle, and the chat with Claude Code or Codex cannot work in a sandbox. [Releasing](docs/releasing.md#app-sandbox) says what a sandboxed build can do.

**Do I need Xcode open?** No. The scripts do everything. You can open `Package.swift` in Xcode if you like to work there.

**How do I get later versions of the boilerplate?** `scripts/new-app` leaves the folders in `Sources` unchanged, so you can copy those over. [SECURITY.md](SECURITY.md#supported-versions) lists what belongs to them.

## Contributing

[CONTRIBUTING.md](CONTRIBUTING.md) says how, and [SECURITY.md](SECURITY.md) how to report a security problem.

## Licence

Apache License 2.0, see [LICENSE](LICENSE). The packages it uses have their own licences, listed in [NOTICE](NOTICE).
