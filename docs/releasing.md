# Releasing

`scripts/release` turns a commit into a signed app that opens without a warning on any Mac with macOS 26, a disk image for new people and an update for people who have the app. It never publishes by itself. That needs `--publish`.

Try it first. This needs no certificate, key or network, and lists what is still missing:

```
scripts/release --dry-run
```

## The first release

You need the Apple Developer Program (paid) and a web address that can serve files over https.

### 1. App.env

Set `APP_NAME`, `BUNDLE_ID`, `URL_SCHEME` and `COPYRIGHT`. Do not change the bundle id after people have the app: its data folder, Keychain items and updates all hang on it.

### 2. The certificate

Outside the App Store, macOS trusts a "Developer ID Application" certificate. Only the account holder can make one.

1. In Xcode, open Settings, Accounts, your team, Manage Certificates.
2. Add a "Developer ID Application" certificate.
3. Check that it is there: `security find-identity -v -p codesigning`

With more than one, set `TEAM_ID` in `App.env`, or `SIGN_IDENTITY` when you run the script. Export the certificate with its private key from Keychain Access and keep the file somewhere safe, not in this repo.

### 3. The notary profile

Apple scans every version before other Macs open it. Store the sign-in once, in your Keychain:

```
xcrun notarytool store-credentials my-notary --apple-id <your Apple Account> --team-id <team id>
```

It asks for an app-specific password, which you make at account.apple.com. Then set `NOTARY_PROFILE="my-notary"` in `App.env`. The name is not a secret.

### 4. The update key

Installed copies only accept updates signed with your key.

```
swift package resolve
scripts/release keys
```

The private half stays in your login Keychain. Put the public half, which the script prints, in `UPDATE_PUBLIC_KEY`.

Back the private half up now. If it is lost, people who have the app can never update it from inside the app again. This writes it to a file; move that file to a password manager and delete it:

```
"$(find .build/artifacts -path '*/bin/generate_keys')" --account <bundle id> -x ~/update-key
```

### 5. The feed

Any static file host works. Set `UPDATE_FEED_URL` to the full address of the feed, for example `https://example.com/downloads/appcast.xml`. The disk image and the update go in the same folder. Until this is set, the app says that it cannot check for updates.

Then set one of these:

- `PUBLISH_FOLDER`: a folder on this Mac, such as a checkout of your website. You push it yourself. It must exist before you run `scripts/release`. If it is missing, for example because its drive is not connected, the script stops.
- `PUBLISH_COMMAND`: a command that uploads the folder `$RELEASE_DIR`. It also gets `$RELEASE_FEED`, the file name of the feed, and `$RELEASE_VERSION`. Upload the feed last, so nobody is offered a file that is not there yet. Keep the single quotes.

```
PUBLISH_COMMAND='rsync -a --exclude "$RELEASE_FEED" "$RELEASE_DIR/" web:downloads/ && rsync -a "$RELEASE_DIR/$RELEASE_FEED" web:downloads/'
PUBLISH_COMMAND='aws s3 cp --recursive --exclude "$RELEASE_FEED" "$RELEASE_DIR" s3://bucket/downloads/ && aws s3 cp --cache-control no-cache "$RELEASE_DIR/$RELEASE_FEED" s3://bucket/downloads/'
```

Do not let the host cache the feed for long. Keep old update files: the feed still lists the last few.

### 6. Release

Commit everything, then:

```
scripts/release
```

It runs `scripts/check`, builds, signs, has Apple notarise the app and the disk image, and writes everything to `build/release/<version>`. Open the disk image on another Mac, or in a new user account. When it is right:

```
scripts/release --publish
git push origin v<version>
```

`--publish` uses the files you tried, as long as you are still on the same commit. Keep `build/release/<version>/dSYMs`: it makes crash reports of that version readable.

## The next release

1. Write what is new under `## Unreleased` in `CHANGELOG.md`. People read this before they install the update.
2. `scripts/release bump 0.2.0` sets the version and raises the build number.
3. Review, commit, then `scripts/release` and `scripts/release --publish`.

The feed lists versions by `BUILD`, so it has to go up every time. The script stops when the live feed already has that number.

An update that is out cannot be taken back. Publish a newer version that fixes it.

## Update the packages

Your app ships these packages, so their fixes reach people only when you update them.

- **Swift packages:** run `swift package update` and commit `Package.resolved`.
- **DuckDB:** change `VERSION` and `SHA256` together at the top of `scripts/setup`, then run it. DuckDB's release page on GitHub shows the checksum of `duckdb-shared-libs-osx-arm64.tar.gz`.
- **The text editor's packages:** run `bun add --exact <package>@<version>` in `web`, then `bun run build`. Commit `web/package.json`, `web/bun.lock` and `Sources/ShellEditor/Resources/editor`.

Run `scripts/check` after each one.

## Keychain with a provisioning profile

Without a profile, secrets go to the login Keychain. That works, and you can stop here. The data protection Keychain is stricter: only apps of your team can ask for the items. It needs a profile, or macOS refuses to start the app.

1. At developer.apple.com, register your bundle id.
2. Make a "Developer ID" profile for it, with your Developer ID certificate, and save it as `Resources/release.provisionprofile`.
3. For debug builds, make a "macOS App Development" profile and save it as `Resources/debug.provisionprofile`. It lists the Macs of your team, so Git ignores it.
4. Set `TEAM_ID` in `App.env`.

`scripts/build-app` adds the entitlements. Do this before the first release: secrets that a version without a profile has saved are not found afterwards, and people have to enter them again. The MCP helper never gets the Keychain group, so it cannot read those secrets itself.

## App Sandbox

`SANDBOX="yes"` in `App.env` builds with `Resources/App.sandbox.entitlements`: the sandbox, network connections, and only those files that people choose. Sparkle's helper services then stay in the app. Incoming connections are allowed because browser sign-in for some services answers on 127.0.0.1. Take `com.apple.security.network.server` out when your app has none of those.

It is off by default, because everything an app starts is inside its sandbox too. With it on:

- The chat cannot use Claude Code or Codex. They need your home folder, their own sign-in and your project files. Chat with an API key works, because the app makes those requests itself.
- The app cannot read your login shell, so it does not find command line tools.
- There is no MCP helper in the app. Claude Desktop and others would start it outside the sandbox, where it cannot reach the app's data. Settings, App Sandbox tells people why.
- The app cannot offer to move itself to Applications.
- A diagnostics file has no crash reports from macOS, because the app cannot read that folder. An app that asks for Full Disk Access also cannot see that people gave it.
- Data moves to `~/Library/Containers/<bundle id>`. Decide before the first release: a sandboxed version does not see the data of one that was not.
- A background engine talks over a socket in the data folder. Socket paths have a limit of 104 characters, and the container path is long. When the path is too long the app uses the temporary folder, which a sandboxed app has in the container too. Test this with your bundle id.

This is for apps you hand out yourself. The App Store does not allow Sparkle or its entry in the entitlements.

## Selling licences

Only for apps with the licence module.

```
scripts/licence keys
scripts/licence issue "Buyer name" --updates-until 2027-12-31
```

The first command makes the key pair and prints the line for `App.env`, or for the definition of a second app. The private key goes to `~/.config/<bundle id>/licence-private-key`, which only you can read. Back it up. Whoever has it can make licences. For a second app, put `SHELL_APP=<Name>` in front: its keys are those of its own definition.

When the trial has ended, or a key is no longer valid, the app opens with a sheet that asks for a key and offers only to quit. Quick Capture stops too. Shortcuts and the AI tools a person has connected still work. The data stays where it is. `--updates-until` limits which updates the app offers: a version released inside the period is still offered when a later one is out. It does not stop a newer version that the person installs by hand.

## Text and translations

`scripts/strings` collects all text into `Resources/Localizable.xcstrings`. Run it after changing text; `scripts/check` fails when you forget. To translate, open that file in Xcode, add a language and fill it in. The script never removes a translation.

## CI

`.github/workflows/check.yml` checks each pull request and each push to `main` on one of GitHub's Macs: the web pages, the app definitions, the build, the tests and the texts. A push that changes only guides or pictures is left out. The picture tests, and the tests that need Apple Intelligence, skip themselves there. In a private repo it uses paid Mac minutes, so delete it if you do not want that.

On a Mac of your own with macOS 26 or later and Xcode 27 or later, one command is the whole check:

```
scripts/check          # private data, scripts, types, tests, the app, its signature and its texts
scripts/check --full   # and a dry run of the release
```

It ends with an error when a step fails, and leaves a log of each step in `build/check`. Keep that folder as an artifact. It needs no secrets, so it is safe for pull requests from strangers. Cache `.build` and `Vendor` between runs to save the downloads.

To release from CI, use a machine that only trusted people can start jobs on:

- Import the certificate into a temporary Keychain: `security create-keychain`, `security import` with `-T /usr/bin/codesign`, `security set-key-partition-list`, `security list-keychains`.
- Store the notary profile in it with an App Store Connect API key: `xcrun notarytool store-credentials my-notary --key <file> --key-id <id> --issuer <id> --keychain <path>`, and make that Keychain the default one.
- Write the update key to a file only that job can read, and set `SPARKLE_KEY_FILE` to its path.
- Run `scripts/release --publish`, then delete the Keychain and the file.

## When it stops

| Message | What to do |
|---|---|
| Changes that are not committed | A release is always a commit. Commit or put them aside. |
| No "Developer ID Application" certificate | Step 2. An "Apple Development" certificate only works on your own Macs. |
| Apple refused the app | Read `build/release/<version>/notary-log.json`. Often a file inside the app is not signed. |
| The feed has no signed entry | `UPDATE_PUBLIC_KEY` does not belong to the key in your Keychain. |
| The live feed already has that build | Raise `BUILD`, or use `scripts/release bump`. |
