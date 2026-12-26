# Security policy

## Reporting a problem

Please do not open a public issue for a security problem. On this repo's GitHub page, open the Security tab and choose "Report a vulnerability". Only the maintainers can read it.

Say which version or commit you used, what you did and what happened. Leave real keys, tokens and personal data out of the report.

## Supported versions

Fixes go to the `main` branch.

If you made an app from this repo, you publish the fix for your own app. Watch this repo for security changes, and copy them over: the folders in `Sources`, the `Tests/Shell...` folders, `web`, `Package.resolved`, `scripts/setup`, `docs/licences` and `NOTICE`. Take over changed package versions in `Package.swift` by hand, because that file has your app's name in it. Then run `scripts/setup` and `scripts/check`. [Update the packages](docs/releasing.md#update-the-packages) says how to update a package yourself.

## What the app protects, and what it does not

See [docs/security.md](docs/security.md).
