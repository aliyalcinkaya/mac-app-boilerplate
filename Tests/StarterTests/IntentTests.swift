import AppIntents
import CoreSpotlight
import Foundation
import ShellCore
import ShellEditor
import ShellTesting
import ShellUI
import StarterCore
import Testing
@testable import Starter

/// What Siri, Shortcuts and Spotlight get, with their library and model given by hand: macOS only gives them in a real run.
@MainActor @Suite(.serialized) struct IntentTests {
    private let core: AppCore
    private let library: Library
    private let model: AppModel

    init() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "intents-\(UUID().uuidString)", directoryHint: .isDirectory)
        core = try AppCore(environment: ["SHELL_DATA_DIR": folder.path])
        try core.records.save(Project(id: "p1", title: "Garden shed", status: .waiting, due: "2027-01-02"))
        try core.records.save(Project(id: "p2", title: "Tax return", status: .done))
        try core.records.save(Note(id: "n1", text: "# Kitchen\nOak doors, 12 March."))
        library = Library(records: core.records, warehouse: core.warehouse, photos: PhotoFolder(core.paths.files), spotlight: nil)
        let store = InMemoryStore()
        let services = ShellServices(store: store, vault: InMemoryVault(store: store), secrets: InMemorySecrets(), tools: ToolRunner(tools: [], store: store),
                                     textAssistant: FakeAssistant(), permissions: FakePermissions(), loginItem: FakeLoginItem(), hotkeys: FakeHotkeys(),
                                     notifications: FakeNotifications(), diagnostics: FakeDiagnostics(), feedback: FakeFeedback(), network: FakeNetwork())
        model = AppModel(identity: Sample.identity, paths: AppPaths(root: folder.appending(path: "ui"), isIsolated: true), services: services,
                         configuration: ShellConfiguration(pages: []))
    }

    private var projects: ProjectQuery { let query = ProjectQuery(); query.$library.wrappedValue = library; return query }
    private var notes: NoteQuery { let query = NoteQuery(); query.$library.wrappedValue = library; return query }

    @Test func queriesReadTheRecordsFirst() async throws {
        let shed = try await projects.entities(matching: "shed"), known = try await projects.entities(for: ["p2", "gone"])
        let suggested = try await projects.suggestedEntities(), notes = try await notes.entities(matching: "march")
        #expect(shed.map(\.id) == ["p1"] && known.map(\.id) == ["p2"] && suggested.map(\.id) == ["p1"] && notes.map(\.name) == ["Kitchen"])
        #expect(shed.first?.name == "Garden shed" && shed.first?.status == .waiting && shed.first?.due == Date(day: "2027-01-02"))
    }

    @Test func findChangeAndOpen() async throws {
        let find = FindProjectsIntent(); find.$library.wrappedValue = library; find.words = nil; find.status = .done
        let found = try await find.perform().value
        #expect(found?.map(\.id) == ["p2"])
        let project = try #require(try await projects.entities(for: ["p1"]).first)
        let change = ChangeProjectStatusIntent(); change.$library.wrappedValue = library; change.project = project; change.status = .done
        _ = try await change.perform()
        #expect((try core.records.find("p1") as Project?)?.status == .done)
        var opened: Route?
        model.openRoute = { route, _ in opened = route }
        let open = OpenProjectIntent(); open.$app.wrappedValue = model; open.target = project
        _ = try await open.perform()
        #expect(opened == Route(Project.page, item: "p1"))
    }

    @Test func aSummaryLeavesTheNoteAlone() async throws {
        let summarize = SummarizeNoteIntent(); summarize.$library.wrappedValue = library; summarize.$app.wrappedValue = model
        summarize.note = try #require(try await notes.entities(for: ["n1"]).first)
        let summary = try await summarize.perform().value
        #expect(summary?.isEmpty == false)
        #expect((try core.records.find("n1") as Note?)?.text == "# Kitchen\nOak doors, 12 March.")
        model.settings.assistantOn = false
        await #expect(throws: ShellError.self) { _ = try await summarize.perform() }
    }

    @Test func aSpotlightResultKeepsItsID() {
        let item = CSSearchableItem(uniqueIdentifier: "x", domainIdentifier: nil, attributeSet: CSSearchableItemAttributeSet(contentType: .text))
        connectToEntity(item, SearchResult(id: "x", title: "Garden shed", subtitle: "Project", symbol: "folder", route: Route(Project.page, item: "p1")))
        #expect(item.uniqueIdentifier == "x")
    }

    /// A page without its case in PageChoice cannot be opened from Shortcuts.
    @Test func openPageKnowsEveryPage() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Apps/Starter/Configuration.swift")
        let pages = try String(contentsOf: file, encoding: .utf8).matches(of: /ShellPage\("([^"]+)"/).map { String($0.output.1) }
        #expect(!pages.isEmpty && Set(pages + ["settings"]) == Set(PageChoice.allCases.map(\.rawValue)))
    }
}
