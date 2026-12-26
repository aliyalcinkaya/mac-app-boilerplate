# Translations

All text is in one file, `Resources/Localizable.xcstrings`. Text in code is English and is also the key.

```
scripts/strings           # add new text from the code, keep the translations
scripts/strings --check   # change nothing, and fail when something is missing
```

Run the first after you change text. `scripts/check` runs the second.

## Add a language

1. Run `scripts/strings`.
2. Open `Resources/Localizable.xcstrings` in Xcode and add the language with the plus button.
3. Translate. Xcode marks what is missing.
4. Build with `scripts/build-app`. The app shows the language when it is first in System Settings, General, Language & Region.

The repo comes with English only.

## Write text that can be translated

- SwiftUI text such as `Text("Projects")` and the titles of pages and commands are picked up by themselves.
- Anywhere else, use `String(localized: "Projects")`.
- Put the whole sentence in one string. Do not join parts.
- For counts, use `^[\(count) table](inflect: true)`, as `HomePage.swift` does.
- Text from data, such as a project's name, is `Text(verbatim: name)`.
- Tool descriptions and errors that only a model reads stay in English.
