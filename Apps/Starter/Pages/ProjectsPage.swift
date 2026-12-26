import AppIntents
import ShellCore
import ShellEditor
import ShellUI
import StarterCore
import SwiftUI

struct ProjectsPage: View {
    @Environment(Library.self) private var library
    @Environment(WindowModel.self) private var window
    @State private var editor: NotesEditorModel

    init(photos: PhotoFolder) { _editor = State(initialValue: NotesEditorModel(label: "Notes", photos: photos)) }

    var body: some View {
        let done = library.projects.filter { $0.status == .done }, open = library.projects.filter { $0.status != .done }
        RecordList(label: "Projects", sections: [ListSection("open", title: String(localized: "Active"), items: open), ListSection("done", title: String(localized: "Done"), items: done)]
                       .filter { !$0.items.isEmpty },
                   newTitle: "New Project", emptyTitle: "No projects yet", emptyMessage: "Create one, or drop a Markdown file here.") { project in
            HStack {
                Label { Text(verbatim: project.name).lineLimit(1) } icon: { Image(systemName: Project.symbol) }
                Spacer(minLength: 4)
                if project.status == .waiting { Image(systemName: "clock").foregroundStyle(.orange).help(project.status.title).accessibilityLabel(project.status.title) }
            }
            .appEntityIdentifier(EntityIdentifier(for: ProjectEntity.self, identifier: project.id))
        } detail: {
            ProjectDetail(project: $0, editor: editor).appEntityIdentifier(EntityIdentifier(for: ProjectEntity.self, identifier: $0.id))
        } menu: { projects in
            Menu("Status") {
                ForEach(Project.Status.allCases, id: \.self) { status in Button(status.title) { set(status, projects) } }
            }
        } actions: { _ in EmptyView() }
    }

    private func set(_ status: Project.Status, _ projects: [Project]) {
        let changed = projects.compactMap { library.current($0) }.map { var project = $0; project.status = status; project.updatedAt = .now; return project }
        library.change(saving: changed, "Change Status", in: window)
    }
}

private struct ProjectDetail: View {
    @Environment(Library.self) private var library
    @Environment(WindowModel.self) private var window
    let project: Project
    let editor: NotesEditorModel
    @FocusState private var editsTitle: Bool
    @State private var beforeTyping: Project?

    var body: some View {
        VStack(spacing: 0) {
            // Only as high as its fields. The notes take the rest, and scroll by themselves.
            fields.scrollDisabled(true).fixedSize(horizontal: false, vertical: true)
            Divider()
            RecordEditor(editor: editor, record: project)
        }
        .onAppear { if project.title.isEmpty, project.notes.isEmpty { editsTitle = true } }
        .onDisappear(perform: finishTitle)
    }

    private var fields: some View {
        Form {
            Section {
                TextField("Title", text: typed(\.title), prompt: Text("Untitled project"))
                    .focused($editsTitle)
                    .onChange(of: editsTitle) {
                        if editsTitle { beforeTyping = project } else { finishTitle() }
                    }
                Picker("Status", selection: chosen(\.status, "Change Status")) {
                    ForEach(Project.Status.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
                }
                Toggle("Due date", isOn: Binding(get: { project.due != nil }, set: { on in
                    set(\.due, on ? Calendar.current.date(byAdding: .day, value: 7, to: .now)?.day : nil, "Change Due Date")
                }))
                if let due = project.due {
                    DatePicker("Due", selection: Binding(get: { Date(day: due) ?? .now }, set: { set(\.due, $0.day, "Change Due Date") }), displayedComponents: .date)
                }
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }

    private func finishTitle() {
        if let beforeTyping { library.finishTyping(\.title, since: beforeTyping, "Rename Project", in: window) }
        beforeTyping = nil
    }

    /// Saves every keystroke.
    private func typed(_ key: WritableKeyPath<Project, String>) -> Binding<String> {
        Binding(get: { project[keyPath: key] }, set: { text in
            guard project[keyPath: key] != text, var project = library.current(project) else { return }
            project[keyPath: key] = text
            library.type(project, in: window)
        })
    }

    /// Saves a choice as one step that can be undone.
    private func chosen<Value: Equatable>(_ key: WritableKeyPath<Project, Value>, _ name: LocalizedStringResource) -> Binding<Value> {
        Binding(get: { project[keyPath: key] }, set: { set(key, $0, name) })
    }

    private func set<Value: Equatable>(_ key: WritableKeyPath<Project, Value>, _ value: Value, _ name: LocalizedStringResource) {
        guard project[keyPath: key] != value, var project = library.current(project) else { return }
        project[keyPath: key] = value; project.updatedAt = .now
        library.change(saving: [project], name, in: window)
    }
}
