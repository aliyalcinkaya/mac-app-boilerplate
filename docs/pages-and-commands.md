# Pages and commands

Both are lists in `Apps/Starter/Configuration.swift`. The sidebar, the palette, the menus and the links all come from these lists.

## Add a page

1. Write the view in `Apps/Starter/Pages/DuePage.swift`:

```swift
import ShellUI
import StarterCore
import SwiftUI

struct DuePage: View {
    @Environment(Library.self) private var library
    @Environment(WindowModel.self) private var window

    var body: some View {
        let due = library.projects.filter { $0.due != nil }.sorted { $0.due! < $1.due! }
        if !library.isLoaded { LoadingState() }
        else if due.isEmpty { EmptyState("Nothing is due", symbol: "calendar", message: "Projects with a due date show here.") }
        else {
            List(due) { project in
                Button { window.go(project.route) } label: {
                    LabeledContent(project.name) { Text(Date(day: project.due!) ?? .now, format: .dateTime.day().month()) }
                }
                .buttonStyle(.plain)
            }
        }
    }
}
```

2. Add it to `pages`. The order is the order in the sidebar, and the first page is the one the app opens with.

```swift
ShellPage("due", title: "Due", symbol: "calendar") { _ in DuePage().environment(library) },
```

3. Add a case to `PageChoice` in `Apps/Starter/Intents.swift`, and its name to `caseDisplayRepresentations` below it, so Shortcuts can open it too.

The page now has a row in the sidebar, a "Go to Due" command in the palette and the link `starter://due`. The part after the page, as in `starter://projects/2`, reaches the page as `route.item`. A page that selects `route.item` observes `window.visits`, not the route: `.onChange(of: window.visits, initial: true)`. It goes up each time a page is asked for, so the same link works a second time.

`ShellPage` also takes `inSidebar: false` for a page that opens only by link or command, and `count:` for a number beside the title.

### Parts to use

`ShellUI` has `LoadingState`, `EmptyState`, `ErrorState`, `ListDetailPage`, `StatTile`, `TipCard` and `ChartCard`. `ShellCharts` has `BarChart`, `LineChart`, `StackedBarChart`, `AreaChart`, `PieChart` and `DataTable`. The gallery shows them all.

## The menu bar icon

People can show an icon in the menu bar in Settings. Without anything from you it opens a small menu. Give `menuBarRows` in `Configuration.swift` one or more rows, and a click opens a panel instead, with running jobs, changes that wait for approval and your rows. A right click still opens the menu.

## Add a command

One entry in `commands` makes a menu item, a row in the palette and a shortcut that people can change in Settings:

```swift
ShellCommand("project.finish", title: "Mark as Done", symbol: "checkmark.circle", menu: .edit, shortcut: KeyShortcut("d"),
             isEnabled: { _, window in window?.route.page == Project.page && window?.route.item != nil }) { _, window in
    guard var project = library.projects.first(where: { $0.id == window?.route.item }) else { return }
    project.status = .done
    library.change(saving: [project], "Mark as Done", in: window)
},
```

- Never change an id once the app is out. People's own shortcuts are saved under it.
- `library.change` gives the change an undo step.
- `menu: nil` keeps a command out of the menu bar. The palette still has it.
- `isGlobal: true` makes the shortcut work while another app is in front.
- A command with the id of one of the built-in ones replaces it. Those ids are in `ShellCommandID`.

When two commands want the same keys, the order is: standard menu items, then what the person chose, then the defaults in the order of the list. Keys that macOS keeps for itself cannot be chosen.

## Other things in the same file

| Part | What it does |
|---|---|
| `settings` | Extra sections on the Settings page |
| `firstSteps` | The setup list on Home |
| `search` | What the palette finds besides pages and commands |
| `capture` | What happens with text from quick capture (Control, Option and Space). It returns `false` when the text could not be saved; the box then stays open with the text. |
| `runQueued` | Runs work that the helper asked for |
| `chatSuggestions` | Questions in an empty chat |
| `welcome` | The line on the first-run screen |
| `beforeQuitting` | The app's own cleanup, such as saving what was just typed and stopping an engine. Quitting waits for it, at most four seconds for everything together. |

Help, Acknowledgments opens the licence texts that `scripts/build-app` puts in the app. Without them it is not shown.
