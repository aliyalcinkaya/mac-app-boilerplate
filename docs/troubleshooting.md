# When something does not work

## Building

| What you see | What to do |
|---|---|
| `libduckdb` or `CDuckDB` is missing | Run `scripts/setup`. |
| `xcrun: error` or `actool` is missing | Open Xcode once, then run `sudo xcode-select -s /Applications/Xcode.app`. |
| The first build takes very long | It downloads the packages with their history, about 450 MB. Later builds do not. |
| "Git does not track these files yet" from `new-app` | Commit them, or move them away. |
| "is already the name of a module" from `new-app` | Pick another name. You can change `APP_NAME` in `App.env` afterwards. |
| Apple's icon tool refused the logo | Export the SVG again with plain shapes, without fonts, filters or linked pictures. Or use a PNG. |
| `scripts/check` says that texts are missing | Run `scripts/strings`. |
| The picture tests fail | On a fresh copy, record them once on your own Mac. Otherwise look at the pictures: if you meant the change, [record them again](testing.md#pictures). |

The whole log of a build is in `.build/build-app.log`, and that of a check in `build/check`.

## Running

| What you see | What to do |
|---|---|
| "The app is damaged" or "cannot be opened" on another Mac | The build is not signed and notarised. See [Releasing](releasing.md). |
| The old icon is still in the Dock | Quit the app and open it again. macOS keeps icons for a while. |
| A second copy does not open | Only one copy can use a data folder. Quit the first, or start with another `SHELL_DATA_DIR`. |
| macOS asks for the Keychain password after each build | macOS ties saved secrets to the signature. Sign with a certificate. Builds without one count as a new app each time. |
| A permission is on in System Settings but the app says it is off | The same reason. Remove the app from the list there and add it again. |
| The window is not see-through | Turn off Reduce transparency and Increase contrast in System Settings, Accessibility, then look at the slider in Settings, General. |
| Apple Intelligence is not in the chat menu | It needs a Mac that supports it, with Apple Intelligence turned on in System Settings. |
| Claude Code or Codex is not found | It has to be installed and signed in for your account on this Mac. Try `claude` or `codex` in Terminal. |
| A service does not connect | The error on the connection says what the service answered. For a connector of your own, see [Test it](connections.md#test-it). |

## Starting over

Settings, Data, Delete all my data removes everything the app keeps, after asking. Claude Code and Codex keep [their own copies of chats](security.md#ai-tools). While you develop, use a separate folder instead:

```bash
SHELL_DATA_DIR=/tmp/try "build/Starter.app/Contents/MacOS/Starter"
```

## Reporting a problem

Help, Send Feedback, Show Diagnostics in Finder makes a file about the app and this Mac. It has no records and no secrets. Look at it before you attach it to an issue.
