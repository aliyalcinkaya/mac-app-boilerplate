import Foundation
import ShellCore
import UniformTypeIdentifiers

/// What a note can be saved as. Each file is complete on its own, with its photos, films and sounds. Only a very large film is left out.
public nonisolated enum NoteFormat: String, CaseIterable, Sendable, Identifiable {
    case pdf = "PDF", html = "HTML", markdown = "Markdown"
    public var id: Self { self }
    public var type: UTType { switch self { case .pdf: .pdf; case .html: .html; case .markdown: UTType(filenameExtension: "md") ?? .plainText } }
}

public extension NotesEditorModel {
    /// Writes the note on screen to a file. The answer is how many films were too large for it.
    @discardableResult func write(_ format: NoteFormat, title: String, to file: URL) async throws -> Int {
        await flush()
        switch format {
        case .pdf: try await panel.writePDF(to: file)
        case .markdown: try Data(complete(text.markdown).utf8).write(to: file, options: .atomic)
        case .html: try Data(Self.page(title, complete(try await html())).utf8).write(to: file, options: .atomic)
        }
        // Paper holds no film at all.
        return format == .pdf ? 0 : photos?.leftOut(of: text.markdown) ?? 0
    }

    private func complete(_ text: String) -> String { photos?.embedding(text) ?? text }

    /// The colors of ShellCharts, as in web/shared/theme.css.
    private static let chartColors = """
        --chart-1: light-dark(#257de0, #338ced); --chart-2: light-dark(#f47230, #e76624); --chart-3: light-dark(#00b894, #00a888); --chart-4: light-dark(#f2a600, #d28e05); \
        --chart-5: light-dark(#ee7fac, #e24d8b); --chart-6: light-dark(#008a17, #0aac23); --chart-7: light-dark(#6a4ce2, #9887ef); --chart-8: light-dark(#ec4647, #eb6263);
        """

    private static func page(_ title: String, _ body: String) -> String {
        let title = title.replacing("&", with: "&amp;").replacing("<", with: "&lt;")
        return """
            <!doctype html>
            <html lang="\(Bundle.main.preferredLocalizations.first ?? "en")">
            <head>
            <meta charset="utf-8">
            <meta name="viewport" content="width=device-width">
            <title>\(title)</title>
            <style>
            :root { color-scheme: light dark; \(chartColors) }
            body { max-width: 44em; margin: 3em auto; padding: 0 1.5em; font: 16px/1.6 system-ui, sans-serif; }
            img, video { max-width: 100%; border-radius: 6px; }
            figure { margin: 1.2em 0; }
            figure svg { max-width: 100%; height: auto; }
            figcaption, summary { color: #888; font-size: 0.9em; }
            table { border-collapse: collapse; }
            th, td { padding: 0.35em 0.7em; border: 1px solid #8886; text-align: left; vertical-align: top; }
            blockquote { margin-left: 0; padding-left: 1em; border-left: 3px solid #8886; }
            pre { padding: 0.8em 1em; border-radius: 6px; background: #8882; overflow-x: auto; }
            code { font-family: ui-monospace, monospace; font-size: 0.9em; }
            ul.checks { padding-left: 0; list-style: none; }
            </style>
            </head>
            <body>
            \(body)
            </body>
            </html>

            """
    }
}
