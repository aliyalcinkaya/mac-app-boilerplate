import AppIntents
import ShellCore
import ShellEditor
import ShellUI
import StarterCore
import SwiftUI

struct NotesPage: View {
    @Environment(Library.self) private var library
    @Environment(WindowModel.self) private var window
    @State private var editor: NotesEditorModel

    init(photos: PhotoFolder) { _editor = State(initialValue: NotesEditorModel(photos: photos)) }

    var body: some View {
        RecordList(label: "Notes", sections: [ListSection("notes", items: library.notes)], newTitle: "New Note",
                   emptyTitle: "No notes yet", emptyMessage: "Write one, or drop a Markdown or text file here.") { note in
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: note.name).lineLimit(1)
                Text(note.updatedAt.formatted(.relative(presentation: .named))).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            .appEntityIdentifier(EntityIdentifier(for: NoteEntity.self, identifier: note.id))
        } detail: { note in
            RecordEditor(editor: editor, record: note)
                // For “this note” in Siri.
                .appEntityIdentifier(EntityIdentifier(for: NoteEntity.self, identifier: note.id))
        } menu: { _ in EmptyView() } actions: { note in
            SummaryButton(note.text) { summary in
                Task {
                    // The note as it is now, with what was typed a moment ago, not as it was when the summary began.
                    await editor.flush()
                    guard var note = library.current(note) else { return }
                    note.written = EditorText(Note.inserting(summary.markdown, into: note.text)); note.updatedAt = .now
                    library.change(saving: [note], "Insert Summary", in: window)
                }
            }
            ExportNoteMenu(editor: editor, name: note.name)
        }
    }
}
