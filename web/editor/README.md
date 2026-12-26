# Text editor

One page with one Lexical editor that shows one document at a time. The app shows it with `WebPanel` from `ShellWeb`. Storing, choosing files and opening links are the app's own.

```sh
cd web
bun install
bun test editor          # tests
bun run build editor     # writes Sources/ShellEditor/Resources/editor
```

The tests read what the editor writes with a second Markdown parser, `markdown-it`. It is not in the page.

Only people who change the editor need bun. The built files are part of the repository.

- `index.tsx` joins the page to the app. `protocol.ts` has the type of every message.
- `session.ts` loads a document and reports what changes. `history.ts` keeps undo.
- `markdown/` reads and writes Markdown and HTML. It needs no page and no editor.
- `blocks/` has sections, callouts, photos, videos, pasting and what happens while typing. `table/` has tables and their charts.
- `tools/` has the toolbar, the `/` and `[[` menus, links and find. `ui/` has the menus they share.
- `texts.json` has every text. The app can replace each one.
- Colors come from `../shared/theme.css`, which follows the app's theme and accent color.

## Rules

- A note is kept twice: as `document`, which has everything, and as `markdown`, which other apps can read. Column kinds, colors, widths and text sizes are only in `document`.
- `load` uses `document` while it says the same as `markdown`. When somebody has changed the Markdown, the Markdown counts. In the note on screen, blocks that still say the same keep what only `document` has.
- Markdown the editor has no block for shows as written, in a block marked "Markdown, kept as written". Nothing is lost, and blocks nobody touches keep their spelling.
- Opening a document never reports a change.
- Neither side's text is lost when the app sends a newer version of the note on screen, with `load` and the same `id`:
  - Typing that was not reported yet is reported first, as `changed`.
  - The newer version then takes its place. The typed text is one Undo away.
  - When the page has reported anything for this note before, or keeps something that the newer Markdown cannot say, it now sends `changed` with the newer version. So the last `changed` is always what is on screen. Store it like any other.
  - A `load` that only repeats the last `changed` does nothing, also when the person has typed on since.
- Line ends stay as they are. A file that mixes both kinds gets the more common one when somebody changes it.
- A table that is opened or pasted has up to 20 columns, 500 rows, 500 letters in a heading and 5000 in a cell. The + buttons, and pasting into cells, stop at 12 columns and 100 rows. A larger one, or one with a row longer than its heading, shows as Markdown, kept as written. Pasting a larger one changes nothing and says why.
- A changed block is written so that other apps read the same. Line breaks that others show are written with a backslash, in the whole block. The title of a section is HTML, so its formatting is written with tags such as `<b>`. A picture or a tag between words keeps its spelling when it was in the file; one that a person types is text.
- Tables and photos stand on their own. When they are pasted inside a link, a list, a heading or a quote, they go below it. The paragraphs and lists in a pasted quote become its lines, and the title of a section is always one line of writing.
- After `ready`, also after a crash, the app sends `configure` and `load` again. Undo steps do not survive a crash.
- The page never asks the network for anything. A picture on a web page shows as a card with its address, and so does a video on YouTube, Vimeo or Loom, which the app plays.
- Photos, films and sounds are all written as `![name](address)`. The ending of the file says which it is.
- A chart is a table with `<!-- chart: bar -->` right above it, or `line`, `area` or `pie`. The first column has the names, and each column of numbers is a series. A comment with anything else in it is kept as written.
- A callout is a quote whose first line is `[!NOTE]`, `[!TIP]`, `[!IMPORTANT]`, `[!WARNING]` or `[!CAUTION]`.
- A highlight is written as `<mark>`, which other apps show too. Typing `==word==` makes one, but `==` in a note that comes from elsewhere is text, because most apps do not know it.

## From the app

| Message | Payload | |
|---|---|---|
| `configure` | `texts, label, placeholder, language, toolbar, photos, links` | All optional. What is left out stays. Send it before the first `load`. `toolbar` and `photos` are on unless they are `false`. `links` is the scheme of the app's own addresses, and turns the `[[` menu on. |
| `load` | `id, markdown, document, editable` | A new `id` starts without undo steps. The same `id` puts a newer version in place, as a change that can be undone. See the rules above. Can be written in unless `editable` is `false`; the same `id` keeps what it had. |
| `editable` | `true` or `false` | |
| `command` | `name, value` | See below. |
| `flush` | `request` | Sends `changed` now if there is anything, then `flushed`. Use it before closing. |
| `export` | `request, format` | `format` is `html`. Answered by `exported`. |

Commands: `undo`, `redo`, `bold`, `italic`, `underline`, `strikethrough`, `highlight`, `code`, `link`, `selectAll`, `moveUp`, `moveDown`, `find`, `findNext`, `findPrevious`, `useSelectionForFind`, `closeFind`, `focus` (`start`, `end` or nothing), `style` (`paragraph`, `h1`, `h2`, `h3`, `quote`, `code`, `bullet`, `number`, `check`, or a callout such as `note`), `insert` (`table`, `chart`, `toggle`, `divider`, `photo`, `video`) and `textSize` (`16px`, or empty for the standard size).

## To the app

| Message | Payload | |
|---|---|---|
| `ready` | `version` | |
| `changed` | `id, revision, document, markdown` | A moment after the last change, before another document shows, and after a newer version of the same one, unless that one could not be read. Store both. `revision` starts at 1 for each `load` of a new `id`. |
| `state` | `id, canUndo, canRedo, bold, italic, underline, strikethrough, highlight, code, link, style, textSize, hasSelection, isEmpty, place` | For menus and buttons. `place` is `text`, or `cell` or `field` while somebody writes in one: Undo is then the web view's own. |
| `openLink` | `url` | As written in the document. Check it before opening: it can be anything. |
| `findLinks` | `query` | What was typed after `[[`. Answer with a list of `{ url, title, detail }`, the best first. |
| `playVideo` | `url, name` | The address of the site's own player. Check it before opening: it comes from the document. |
| `pickPhotos` | `kind` | `photo`, or `video` for films and sounds. Answer with a list of `{ src, alt }`, empty when the person chose none. An answer that comes after another note was opened is not used, and the person is told. |
| `saveFiles` | `from, names` | Films and sounds that were dropped (`drop`) or pasted (`paste`). They are too large to send, so find them on the pasteboard by their names. Answer like `pickPhotos`. |
| `savePhoto` | `type, name, data` | `data` is base64. Answer with `{ src, alt }`. `src` is what the document keeps, such as `files/photo.png`. A late answer is not used, as above. |
| `flushed` | `request` | |
| `exported` | `request, html` | The body only, without styles. |
| `problem` | `kind, message` | `kind` is `document` when a stored document could not be read, and `page` for a fault in the page. A document that comes without Markdown and cannot be read stays read only. |
