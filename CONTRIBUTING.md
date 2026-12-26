# Contributing

Thank you for helping. Small, complete changes are the easiest to review.

1. For anything larger than a fix, open an issue first and say what you want to change and why.
2. Read [AGENTS.md](AGENTS.md). Its rules hold for people as well.
3. Add or change a test when behaviour changes. [Testing](docs/testing.md) says how to run them.
4. Update the page in `docs/` that describes what you changed. Try every command and code sample in it.
5. Add a line under `## Unreleased` in `CHANGELOG.md` when people who use the app will notice. Make that heading when it is not there.
6. Run `scripts/check`. It must end with "All checks passed."

For a change to the interface, add a picture from before and one from after to the pull request. `scripts/build-app preview` and `scripts/build-app gallery` give you apps with sample records to take them from.

Do not put names, email addresses, keys or customer data in code, tests, sample records or pictures.

A new package needs a good reason: every app made from this repo has to ship it. Explain in the issue why Apple's own frameworks are not enough. Add its licence to `docs/licences` and `NOTICE`.

What you contribute is under the Apache License 2.0, like the rest of the repo.
