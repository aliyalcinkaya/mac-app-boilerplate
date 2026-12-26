import AppIntents
import CoreSpotlight
import ShellCore
import ShellUI
import StarterCore

// Shortcuts, Siri and Spotlight. macOS runs these inside the app, so they use its own library and windows.

// The person starts them, so they do not show the approval card that an AI's changes wait for. An intent that deletes something must call
// `requestConfirmation` first.

// MARK: What Siri knows

struct ProjectEntity: IndexedEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Project"
    static let defaultQuery = ProjectQuery()
    let id: String
    @Property(title: "Title") var name: String
    @Property(title: "Status") var status: StatusChoice
    @Property(title: "Due") var due: Date?
    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(status.localizedStringResource)", image: .init(systemName: Project.symbol))
    }

    init(_ project: Project) {
        id = project.id
        name = project.name; status = StatusChoice(project.status); due = project.due.flatMap(Date.init(day:))
    }
}

struct NoteEntity: IndexedEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Note"
    static let defaultQuery = NoteQuery()
    let id: String
    @Property(title: "Name") var name: String
    @Property(title: "Text") var text: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", image: .init(systemName: Note.symbol)) }

    init(_ note: Note) {
        id = note.id
        name = note.name; text = note.text
    }
}

enum StatusChoice: String, AppEnum {
    case active, waiting, done
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Status"
    static let caseDisplayRepresentations: [StatusChoice: DisplayRepresentation] = [.active: "Active", .waiting: "Waiting on you", .done: "Done"]
    init(_ status: Project.Status) { self = switch status { case .active: .active; case .waiting: .waiting; case .done: .done } }
    var status: Project.Status { switch self { case .active: .active; case .waiting: .waiting; case .done: .done } }
}

struct ProjectQuery: EntityStringQuery {
    @Dependency var library: Library
    @MainActor func entities(for ids: [String]) async throws -> [ProjectEntity] { try await library.ready().projects.filter { ids.contains($0.id) }.map(ProjectEntity.init) }
    @MainActor func entities(matching text: String) async throws -> [ProjectEntity] { try await library.ready().projects.matching(text).prefix(50).map(ProjectEntity.init) }
    @MainActor func suggestedEntities() async throws -> [ProjectEntity] { try await library.ready().projects.filter { $0.status != .done }.prefix(20).map(ProjectEntity.init) }
}

struct NoteQuery: EntityStringQuery {
    @Dependency var library: Library
    @MainActor func entities(for ids: [String]) async throws -> [NoteEntity] { try await library.ready().notes.filter { ids.contains($0.id) }.map(NoteEntity.init) }
    @MainActor func entities(matching text: String) async throws -> [NoteEntity] { try await library.ready().notes.matching(text).prefix(50).map(NoteEntity.init) }
    @MainActor func suggestedEntities() async throws -> [NoteEntity] { try await library.ready().notes.prefix(20).map(NoteEntity.init) }
}

private extension Library {
    /// macOS may ask right after it started the app, before the records are read.
    func ready() async throws -> Library {
        if !isLoaded { await reload() }
        if let loadError { throw loadError }
        return self
    }
}

/// Ties a Spotlight result to its record. The result keeps its id, so nothing is listed twice.
nonisolated func connectToEntity(_ item: CSSearchableItem, _ result: SearchResult) {
    guard let id = result.route.item else { return }
    // The result holds the name only; the queries above read the rest when it is needed.
    switch result.route.page {
    case Project.page: item.associateAppEntity(ProjectEntity(Project(id: id, title: result.title)))
    case Note.page: item.associateAppEntity(NoteEntity(Note(id: id, text: result.title)))
    default: break
    }
}

// MARK: Open, find, change

struct OpenProjectIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Project"
    @Parameter(title: "Project") var target: ProjectEntity
    @Dependency var app: AppModel
    @MainActor func perform() async throws -> some IntentResult { app.openRoute?(Route(Project.page, item: target.id), false); return .result() }
}

struct OpenNoteIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Note"
    @Parameter(title: "Note") var target: NoteEntity
    @Dependency var app: AppModel
    @MainActor func perform() async throws -> some IntentResult { app.openRoute?(Route(Note.page, item: target.id), false); return .result() }
}

struct FindProjectsIntent: AppIntent {
    static let title: LocalizedStringResource = "Find Projects"
    static let description = IntentDescription("Gives the projects that contain some words, newest first.")
    @Parameter(title: "Words") var words: String?
    @Parameter(title: "Status") var status: StatusChoice?
    @Dependency var library: Library
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[ProjectEntity]> {
        .result(value: try await library.ready().projects.matching(words ?? "").filter { status == nil || $0.status == status?.status }.map(ProjectEntity.init))
    }
}

struct FindNotesIntent: AppIntent {
    static let title: LocalizedStringResource = "Find Notes"
    static let description = IntentDescription("Gives the notes that contain some words, newest first.")
    @Parameter(title: "Words") var words: String?
    @Dependency var library: Library
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[NoteEntity]> {
        .result(value: try await library.ready().notes.matching(words ?? "").map(NoteEntity.init))
    }
}

struct ChangeProjectStatusIntent: AppIntent {
    static let title: LocalizedStringResource = "Change Project Status"
    static let description = IntentDescription("Marks a project as active, waiting or done.")
    @Parameter(title: "Project") var project: ProjectEntity
    @Parameter(title: "Status") var status: StatusChoice
    @Dependency var library: Library
    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        guard var record = try await library.ready().projects.first(where: { $0.id == project.id }) else { throw ShellError(.notFound, String(localized: "The project is not there any more.")) }
        record.status = status.status; record.updatedAt = .now
        guard library.change(saving: [record], "Change Status", in: nil) else { throw ShellError(.failed, String(localized: "The project could not be saved.")) }
        return .result(dialog: "“\(record.name)” is now: \(record.status.title)")
    }
}

struct SummarizeNoteIntent: AppIntent {
    static let title: LocalizedStringResource = "Summarize Note"
    static let description = IntentDescription("Gives a short summary of a note. The note does not change.")
    @Parameter(title: "Note") var note: NoteEntity
    @Dependency var library: Library
    @Dependency var app: AppModel
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        guard let record = try await library.ready().notes.first(where: { $0.id == note.id }) else { throw ShellError(.notFound, String(localized: "The note is not there any more.")) }
        guard let assistant = app.textAssistant else {
            throw ShellError(.unavailable, String(localized: "Summaries are switched off."), recovery: String(localized: "Switch them on in the app’s settings, under AI."))
        }
        let summary = try await assistant.summary(of: record.text)
        return .result(value: summary.markdown, dialog: "\(summary.gist)")
    }
}

// MARK: Add, and open a page

struct CreateProjectIntent: AppIntent {
    static let title: LocalizedStringResource = "Create Project"
    static let description = IntentDescription("Adds a project.")
    @Parameter(title: "Title") var name: String
    @Parameter(title: "Notes") var notes: String?
    @Dependency var library: Library

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        guard library.change(saving: [Project(title: name, notes: notes ?? "")], "New Project", in: nil) else { throw ShellError(.failed, String(localized: "The project could not be saved.")) }
        return .result(dialog: "Added the project “\(name)”.")
    }
}

struct CreateNoteIntent: AppIntent {
    static let title: LocalizedStringResource = "Create Note"
    static let description = IntentDescription("Saves text as a new note.")
    @Parameter(title: "Text", inputOptions: String.IntentInputOptions(multiline: true)) var text: String
    @Dependency var library: Library

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        guard library.change(saving: [Note(text: text)], "New Note", in: nil) else { throw ShellError(.failed, String(localized: "The note could not be saved.")) }
        return .result(dialog: "Saved the note.")
    }
}

enum PageChoice: String, AppEnum {
    case home, chat, projects, notes, integrations, settings
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Page"
    static let caseDisplayRepresentations: [PageChoice: DisplayRepresentation] = [
        .home: "Home", .chat: "Chat", .projects: "Projects", .notes: "Notes", .integrations: "Integrations", .settings: "Settings",
    ]
}

struct OpenPageIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Page"
    static let description = IntentDescription("Opens the app on one of its pages.")
    static let supportedModes: IntentModes = .foreground
    @Parameter(title: "Page") var page: PageChoice
    @Dependency var app: AppModel

    @MainActor func perform() async throws -> some IntentResult {
        app.openRoute?(Route(page.rawValue), false)
        return .result()
    }
}

struct StarterShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: CreateProjectIntent(), phrases: ["Create a project in \(.applicationName)", "New \(.applicationName) project"],
                    shortTitle: "Create Project", systemImageName: "folder.badge.plus")
        AppShortcut(intent: CreateNoteIntent(), phrases: ["Create a note in \(.applicationName)", "New \(.applicationName) note"],
                    shortTitle: "Create Note", systemImageName: "square.and.pencil")
        AppShortcut(intent: SummarizeNoteIntent(), phrases: ["Summarize a note in \(.applicationName)", "Summarize \(\.$note) in \(.applicationName)"],
                    shortTitle: "Summarize Note", systemImageName: "text.line.3.summary")
        AppShortcut(intent: OpenPageIntent(), phrases: ["Open \(\.$page) in \(.applicationName)", "Open a page in \(.applicationName)"],
                    shortTitle: "Open Page", systemImageName: "macwindow")
    }
}
