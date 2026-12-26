# Connections

A connector reads from one service. `ConnectionManager` does the rest: it stores the secret, runs the sync as a job, writes the tables and shows problems.

## Included

| Connector | How people connect | What it brings in |
|---|---|---|
| GitHub | An access token, or browser sign-in when you supply a client | Repositories and recent issues, up to 5,000 each |
| Notion | A token of an integration they make | The databases shared with it, up to 10,000 rows each, and up to 25 linked pages or people in one cell |
| File link | An https link to a CSV or JSON file | One table. Write dates as 2026-04-03. In a CSV file, a column with dates like 03/04/2026 becomes dates only when one of its rows, such as 26/04/2026, shows whether the day or the month comes first. Otherwise it stays text. In a JSON file it always stays text. |

They are examples to learn from. Your app brings its own.

There are two ways to add a service. A JSON file is enough for most web APIs. For anything else, [write it in Swift](#add-a-connector).

## Connectors as files

Put a JSON file in `Sources/ShellIntegrations/Resources/Connectors`, named after its `id`, and the app offers it after the next build. The folder starts empty. `Sources/ShellIntegrations/Runner` runs the files, and `ConnectorCatalog.all` lists them.

- The connect sheet draws `FormConnector.fields`. The answers are checked, then tried with the service, and only then saved, all together in the Keychain.
- A connector you write yourself can have a form too: make it a `FormConnector`. It gets its token as `ConnectorForm.token(…)`.
- A table with `incremental` goes on from where its last full read ended. With a `window` it also goes on after a sync that stopped, from the last stretch of time it finished. Every other table is read from the start each time. The tables in the app change only when a sync ends well. The place and the rows so far are in `Connections/<connection id>` in the app's data folder, and go away with the connection.

### What is in a file

This is a whole connector for an invented service. Save it as `invoices.json` in that folder and it is in the app:

```json
{
  "format": 1,
  "id": "invoices",
  "name": "Invoices",
  "summary": "Your invoices.",
  "category": "payment",
  "status": "untested",
  "tier": 1,
  "source": { "from": "written for this shell", "version": "1", "licence": "Apache-2.0" },
  "hosts": ["api.example.com"],
  "fields": [
    { "key": "api_key", "label": "API key", "kind": "secret", "help": "Make one in your account settings." },
    { "key": "start_date", "label": "Bring in from", "kind": "date", "default": "2024-01-01", "required": false }
  ],
  "auth": { "type": "bearer", "token": "{{ secrets.api_key }}" },
  "http": { "base_url": "https://api.example.com/v1" },
  "check": { "request": { "url": "/account" } },
  "limits": { "api": { "rules": [{ "requests": 5, "per": "second" }] } },
  "streams": [
    {
      "name": "invoices",
      "title": "Invoices",
      "request": { "url": "/invoices", "params": { "updated_since": "{{ cursor | date }}", "per_page": "100" }, "budget": "api" },
      "records": { "path": "data" },
      "paginator": { "type": "page", "param": "page", "start": 1 },
      "incremental": { "start": "{{ config.start_date }}", "cursor_field": "updated_at" },
      "table": "invoices",
      "schema": { "text": ["id", "status"], "number": ["amount"], "time": ["updated_at"] },
      "keys": ["id"],
      "keep_unlisted": true
    }
  ]
}
```

| Part | What it says |
|---|---|
| `hosts` | The only hosts the connector may ask |
| `fields` | The questions on the connect sheet. Answers of the kind `secret` go to the Keychain and are `secrets.…` in templates; the others are `config.…`. |
| `auth` | `none`, `bearer`, `basic`, `api_key`, `oauth`, `client_credentials`, `refresh_token` or `token_login` |
| `check` | The request that tries the answers before they are saved |
| `limits` | How many requests per second, minute, hour or day. A request keeps to a limit only when it names it, as in `"budget": "api"`. |
| `paginator` | `page`, `offset`, `cursor` or `next_url` |
| `incremental` | Where to go on next time, so that a sync only asks for what is new |
| `schema`, `columns` | How to read each value, or how to make it from a record. DuckDB picks the column's type from the values, so text that looks like a date becomes a date: the id 12-10-2024 becomes 2024-10-12. `CAST(id AS VARCHAR)` makes it text again, but in DuckDB's form, not the form it had. |
| `keys` | What makes a row the same row, so that a newer version replaces it |

With `refresh_token`, the app keeps the token that the person pasted. A service that gives out a new refresh token each time and ends the old one stops working after the first use of the token, so use `oauth` for such a service.

`{{ … }}` is a template, in a small part of the Jinja language. `ConnectorFile.swift` has every part, and `Template.swift` every filter. A mistake in a file fails the tests of `ShellIntegrations`, which read all of them.

### Test it

- The tests read every file in the folder: whether it is whole, whether its form can be drawn, and whether two syncs in a row work with made-up answers.
- To check it with answers of the real service, add `Tests/ShellIntegrationsTests/Runner/Recorded/<id>.json` with the requests, the answers and the rows you expect. `payments.json` there is an example. Take out everything private first. Then set `status` to `recorded`, and the page says "Tested with samples".
- Only a sync with a real account shows that it works.

### How fast it is

About 6,000 rows per second when the service answers at once. With a real service, waiting for its answers takes nearly all the time. [Performance](performance.md) has the numbers and a script to measure it on your Mac.

## Add a connector

1. Write it in `Sources/ShellIntegrations/Connectors/InvoiceConnector.swift`. A file in the app's own folder works too; add `import ShellIntegrations` to it there.

```swift
import Foundation
import ShellCore

public struct InvoiceConnector: Connector {
    public let id = "invoices"
    public var name: String { String(localized: "Invoices") }
    public var summary: String { String(localized: "Your invoices.") }
    public let symbol = "doc.plaintext"
    public var auth: ConnectorAuth {
        .token(label: String(localized: "Access token"), help: String(localized: "Make one in your account settings."), helpURL: nil)
    }
    private let http = ConnectorHTTP(service: "Invoices")

    public init() {}

    public func verify(token: String) async throws -> String {
        try await get("account", token)["name"]?.stringValue ?? name
    }

    public func sync(token: String, progress: @escaping @Sendable (Double?, String) -> Void) async throws -> SyncOutput {
        progress(nil, String(localized: "Reading invoices…"))
        guard case .array(let items) = try await get("invoices", token) else {
            throw ShellError(.failed, String(localized: "Invoices sent a reply that could not be read."))
        }
        return SyncOutput(tables: ["invoices": items.compactMap(\.objectValue)])
    }

    private func get(_ path: String, _ token: String) async throws -> JSONValue {
        var request = URLRequest(url: URL(string: "https://api.example.com/\(path)")!)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return try await http.json(request).0
    }
}
```

2. Add `InvoiceConnector()` to the `connectors` list in `Apps/Starter/StarterApp.swift`.
3. Add tests to `Tests/ShellIntegrationsTests`. `Support.swift` there answers requests with made-up replies.

What to know:

- `verify` checks the secret and returns the name people see for the connection.
- Each table replaces the one before it. A sync always brings everything.
- `ConnectorHTTP` waits when the service limits requests, tries again when the service has problems, and turns replies into errors people can read. When a service says that a sign-in is no longer good, the connection shows Reconnect.
- For large results, return files in `SyncOutput(files:)` instead of rows.
- Never change an `id` once the app is out.
- `category` decides where the page lists it, and `status` is what the page says about its tests. Leave `status` out to say nothing.

Reconnect in the settings of a connection takes a new key, link or sign-in at any time. A connector with a form has Change there instead.

Nothing syncs on a timer. A sync runs when someone presses Sync Now, or when an AI tool asks for one and the person approves.

## Browser sign-in

A connector uses it with `"auth": { "type": "oauth" }` in a file, or `auth: .oauth(OAuthProvider(...))` in Swift. It is the OAuth code flow with PKCE, in the browser window that macOS supplies. You bring your own client, in `OAUTH_CLIENTS` in `App.env`, or the person types theirs when they connect.

[Browser sign-in](browser-sign-in.md) goes through all of it: registering the client, the address to register, what a file and a Swift connector declare, where tokens are kept, and what to do when it goes wrong.

## Agent access

Each connection has an Agent access setting. New ones start with Read. Off hides its tables from AI tools. “Read and write” appears only when the app has a tool that writes to a service.

The tools in the Starter app never write to a service. When you add one that does, set `writesToService: true` on it, and get the connection with `ConnectionManager.connectionForAgent(id, toWrite: true, in: store)`. It refuses a connection that is not set to Read and write.

## Disconnect

Disconnect removes the secret, the answers of the form and the place of the last sync. It keeps the tables. If agent access was Off, the tables stay hidden from AI tools until another account of the same service has filled them. Otherwise AI tools can still read them. To hide them, set Agent access to Off before you disconnect. To remove them, use Delete all my data in Settings, Data, which removes everything else too.
