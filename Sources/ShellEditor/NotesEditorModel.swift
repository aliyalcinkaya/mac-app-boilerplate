import AppKit
import Observation
import ShellCore
import ShellWeb
import UniformTypeIdentifiers

/// Talks to the editor page, which is built from web/editor. The messages are described there, in protocol.ts.
@Observable public final class NotesEditorModel {
    /// One note on the page. The page gets a new name for it each time, so a late report is never taken for one about what is shown now.
    private struct Document {
        let id: String
        /// What the app has, as far as the editor knows.
        var stored: EditorText
        /// Typed, but the app could not save it.
        var unsaved: EditorText?
        var revision = 0
        var save: (EditorText) -> Bool
    }

    public let panel: WebPanelModel
    let photos: PhotoFolder?
    private(set) var state = PageState()
    @ObservationIgnored private var documents: [String: Document] = [:]
    @ObservationIgnored private var current = ""
    @ObservationIgnored private var count = 0
    /// The page has loaded and listens.
    @ObservationIgnored private var isReady = false
    @ObservationIgnored private var focusesWhenReady = false
    @ObservationIgnored private var requests: [String: CheckedContinuation<String?, Never>] = [:]
    @ObservationIgnored private let label: LocalizedStringResource
    // Tests stand in for this.
    @ObservationIgnored var pasteboard = NSPasteboard.general
    private static let all = NSHashTable<NotesEditorModel>.weakObjects()

    /// What a note can link to, such as other notes. The person types `[[` and picks one, and a click with Command opens it.
    public struct Links {
        public struct Target: Codable, Sendable, Equatable {
            public var url: URL, title: String, detail: String?
            public init(url: URL, title: String, detail: String? = nil) { self.url = url; self.title = title; self.detail = detail }
        }
        var scheme: String, find: (String) -> [Target], open: (URL) -> Void
        /// `scheme` is that of the app's own links. `find` gets the start of a name, or nothing at all, and gives the best matches first.
        public init(scheme: String, find: @escaping (String) -> [Target], open: @escaping (URL) -> Void) { self.scheme = scheme; self.find = find; self.open = open }
    }
    /// Without it, `[[` is text like any other, and only web and mail links open.
    @ObservationIgnored public var links: Links? { didSet { if isReady, links?.scheme != oldValue?.scheme { configure() } } }

    /// Without `photos` nothing in the editor offers to add a photo, film or sound.
    public init(label: LocalizedStringResource = "Note", photos: PhotoFolder? = nil) {
        self.label = label; self.photos = photos
        let folder = Bundle.module.url(forResource: "editor", withExtension: nil) ?? Bundle.module.bundleURL
        panel = WebPanelModel(folder: folder, media: photos?.folder)
        panel.onRestart = { [weak self] in self?.restarted() }
        panel.onWindow = { [weak self] in Task { self?.takeKeyboard() } }
        listen()
        panel.menuActions = menuActions()
        Self.all.add(self)
    }

    // MARK: Text

    /// Shows a note, or a newer text of the one on screen.
    public func show(_ id: String, _ text: EditorText, save: @escaping (EditorText) -> Bool) {
        if documents[current]?.id == id {
            documents[current]?.save = save
            guard documents[current]?.stored != text else { return }
            documents[current]?.stored = text; documents[current]?.unsaved = nil
        } else {
            let left = documents.filter { $0.value.id == id && $0.value.unsaved != nil }.max { $0.value.revision < $1.value.revision }
            count += 1
            current = "\(id)#\(count)"
            documents[current] = Document(id: id, stored: text, unsaved: left?.value.unsaved, save: save)
            if let left { documents[left.key] = nil }
            state = PageState()
            panel.fieldUndo.removeAllActions()
        }
        load()
    }

    /// Puts the cursor into the text, as soon as the page is ready and in a window.
    public func focus() {
        focusesWhenReady = true
        // A moment later: a note that appears right now has to be in the page first.
        Task { takeKeyboard() }
    }
    private func takeKeyboard() {
        guard focusesWhenReady, isReady, panel.window != nil else { return }
        focusesWhenReady = false
        panel.focus()
        run("focus")
    }

    /// Saves what was typed a moment ago. Gives up on a page that does not answer.
    public func flush() async {
        if !documents.isEmpty { _ = await ask("flush") }
        for (key, document) in documents {
            if let unsaved = document.unsaved, document.save(unsaved) { documents[key]?.stored = unsaved; documents[key]?.unsaved = nil }
            if key != current, documents[key]?.unsaved == nil { documents[key] = nil }
        }
    }

    /// For the moment before the app quits.
    public static func flushAll() async {
        await withTaskGroup { group in for editor in all.allObjects { group.addTask { await editor.flush() } } }
    }

    /// The text on screen, with everything typed so far.
    var text: EditorText { documents[current].map { $0.unsaved ?? $0.stored } ?? EditorText() }
    /// The same as HTML, without a head or styles.
    func html() async throws -> String {
        guard let html = await ask("export") else { throw ShellError(.failed, String(localized: "The text could not be exported."), recovery: String(localized: "Try again in a moment.")) }
        return html
    }

    // MARK: To the page

    private func load() {
        guard isReady, let document = documents[current] else { return }
        let text = document.unsaved ?? document.stored
        tell("load", ["id": .string(current), "markdown": .string(text.markdown), "document": text.document.flatMap { try? JSONValue(parsing: $0) } ?? .null])
    }

    private func run(_ command: String) { tell("command", ["name": .string(command)]) }
    private func tell(_ name: String, _ value: JSONValue) {
        do { try panel.send(name, value) } catch { ShellLog.logger("editor").error("\(name, privacy: .public): \(error.localizedDescription, privacy: .public)") }
    }

    /// Nil when the page did not answer.
    private func ask(_ name: String) async -> String? {
        guard isReady, panel.state == .ready else { return nil }
        let request = UUID().uuidString
        return await withCheckedContinuation { next in
            requests[request] = next
            tell(name, ["request": .string(request), "format": "html"])
            Task { try? await Task.sleep(for: .seconds(2)); answer(request, nil) }
        }
    }
    private func answer(_ request: String, _ value: String?) { requests.removeValue(forKey: request)?.resume(returning: value) }

    private func restarted() {
        isReady = false; state = PageState()
        for key in documents.keys { documents[key]?.revision = 0 }
        for request in requests.keys { answer(request, nil) }
    }

    // MARK: From the page

    struct PageState: Decodable, Equatable {
        enum Place: String, Decodable { case text, cell, field }
        var id = "", canUndo = false, canRedo = false, bold = false, italic = false, underline = false, hasSelection = false, isEmpty = true, place = Place.text
    }
    private struct Ready: Decodable { var version: Int }
    private struct Changed: Decodable { var id: String, revision: Int, document: JSONValue, markdown: String }
    private struct Link: Decodable { var url: String }
    private struct Query: Decodable { var query: String }
    private struct Answer: Decodable { var request: String; var html: String? }
    private struct Wanted: Decodable { enum Kind: String, Decodable { case photo, video }; var kind: Kind }
    private struct File: Decodable { var name: String, data: Data }
    private struct Dropped: Decodable { enum Way: String, Decodable { case drop, paste }; var from: Way, names: [String] }
    private struct Video: Decodable { var url: URL, name: String }
    private struct Problem: Decodable { var kind: String, message: String }

    private func listen() {
        panel.on("ready", Ready.self) { [weak self] _ in self?.start(); return true }
        panel.on("changed", Changed.self) { [weak self] change in self?.changed(change); return true }
        panel.on("state", PageState.self) { [weak self] state in self?.moved(state); return true }
        panel.on("flushed", Answer.self) { [weak self] in self?.answer($0.request, ""); return true }
        panel.on("exported", Answer.self) { [weak self] in self?.answer($0.request, $0.html); return true }
        panel.on("openLink", Link.self) { [weak self] link in if let url = URL(string: link.url) { self?.open(url) }; return true }
        panel.on("findLinks", Query.self) { [weak self] in Array((self?.links?.find($0.query) ?? []).prefix(8)) }
        panel.on("playVideo", Video.self) { [weak self] video in
            try VideoWindow.shared.play(video.url, name: video.name, near: self?.panel.window)
            return true
        }
        panel.on("pickPhotos", Wanted.self) { [weak self] in try await self?.pick($0.kind) ?? [] }
        panel.on("saveFiles", Dropped.self) { [weak self] in try await self?.save($0) ?? [] }
        panel.on("savePhoto", File.self) { [weak self] file in
            guard let photos = self?.photos else { throw ShellError(.unavailable, String(localized: "Photos cannot be added here.")) }
            return try await photos.add(file.data, name: file.name)
        }
        panel.on("problem", Problem.self) { problem in
            // The message can hold words of the note.
            ShellLog.logger("editor").error("\(problem.kind, privacy: .public): \(problem.message)")
            return true
        }
    }

    private func start() {
        isReady = true
        configure()
        load()
        takeKeyboard()
    }

    private func configure() {
        tell("configure", ["texts": .object(EditorTexts.all.mapValues(JSONValue.string)), "label": .string(String(localized: label)),
                           "language": .string(Bundle.main.preferredLocalizations.first ?? "en"), "toolbar": true, "photos": .bool(photos != nil), "links": .string(links?.scheme ?? "")])
    }

    private func open(_ url: URL) {
        if let links, url.scheme?.lowercased() == links.scheme.lowercased() { links.open(url) } else { panel.open(url) }
    }

    private func changed(_ change: Changed) {
        guard var document = documents[change.id], change.revision > document.revision else { return }
        let text = EditorText(change.markdown, document: change.document.canonicalText)
        document.revision = change.revision
        // Before saving, because the app may answer at once with what it has now.
        let before = document.stored
        document.stored = text; document.unsaved = nil
        documents[change.id] = document
        if !document.save(text) { documents[change.id]?.stored = before; documents[change.id]?.unsaved = text }
    }

    private func moved(_ new: PageState) {
        guard new.id == current else { return }
        // The steps of a field end with it.
        if new.place != state.place { panel.fieldUndo.removeAllActions() }
        state = new
    }

    // MARK: Menus

    private func menuActions() -> [WebMenuItem: WebMenuAction] {
        // The page's own steps first, then those of the window, such as a deleted note. A field in the page has only its own.
        func undo(_ command: String, _ page: @escaping (PageState) -> Bool, _ can: @escaping (UndoManager) -> Bool, _ take: @escaping (UndoManager) -> Void) -> WebMenuAction {
            WebMenuAction { [weak self] in
                guard let self else { return false }
                return state.place == .text ? page(state) || (panel.window?.undoManager).map(can) == true : can(panel.fieldUndo)
            } run: { [weak self] in
                guard let self else { return }
                if state.place != .text { take(panel.fieldUndo) } else if page(state) { run(command) } else if let window = panel.window?.undoManager { take(window) }
            }
        }
        func mark(_ command: String, _ isOn: @escaping (PageState) -> Bool) -> WebMenuAction {
            WebMenuAction { [weak self] in self.map { $0.isReady && $0.state.place != .field } ?? false } isOn: { [weak self] in self.map { isOn($0.state) } ?? false } run: { [weak self] in self?.run(command) }
        }
        func plain(_ command: String, _ isEnabled: @escaping (PageState) -> Bool = { _ in true }) -> WebMenuAction {
            WebMenuAction { [weak self] in self.map { $0.isReady && isEnabled($0.state) } ?? false } run: { [weak self] in self?.run(command) }
        }
        return [
            .undo: undo("undo", \.canUndo, \.canUndo) { $0.undo() }, .redo: undo("redo", \.canRedo, \.canRedo) { $0.redo() },
            .bold: mark("bold", \.bold), .italic: mark("italic", \.italic), .underline: mark("underline", \.underline),
            .find: plain("find"), .findNext: plain("findNext"), .findPrevious: plain("findPrevious"),
            .useSelectionForFind: plain("useSelectionForFind", \.hasSelection),
        ]
    }

    // MARK: Photos, films and sounds

    private func pick(_ kind: Wanted.Kind) async throws -> [PhotoFolder.Photo] {
        guard let photos else { return [] }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = kind == .photo ? [.image] : PhotoFolder.films.union(PhotoFolder.sounds).sorted().compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Add")
        panel.message = kind == .photo ? String(localized: "Choose photos to add. The app keeps its own copies.")
            : String(localized: "Choose videos or sounds to add. The app keeps its own copies.")
        let answer = if let window = self.panel.window { await panel.beginSheetModal(for: window) } else { await panel.begin() }
        guard answer == .OK else { return [] }
        return try await add(panel.urls, to: photos)
    }

    /// The page knows only the names of what was dropped or pasted. Where the files are is on the pasteboard, and a film is copied from there
    /// instead of going through the page.
    private func save(_ dropped: Dropped) async throws -> [PhotoFolder.Photo] {
        guard let photos else { throw ShellError(.unavailable, String(localized: "Photos cannot be added here.")) }
        let board = dropped.from == .drop ? NSPasteboard(name: .drag) : pasteboard
        let files = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []).filter { dropped.names.contains($0.lastPathComponent) }
        guard !files.isEmpty else { throw ShellError(.notFound, String(localized: "This file could not be found. Drag it here from Finder.")) }
        return try await add(files, to: photos)
    }

    private func add(_ files: [URL], to photos: PhotoFolder) async throws -> [PhotoFolder.Photo] {
        var added: [PhotoFolder.Photo] = []
        for file in files { added.append(try await photos.add(contentsOf: file)) }
        return added
    }
}
