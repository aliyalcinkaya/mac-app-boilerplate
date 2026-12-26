# Data and backups

Everything is in one folder: `~/Library/Application Support/<bundle id>`.

| File | What is in it |
|---|---|
| `app.sqlite` | Records, settings, chats with their files, approvals and jobs |
| `warehouse.duckdb` | The tables of connected services |
| `files` | Photos, videos and sounds in notes. A note names one as `files/<name>`. |
| `Connections` | One folder for each connection that can go on with a sync that stopped: its place and the rows so far |
| `Agent` | The folder that Claude Code and Codex run in. During a turn it holds the instructions and copies of attached pictures. |
| `Backups` | The last 20 backups, and `Set aside` folders with files that a backup replaced |
| `Crash Reports`, `Telemetry` | Reports that wait to be sent |
| `app.lock` and `.sock` files | How the app, its helper and its engine find each other |

Only one copy of the app can use a data folder. A second copy brings the first one forward and quits.

Secrets are not in this folder. They are in the Keychain.

Set `SHELL_DATA_DIR` to start the app with another folder. Its Keychain items are then separate too. Use that for trying things out:

```
SHELL_DATA_DIR=/tmp/try "build/Starter.app/Contents/MacOS/Starter"
```

## Change the records

Records are in `Apps/StarterCore/Records.swift`. To add a column, add a field with a default to the type:

```swift
public var isPinned = false
```

and add a migration below the last one in `Records.migrations`:

```swift
migrator.registerMigration("4-pinned-projects") { db in
    try db.alter(table: Project.databaseTableName) { t in
        t.add(column: "isPinned", .boolean).notNull().defaults(to: false)
    }
}
```

- Never change a migration that people already have. Add the next one.
- The app and the helper both run the migrations, so both get the new version together.
- Before a new version changes how the records are stored, the app saves a copy of them in `Backups`.
- Table names that start with `shell_` belong to the boilerplate.
- Do not make `WITHOUT ROWID` tables. SQLite does not report changes to them, so pages would not update.

A record whose text people write in the editor is a `WrittenRecord`. `RecordEditor` shows any of these.

A new kind of record needs a type that is an `AppRecord`, a table in a migration, and a place in `Apps/Starter/Library.swift`. That file holds the lists on screen and handles undo. It knows projects and notes by name, so `list`, `show`, `reload`, `search` and `updateSpotlight` there each need the new type, as do `everything` and `texts` in `Records.swift`. Do not forget `texts`: at each start the app deletes photos older than a day that no text in it names.

## Large tables

`ShellData` is for synced data: many rows, read more than written. The chat can query them, and your own pages can too:

```swift
let result = try await warehouse.query("SELECT channel, sum(amount) FROM orders GROUP BY channel", limit: 100)
```

A query can only read. Statements that write, attach another file or read files are refused. AI tools are kept to less: see [AI tools](ai-tools.md#the-tools-for-data). The app has no page that imports files. Your own code can, with `warehouse.importFile(url, table: "orders")`: it takes CSV, JSON and Parquet and replaces the table with the same name.

## Export and delete

Settings, Data has both.

Export makes a folder with every record as JSON and CSV, one CSV per table, the photos, videos and sounds in notes and the files from chats. It never includes secrets.

Delete removes records, tables, photos, videos, sounds, backups, reports, the `Agent` folder, the copies of records that Quick Look and dragging made, and the app's Keychain items. Claude Code and Codex keep [their own copies of chats](security.md#ai-tools), which Delete does not reach. A licence key stays, so that a paid key is not lost and a trial does not start again.

When `warehouse.duckdb` is damaged, a backup and an export hold it as it is, under the name `warehouse.duckdb.damaged`. Restoring such a backup puts the records back and leaves no tables. A sync of each connection fills them again.

A photo, video or sound that no note names any more is deleted when the app starts, at the earliest a day after it was added.

A note that leaves the app as a file carries its photos, videos and sounds inside it. Those above 25 MB stay out, and the app says so.

A restore leaves the Keychain alone. The sign-in of a connection that is newer than the backup stays there, so that restoring “Before restoring a backup” brings the connection back signed in. Delete removes it.

The shell removes some of its own rows over time: it keeps the newest 500 jobs, and decided approvals for 30 days.
