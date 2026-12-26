import AppKit
import Foundation
import ShellCore
import ShellEditor
import ShellIntegrations
import ShellTesting
import ShellUI
import StarterCore
import Testing
@testable import Starter

/// The app's records with a real store and a window's undo stack.
@MainActor struct StarterTests {
    let core: AppCore
    let library: Library
    let model = WindowModel()
    let window = NSWindow()
    private var undo: UndoManager { model.undoManager! }

    init() async throws {
        core = try AppCore(environment: ["SHELL_DATA_DIR": FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).path])
        library = Library(records: core.records, warehouse: core.warehouse, photos: PhotoFolder(core.paths.files), spotlight: nil)
        model.window = window
        undo.groupsByEvent = false
        await library.reload()
    }

    /// One click or key press.
    private func act(_ work: () -> Void) { undo.beginUndoGrouping(); work(); undo.endUndoGrouping() }
    private func project(_ id: String) -> Project? { library.projects.first { $0.id == id } }

    @Test func undoTakesBackOnlyTheFieldThatChanged() async throws {
        var project = Project(title: "Website", notes: "Old")
        let id = project.id
        act { library.change(saving: [project], "New Project", in: model) }
        project.status = .done
        act { library.change(saving: [project], "Change Status", in: model) }
        // What an approved tool call does, from another process.
        project.notes = "From an AI tool"; project.due = "2026-12-31"
        try core.records.save(project)
        await library.reload()
        undo.undo()
        #expect(self.project(id)?.status == .active)
        #expect(self.project(id)?.notes == "From an AI tool" && self.project(id)?.due == "2026-12-31")
        undo.redo()
        #expect(self.project(id)?.status == .done && self.project(id)?.notes == "From an AI tool")
        undo.undo(); undo.undo()
        #expect(library.projects.isEmpty)
        undo.redo()
        #expect(self.project(id)?.notes == "From an AI tool")
    }

    @Test func undoRemovesAFieldThatWasEmpty() {
        var project = Project(title: "Website")
        library.change(saving: [project], "New Project", in: nil)
        project.due = "2026-12-31"
        act { library.change(saving: [project], "Change Due Date", in: model) }
        undo.undo()
        #expect(self.project(project.id)?.due == nil && self.project(project.id)?.title == "Website")
    }

    @Test func undoOfARenameKeepsTheNotes() {
        let before = Project(title: "Website", notes: "Old")
        library.change(saving: [before], "New Project", in: nil)
        var typed = before
        typed.title = "New website"; typed.notes = "New"
        library.type(typed, in: model)
        act { library.finishTyping(\.title, since: before, "Rename Project", in: model) }
        undo.undo()
        #expect(project(before.id)?.title == "Website" && project(before.id)?.notes == "New")
    }

    /// The list shows what the helper saved a moment later. A change made before that keeps it.
    @Test func aChangeKeepsWhatAnAIToolSavedMeanwhile() throws {
        let id = "p"
        library.change(saving: [Project(id: id, title: "Website", notes: "Old")], "New Project", in: nil)
        _ = try core.records.change(id, Project.self) { $0.notes = "From an AI tool" }
        var project = try #require(self.project(id))
        #expect(project.notes == "Old")
        project.title = "New website"
        library.type(project, in: model)
        #expect(self.project(id)?.title == "New website" && self.project(id)?.notes == "From an AI tool")

        _ = try core.records.change(id, Project.self) { $0.due = "2026-12-31" }
        project = try #require(self.project(id))
        project.status = .done
        act { library.change(saving: [project], "Change Status", in: model) }
        undo.undo()
        let saved = try core.records.find(id, Project.self)
        #expect(saved?.title == "New website" && saved?.status == .active && saved?.notes == "From an AI tool" && saved?.due == "2026-12-31")
    }

    /// Delete all my data removes this folder, and another app made from this code has its own notes there.
    @Test func eachAppHasItsOwnFolderForCopiesOfRecords() {
        let folders = ["com.example.one", "com.example.two"].map { AppIdentity(name: "App", bundleID: $0, urlScheme: "app", version: "1", build: "1").recordCopies }
        #expect(folders[0] != folders[1])
    }

    @Test func undoSkipsARecordThatIsGone() throws {
        var note = Note(text: "Paper")
        library.change(saving: [note], "New Note", in: nil)
        note.text = "Matte paper"
        act { library.change(saving: [note], "Paste", in: model) }
        library.change(removing: [note], "Delete", in: nil)
        undo.undo()
        #expect(library.notes.isEmpty)
        #expect(try core.records.all(Note.self).isEmpty)
    }

    @Test func undoInTheMessageLeavesNoStepBehind() throws {
        let note = Note(text: "Paper")
        library.change(saving: [note], "New Note", in: nil)
        var back: (@MainActor () -> Void)?
        act { back = library.delete([note], in: model) }
        #expect(library.notes.isEmpty)
        let takeBack = try #require(back)
        takeBack()
        #expect(library.notes.map(\.text) == ["Paper"])
        #expect(!undo.canUndo && undo.canRedo)
    }

    @Test func undoInTheMessageNeverOverwritesOrTakesBackMore() throws {
        var note = Note(text: "Paper"), other = Note(text: "Ink")
        library.change(saving: [note, other], "New Note", in: nil)
        var back: (@MainActor () -> Void)?
        act { back = library.delete([note], in: model) }
        undo.undo()
        note.text = "Typed after"
        library.type(note, in: model)
        let takeBack = try #require(back)
        takeBack()
        #expect(library.notes.first { $0.id == note.id }?.text == "Typed after")

        act { back = library.delete([note], in: model) }
        other.text = "Blue ink"
        act { library.change(saving: [other], "Paste", in: model) }
        let again = try #require(back)
        again()
        #expect(Set(library.notes.map(\.text)) == ["Typed after", "Blue ink"])
    }

    @Test func aFailedReadIsShownAndCanBeTriedAgain() async throws {
        let library = Library(records: core.records, warehouse: core.warehouse, photos: PhotoFolder(core.paths.files), spotlight: nil)
        try core.records.save(Project(title: "Website"))
        try core.setStatus("unknown")
        await library.reload()
        #expect(!library.isLoaded && library.loadError != nil)
        try core.setStatus("active")
        await library.reload()
        #expect(library.isLoaded && library.loadError == nil && library.projects.count == 1)
    }

    @Test func theAppsOwnClientsSurviveDeletingAllData() throws {
        let keychain = InMemorySecrets()
        let secrets = ConnectionSecrets(keychain, clients: "github=app-id:app-secret other=plain")
        let connections = ConnectionManager(identity: core.identity, store: core.store, secrets: secrets, warehouse: core.warehouse, connectors: [GitHubConnector(signIn: .oauth())]) { _, _, _, _ in }
        #expect(secrets.hasClient("github") && secrets.hasClient("other") && !secrets.hasClient("notion"))
        #expect(connections.hasOAuthClient(connectorID: "github"))
        try connections.setOAuthClient(id: "mine", secret: "mine", connectorID: "github")
        #expect(try secrets.secret(for: SecretKey.oauthClient("github"))?.contains("mine") == true)
        try keychain.deleteAll()
        #expect(try secrets.secret(for: SecretKey.oauthClient("github")) == #"{"id":"app-id","secret":"app-secret"}"#)
        #expect(connections.hasOAuthClient(connectorID: "github"))
    }

    @Test func searchFindsServicesAndConnections() throws {
        let connectors: [any Connector] = [GitHubConnector(signIn: .oauth())]
        let account = Connection(connectorID: "github", label: "acme-shop", status: .connected)
        try core.store.save(account)
        func titles(_ words: String) -> [String] { integrations(words, connectors, core.store).map(\.title) }
        #expect(titles("git") == ["acme-shop", "GitHub"] && titles("ACME") == ["acme-shop"] && titles("notion").isEmpty)
        // Each opens its own row on the page.
        #expect(integrations("git", connectors, core.store).map(\.route) == [Route("integrations", item: account.id), Route("integrations", item: "github")])
    }
}

private extension AppCore {
    /// As damaged data would be: a status this version does not know.
    func setStatus(_ text: String) throws {
        let sqlite = Process()
        sqlite.executableURL = URL(filePath: "/usr/bin/sqlite3")
        sqlite.arguments = [paths.database.path, "UPDATE project SET status = '\(text)'"]
        try sqlite.run(); sqlite.waitUntilExit()
        guard sqlite.terminationStatus == 0 else { throw ShellError(.failed, "sqlite3 did not work") }
    }
}
