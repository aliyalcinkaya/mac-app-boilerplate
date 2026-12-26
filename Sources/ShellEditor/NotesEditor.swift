import ShellCore
import ShellWeb
import SwiftUI

/// A rich text editor for notes: styles, lists, links, photos, tables and sections, kept as Markdown and as the editor's own document.
/// One `NotesEditorModel` serves a whole page: it goes from note to note without loading the editor again.
///
/// `save` runs shortly after the person stops typing, and when the note leaves the screen. It says whether the text is saved. If not, the
/// editor keeps it and tries again. A `text` that somebody else changed meanwhile takes the place of the one on screen, as a step the
/// person can undo.
public struct NotesEditor: View {
    private struct Shown: Equatable { var id: String; var text: EditorText }
    private let editor: NotesEditorModel
    private let shown: Shown
    private let accent: Color
    private let save: (EditorText) -> Bool

    public init(_ editor: NotesEditorModel, id: String, text: EditorText, accent: Color = .accentColor, save: @escaping (EditorText) -> Bool) {
        self.editor = editor; shown = Shown(id: id, text: text); self.accent = accent; self.save = save
    }

    public var body: some View {
        WebPanel(editor.panel, accent: accent)
            .onChange(of: shown, initial: true) { editor.show(shown.id, shown.text, save: save) }
            .onDisappear { Task { await editor.flush() } }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
                if let window = note.object as? NSWindow, window === editor.panel.window { Task { await editor.flush() } }
            }
    }
}
