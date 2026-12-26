import ShellCore
import ShellEditor
import ShellTesting
import ShellUI
import SwiftUI
import UniformTypeIdentifiers

struct ListParts: View {
    @State private var editor = NotesEditorModel()
    @State private var note = EditorText("# Launch plan\n\nThe page goes live on **Monday**.\n\n- Check the links\n- Write the text\n\nAsk for a *second look* before [launch](https://example.com).")
    @State private var showsMarkdown = false
    @State private var code = "select month, amount\nfrom revenue\norder by month"

    var body: some View {
        ProjectsEntry()
        Entry(.notes, "Rich text that reads and writes Markdown. Type / for tables, sections and more. Command-B, Command-I and Command-K work. An app that gives it a folder can also add photos.") {
            Toggle("Show the Markdown", isOn: $showsMarkdown)
        } live: {
            HStack(spacing: 12) {
                NotesEditor(editor, id: "gallery", text: note) { note = $0; return true }.framed(height: 280)
                if showsMarkdown {
                    ScrollView { Text(verbatim: note.markdown).monospaced().textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12) }
                        .framed(height: 280)
                }
            }
        }
        Entry(.code, "Plain text for SQL, keys and commands. No smart quotes, no spelling marks.") { CodeField("SQL", text: $code).framed(height: 110) }
    }
}

private struct ProjectsEntry: View {
    struct Project: Identifiable, Hashable { let id: Int; var title: String, isDone: Bool }
    @Environment(WindowModel.self) private var window
    @State private var projects = Self.sample
    @State private var selection: Set<Int> = [1]
    private static let sample = ["Website", "Spring launch", "Price list", "Office move"].enumerated().map { Project(id: $0 + 1, title: $1, isDone: $0 == 3) }

    var body: some View {
        Entry(.listDetail, "Select with the arrow keys or by typing a name. Delete offers Undo, Space opens Quick Look, and a row drags out as a file.") {
            Picker("Items", selection: Binding(get: { projects.isEmpty }, set: { projects = $0 ? [] : Self.sample; selection = $0 ? [] : [1] })) {
                Text("Some").tag(false); Text("None").tag(true)
            }
            .pickerStyle(.segmented)
        } live: {
            Group {
                if projects.isEmpty {
                    EmptyState("No projects", symbol: "folder", actionTitle: "Bring Them Back") { projects = Self.sample; selection = [1] }
                } else {
                    ListDetailPage("gallery", label: "Projects", sections: sections, selection: $selection, file: file, onDelete: delete) { project in
                        Label(project.title, systemImage: project.isDone ? "checkmark.circle" : "folder")
                    } detail: { project in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(verbatim: project.title).font(.title2.bold())
                            Toggle("Done", isOn: Binding(get: { project.isDone }, set: { done in
                                if let i = projects.firstIndex(where: { $0.id == project.id }) { projects[i].isDone = done }
                            }))
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(20)
                    } menu: { ids in
                        Button("Delete", role: .destructive) { delete(ids) }.disabled(ids.isEmpty)
                    }
                }
            }
            .framed(height: 280)
        }
    }

    private var sections: [ListSection<Project>] {
        [ListSection("open", title: "Open", items: projects.filter { !$0.isDone }), ListSection("done", title: "Done", items: projects.filter(\.isDone))]
            .filter { !$0.items.isEmpty }
    }

    private var file: ItemFile<Project> {
        ItemFile(.plainText) { project in
            let url = URL.temporaryDirectory.appending(path: "\(project.title).txt")
            try Data("\(project.title)\n\(project.isDone ? "Done" : "Open")\n".utf8).write(to: url)
            return url
        }
    }

    private func delete(_ ids: Set<Int>) {
        let before = projects
        projects.removeAll { ids.contains($0.id) }
        selection = []
        window.toast = Toast(ids.count == 1 ? "Project deleted" : "\(ids.count) projects deleted", actionTitle: "Undo") { projects = before; selection = ids }
    }
}
