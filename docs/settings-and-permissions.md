# Settings and permissions

## Settings

Settings is a page in the main window, not a window of its own. Its sections are General, Shortcuts, AI, Updates, Permissions, Privacy and Data. License is there when the app has the licence module.

A link opens one section: `starter://settings/ai`. The ids are `general`, `shortcuts`, `ai`, `updates`, `permissions`, `privacy`, `data` and `licence`. A link to one that is not there opens General.

Add a section of your own in `Apps/Starter/Configuration.swift`, below the two that are there:

```swift
settings.append(SettingsSection("projects", title: "Projects", symbol: Project.symbol) {
    Section { LabeledContent("Projects", value: library.projects.count.formatted()) }
})
```

Your own values go in the store, as JSON under a key: `store.setValue(true, forKey: "projects.show-done")` and `store.value(Bool.self, forKey: "projects.show-done")`. The helper can read them too. Secrets never go there.

## Defaults

| Setting | Default |
|---|---|
| Theme and accent | As macOS |
| Window transparency | Clear |
| Open at login | Off |
| Menu bar icon | Off |
| Outside AI tools | Always, with approval for every change |
| Agent in the chat | Claude Code |
| Model in the chat | The agent's own default |
| Titles and summaries | On, where Apple Intelligence is available |
| Updates | Checks by itself, asks before it installs |
| Usage statistics and crash reports | On, with a switch in Privacy. Nothing is collected without a `TELEMETRY_URL`. |

## Transparency

What is behind the window shines through the sidebar and the toolbar, also while another window is in front. The page lets 30 percent of that through (`SidebarStyle.pageShare`). The slider in General goes from Solid to Clear and changes every open window at once. When Reduce transparency or Increase contrast is on in macOS, everything is solid and the slider is off.

An app can start with a value of its own, from 0 to 1. It counts until the person moves the slider:

```swift
ShellConfiguration(pages: pages, sidebarTransparency: 0.5)
```

The materials are in `SidebarBackdrop` in `Sources/ShellSidebar/Sidebar.swift`: `.popover` in light mode and `.sidebar` in dark mode. They are the clearest ones that keep the names in the sidebar at a contrast of 4.5 to 1 in an active window. Check that contrast when you change them.

## Permissions

The app asks macOS for nothing until it needs it. The list is `needs` in `Apps/Starter/StarterApp.swift`, with a reason that people see:

```swift
permissions: SystemPermissions(needs: [
    PermissionNeed(.notifications, reason: String(localized: "When a job finishes or needs approval.")),
    PermissionNeed(.accessibility, reason: String(localized: "To paste text into the app you are using.")),
]),
```

There are seven kinds: notifications, accessibility, full disk access, screen recording, microphone, camera and automation. The Starter app asks for notifications, and for the microphone when someone first uses dictation. The entitlement and the usage text for the microphone are already there.

Notifications come from macOS, and the app keeps no list of its own. It asks for the permission when the person starts something they will want to hear about, such as an export or a sync, or when an AI tool asks for approval. Call `model.askToNotify()` before long work of your own. Jobs send their notification by themselves; for anything else, use `model.notify(AppNotice(title:body:route:))`, and a click opens the route.

Nothing depends on the permission. Changes that wait for approval have a row above Settings in the sidebar, and a job that failed stays there until it is dismissed.

- Microphone and camera also need `NSMicrophoneUsageDescription` or `NSCameraUsageDescription` in Info.plist, and automation needs `NSAppleEventsUsageDescription`. Add them in `scripts/build-app`, next to the other `put` lines. Without them macOS stops the app or refuses.
- In a signed app, these three also need an entitlement in `Resources/App.entitlements`.
- macOS ties permissions to the signature. An app without a certificate may have to ask again after every build.

## Usage statistics, crash reports and feedback

These need servers of yours. The app sends JSON over https. The comment at the top of the type in `Sources/ShellTelemetry/Telemetry.swift` has the format of the reports, and the one in `Sources/ShellSystem/Feedback.swift` has the format of the feedback form.

Usage statistics are names and counts: the app was opened, a page was opened, a command ran, a service was connected. They never hold what people wrote. Crash reports come from macOS after the next launch.
