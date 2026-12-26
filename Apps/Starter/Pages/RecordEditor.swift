import AppKit
import ShellCore
import ShellEditor
import ShellUI
import StarterCore
import SwiftUI

/// The editor for one record's text. Says so when an AI tool replaced the text, and can bring the old one back.
struct RecordEditor<T: WrittenRecord>: View {
    @Environment(AppModel.self) private var model
    @Environment(Library.self) private var library
    @Environment(WindowModel.self) private var window
    let editor: NotesEditorModel
    let record: T

    var body: some View {
        VStack(spacing: 0) {
            if let replaced = record.replaced {
                HStack {
                    Label("An AI tool replaced this text.", systemImage: "sparkle")
                    Spacer()
                    Button("Restore Previous Text") { decide("Restore Previous Text") { $0.written = replaced.text } }
                    Button("Keep This Text") { decide("Keep This Text") { _ in } }
                }
                .controlSize(.small)
                .padding(.horizontal, 20)
                .padding(.vertical, 8)
                .accessibilityElement(children: .contain)
            }
            NotesEditor(editor, id: record.id, text: record.written, accent: model.accentColor) { [library, window, id = record.id] text in
                library.type(text, in: id, T.self, window)
            }
        }
        .onChange(of: record.id, initial: true) {
            let scheme = model.identity.urlScheme
            editor.links = NotesEditorModel.Links(scheme: scheme, find: { [library, id = record.id] in library.linkTargets($0, besides: id, scheme: scheme) }, open: { [model] in model.open($0) })
        }
        // A new note is there to be written.
        .onAppear { if T.self == Note.self, record.written.markdown.isEmpty, -record.createdAt.timeIntervalSinceNow < 5 { editor.focus() } }
    }

    private func decide(_ name: LocalizedStringResource, _ change: @escaping (inout T) -> Void) {
        Task {
            await editor.flush()
            guard var record = library.current(record) else { return }
            change(&record)
            record.replaced = nil; record.updatedAt = .now
            library.change(saving: [record], name, in: window)
        }
    }
}

/// Saves the note on screen as a file. Also answers File > Export Page….
struct ExportNoteMenu: View {
    @Environment(WindowModel.self) private var window
    let editor: NotesEditorModel
    let name: String

    var body: some View {
        Menu {
            ForEach(NoteFormat.allCases) { format in Button("Export as \(format.rawValue)…") { save(format) } }
        } label: {
            Label { Text("Export") } icon: { Image(systemName: "arrow.down.document").frame(width: 16, height: 16) }
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Export")
        .exportCommand { save(.pdf) }
    }

    private func save(_ format: NoteFormat) {
        Task {
            guard let file = await SavePanel.file(String(name.replacing(/[\/:]/, with: "-").prefix(80)), format.type, in: window.window) else { return }
            do {
                let left = try await editor.write(format, title: name, to: file)
                let place = file.deletingLastPathComponent().lastPathComponent
                window.toast = Toast(left == 0 ? String(localized: "Saved to \(place)") : String(localized: "Saved to \(place). Videos over 25 MB are not in the file."), actionTitle: "Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([file])
                }
            } catch { window.toast = Toast(ShellError.wrap(error).message) }
        }
    }
}
