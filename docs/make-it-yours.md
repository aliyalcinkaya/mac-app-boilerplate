# Make it yours

Everything that turns the Starter app into your app: the name, the logo, the colors, the pages and the words. Most of it is in three places.

| Place | What it decides |
|---|---|
| `App.env` | Name, bundle id, links, version, web addresses and keys |
| `Resources` | The icon, the menu bar icon, the translations |
| `Apps/Starter/Configuration.swift` | Pages, commands, settings, first steps, the welcome line |

Start with a copy that has your name on it. It renames the folders, the targets and the text for you:

```bash
scripts/new-app "Field Notes" --bundle-id com.example.fieldnotes
```

In that copy `Apps/Starter` is called `Apps/FieldNotes`. The rest of this page uses the names of this repo.

## The name

Set it in `App.env`:

```bash
APP_NAME="Field Notes"
BUNDLE_ID="com.example.fieldnotes"
URL_SCHEME="fieldnotes"
COPYRIGHT="© 2026 Example Ltd"
```

| Setting | Where people see it |
|---|---|
| `APP_NAME` | The menu bar, the Dock, About, the first-run screen, notifications and the disk image. Use plain letters, digits, spaces, dots, hyphens and apostrophes. `scripts/build-app` refuses the others: signing fails with accents, and updates fail with signs such as `&`. |
| `BUNDLE_ID` | Nowhere. The data folder, Keychain items, permissions and updates all hang on it. Use an address you own, and never change it once people have the app. |
| `URL_SCHEME` | Links into the app, such as `fieldnotes://projects/2`. Use small letters, digits and hyphens. AI tools use it as the app's name. |
| `COPYRIGHT` | About |
| `CATEGORY` | Finder and Launchpad. It is one of [Apple's category names](https://developer.apple.com/documentation/bundleresources/information-property-list/lsapplicationcategorytype). |
| `VERSION`, `BUILD` | About, and the update window. Use `scripts/release bump 0.2.0`, which changes both. |

Run `scripts/build-app` and open the app. There is nothing else to change for a new name.

## The logo

### The quick way

Give the script your logo as an SVG, or as a PNG with a clear background and at least 1024 pixels wide:

```bash
scripts/icon ~/Desktop/logo.svg --background "#E4572E"
```

It makes `Resources/AppIcon.icon`, checks it with Apple's own tool and puts a picture of the result in `build/icon.png`. macOS adds the rounded corners, the light on the edge, and the dark and tinted versions.

| Option | |
|---|---|
| `--background "#E4572E"` | The color behind the logo. The script makes it a little lighter at the top and darker at the bottom. |
| `--size 60` | How much of the icon the logo fills, in percent |
| `--to Resources/Other.icon` | Another file, for [a second app](several-apps.md) |

A logo with one flat color, usually white, works best. The script does not change the colors in your logo.

### The careful way

`Resources/AppIcon.icon` is an Icon Composer file. Open it in Icon Composer, which comes with Xcode (Xcode, Open Developer Tool, Icon Composer). There you can put the logo on layers, set the glass and shadow of each, and look at the dark, clear and tinted versions. Save it in the same place.

### See the new icon

```bash
scripts/build-app
```

The Dock and Finder keep old icons for a while. If you still see the old one, quit the app and open it again. The icon in About is always the current one.

The disk image and the update window use the same icon. There is no second place.

### The menu bar icon

People can turn on a small icon at the right of the menu bar. It is a sparkle until you add your own to `Resources`:

- `MenuBarIcon.pdf`, 18 by 18 points, or
- `MenuBarIcon.png` (18 by 18 pixels) and `MenuBarIcon@2x.png` (36 by 36)

Draw it in black on a clear background. macOS colors it for light and dark menu bars.

### The icons of pages and commands

These are [SF Symbols](https://developer.apple.com/sf-symbols/), Apple's own set. Each page and command names one: `symbol: "chart.bar"`. Find names in the SF Symbols app.

## Colors

The app follows the accent color of macOS, and people can choose another in Settings, General. Buttons, selections, links, charts and the text editor all use it. So you rarely need a color of your own.

| To change | Where |
|---|---|
| The accent colors people can choose | `AccentChoice` in `Sources/ShellCore/Settings.swift` |
| Colors in charts | `Sources/ShellCharts` |
| Colors in the text editor, and code in notes | `web/shared/theme.css` |

After a change in `web`, run `bun run build` in that folder. Every text color there keeps a contrast of at least 4.5 to 1 on its background. Check yours too.

## Transparency

What is behind the window shines through the sidebar, the toolbar and, a little, the page. People set how much with a slider. Choose where your app starts, from 0 (solid) to 1 (clear):

```swift
ShellConfiguration(pages: pages, sidebarTransparency: 0.5)
```

[Settings and permissions](settings-and-permissions.md#transparency) has the details.

## The pages

The sidebar is the list `pages` in `Configuration.swift`, in that order. The first one opens at launch. Remove a line and the page is gone, with its row, its command and its link. [Pages and commands](pages-and-commands.md) shows how to add one.

A page you drop has more that belongs to it, such as commands, first steps and its case in `PageChoice` in `Intents.swift`. [Removing a module](removing-a-module.md#only-a-page) says what to take out.

## The words

| What | Where |
|---|---|
| The line on the first-run screen | `welcome` in `Configuration.swift` |
| The setup list on Home | `firstSteps` |
| Suggestions in an empty chat | `chatSuggestions` |
| What the chat and outside AI tools are told about your app | `instructions` in `Apps/StarterCore/AppCore.swift` |
| Release notes | `CHANGELOG.md`. People see the newest part after an update. |
| Text anywhere else | In the code, in English. [Translations](translations.md) go in one file. |

## Web addresses

Empty means off. The app hides the feature or says that it is not set up.

| Setting | What it turns on |
|---|---|
| `HELP_URL` | The Help menu item |
| `FEEDBACK_URL` | Send Feedback posts to your server. Without it, people can make a diagnostics file and send it themselves. |
| `TELEMETRY_URL` | Usage statistics and crash reports, with a switch in Settings, Privacy |
| `UPDATE_FEED_URL`, `UPDATE_PUBLIC_KEY` | Updates |

## The sample data

A preview build (`scripts/build-app preview`) starts with sample projects, notes and a table. They are in `Apps/StarterCore`. Change them to fit your app, or leave them: people never get them, because other builds start empty.

## Before you share it

- [ ] Your own name, bundle id and link scheme in `App.env`
- [ ] Your own icon
- [ ] Your own `README.md`, `CONTRIBUTING.md`, `SECURITY.md` and `docs/images`
- [ ] `NOTICE` and `docs/licences` still there: they credit the packages in your app
- [ ] Pages, first steps and suggestions that you do not need are gone
- [ ] `scripts/check` ends with "All checks passed."
- [ ] A signed and notarised build, as in [Releasing](releasing.md)
