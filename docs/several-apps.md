# Several apps from one codebase

One copy of this repo can build more than one app: the same modules and pages, under another name, with another icon and fewer pages. `Apps/Definitions/Jotter.env` is an example. It has notes and the chat.

```
SHELL_APP=Jotter scripts/build-app
open build/Jotter.app
```

Both apps can run side by side. Each has its own data folder, Keychain items, links and place in Claude Code and Codex, because all of these follow from its bundle id and link scheme.

For an app that goes its own way, use `scripts/new-app` instead. It makes a separate copy.

## Add one

Make `Apps/Definitions/<Name>.env`. It is laid over `App.env`, so it only holds what differs.

| Setting | |
|---|---|
| `APP_NAME`, `BUNDLE_ID`, `URL_SCHEME` | Required. No other app here may have the same. |
| `ICON` | An Icon Composer file of its own, which `scripts/icon <logo> --to Resources/<Name>.icon` can make. Without it the app gets the icon of `App.env`. |
| `PAGES` | The ids of the pages it has. Empty means all. Their order, and which one opens first, comes from `Apps/Starter/Configuration.swift` and not from this list. |
| `APP_INTENTS` | `no` leaves out the actions for Shortcuts and Siri. They are one set for all pages, so use `no` when `PAGES` leaves some out. |
| `VERSION`, `BUILD` | Only when it does not share those of `App.env`. |

These settings never come from `App.env`. They are empty until the definition sets them: `HELP_URL`, `FEEDBACK_URL`, `TELEMETRY_URL`, `UPDATE_FEED_URL`, `UPDATE_PUBLIC_KEY`, `LICENCE_PUBLIC_KEY`, `OAUTH_CLIENTS`, `PUBLISH_FOLDER` and `PUBLISH_COMMAND`. One app would otherwise offer the updates of another, or accept its licences.

A provisioning profile belongs to one bundle id, so it goes in `Resources/<Name>` instead of `Resources`.

## What goes with a page

A page that `PAGES` leaves out also takes away its AI tools, in the chat and in the helper, and its commands, first steps, search results and rows in the menu bar panel. `only` in `Configuration.swift` and `page(of:)` in `Apps/StarterCore/StarterTools.swift` say what belongs to which page. Add a line there for a new command or tool.

The chat pane beside every page stays when `chat` is left out. It goes when the app has no agents in `runtimes`.

The Home page shows projects, rows of synced data and connections. Leave it out when one of those is left out, or change it.

## Checks

`scripts/check-apps` compares all definitions. It stops when two would share a name, bundle id, link scheme or update feed, also those of their preview copies, or when an icon or page is not there. `scripts/build-app` runs it first, and `scripts/check` also builds every app.

`SHELL_APP=Jotter scripts/release` releases one. Its files land in `build/release/Jotter`, and its tag starts with its link scheme, such as `jotter-v0.1.0`.
