# Security

This page says what the app protects, against whom, and where that ends. What to check yourself before you give the app to people is in [Known limits](testing.md#known-limits). To report a problem, see [SECURITY.md](../SECURITY.md).

## What there is to protect

- The person's records and tables, in the app's data folder
- Tokens and API keys, in the Keychain
- The person's say over every change that an AI tool wants to make
- The updates that people install

## Against what

| Threat | What the app does | Where it ends |
|---|---|---|
| An AI model that was misled by text it read | Every change waits for approval of that exact request, once. The chat runtimes cannot use a shell or change files. | Reading needs no approval. A misled model can read the records and tables, and send them to its own provider or on through other tools it has. |
| A query that tries to get out of the data file | Queries only read, and DuckDB's access to files and the network is off | A query from an AI tool can only read the tables that the tool may show. |
| Someone on the network | Web requests use https. A connector never sends its token on to another host. | |
| Another account on this Mac | The data folder and the database can only be opened by this account | An administrator can open them |
| Another program in this account | Secrets are in the Keychain | It can read the data folder, and change it, approvals included. So can any program without a sandbox. |
| A false update | Updates are signed with your key, and Sparkle checks the signature and the certificate | Whoever has both your update key and your certificate can publish as you |
| A browser sign-in that is caught on the way | PKCE and a state check | |
| A lost or stolen Mac | Nothing of its own | FileVault, which is part of macOS |

The data files and backups are not encrypted by the app.

## AI tools

The tools and how approval works are in [AI tools and approvals](ai-tools.md). For security, this matters:

- `changesData` on each tool decides whether it waits. A tool that writes but says `false` goes around the person. Review that line in every new tool.
- The name of the caller on the card is what the caller says. A tool outside the app could call itself anything.
- With Agent access Off, AI tools cannot read a connection's tables, also after Disconnect. They can again once another account of the same service has filled those tables. Nothing limits a tool of your own that writes to a service, unless it [asks for the connection](connections.md#agent-access) in the right way.
- Claude Code and Codex keep a copy of each chat in their own folders, `~/.claude` and `~/.codex`. Delete all my data does not reach those.
- Access for outside tools is Always by default. Settings, AI can limit it to while the app is open, or turn it off.

## The notes editor

The editor is a web page inside the app. It has no network, cannot leave its folder, and gets only the note on screen, the names of the records that `[[` offers, and the photos, videos and sounds in notes. A link in a note opens when the person clicks it with Command, and only if it is a web or mail address or one of the app's own. A photo with a web address is not loaded, so opening a note tells nobody. A photo is added only when macOS can read it as a picture, and a video or sound only when macOS can play it.

A YouTube, Vimeo or Loom video shows as a card. Its site hears of the person only when they press Play. The player then opens in a window of its own, `VideoWindow`, which can reach these three sites' players only, and forgets their cookies when it closes. Its frames can load what the player needs. The site gets the app's bundle id as the address the video is shown on, because YouTube refuses to play without one.

## The MCP helper

The helper is a program inside the app that AI tools start. It talks over standard input and output, and opens no port.

It works on the same data files as the app. It never asks the Keychain for anything. For a sync it saves a job, and the app does the work once it is open.

The helper decides from the programs above it whether the app's own chat started it. Environment variables alone do not count.

Any program in the person's account can start the helper. That gives it nothing it could not get from the data folder itself.

## Keychain

Without a provisioning profile, secrets go to the login Keychain. macOS then guards them by the app's signature, and may ask before a rebuilt app can read them. With a profile and `TEAM_ID`, they go to the data protection Keychain, which only apps of your team can ask. [Releasing](releasing.md#keychain-with-a-provisioning-profile) has the steps. Show Key asks for Touch ID or the Mac's password first.

Secrets are never in exports, backups, diagnostics or logs. Diagnostics include macOS crash reports without their messages. `OAUTH_CLIENTS` in `App.env` is different: it is in the app's Info.plist, where anyone can read it.

## Web panels

A web panel opens a link outside the app after a real click or key press. Otherwise the app shows the address and asks. This limits what a page can send out and does not rule it out.

## Why there is no sandbox

The chat starts Claude Code or Codex, and other AI tools start the helper. In a sandbox, neither can work: a program started by the app is inside the app's sandbox, and one started from outside cannot reach the app's data. So the sandbox is off by default. The app does use the hardened runtime.

If your app does not need these, set `SANDBOX="yes"`. [Releasing](releasing.md#app-sandbox) says what changes.

## Debug builds

`scripts/agent` can drive a debug build that was started with `SHELL_AGENT_CHANNEL=1`. It uses a socket in the data folder that only this account can open. Release builds do not contain it.

## Reviews

Nobody outside the project has reviewed the security of this code.
