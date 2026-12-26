import AppKit
import ShellCore
import ShellEditor
import ShellUI
import StarterCore
import SwiftUI
import UniformTypeIdentifiers

/// The list and detail page for one type of record: selection and links, delete with Undo, copy and paste, drag and drop.
struct RecordList<T: AppRecord, Row: View, Detail: View, ItemMenu: View, Actions: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(Library.self) private var library
    @Environment(WindowModel.self) private var window
    let label: LocalizedStringResource
    let sections: [ListSection<T>]
    let newTitle: LocalizedStringResource
    let emptyTitle: LocalizedStringResource
    let emptyMessage: LocalizedStringResource
    @ViewBuilder let row: (T) -> Row
    @ViewBuilder let detail: (T) -> Detail
    /// Extra items for the right-click menu.
    @ViewBuilder let menu: ([T]) -> ItemMenu
    /// Extra buttons above the detail.
    @ViewBuilder let actions: (T) -> Actions
    @State private var selection: Set<String> = []

    private var items: [T] { sections.flatMap(\.items) }
    private var selected: [T] { items.filter { selection.contains($0.id) } }

    var body: some View {
        Group {
            if !library.isLoaded {
                WaitingForRecords()
            } else if items.isEmpty {
                EmptyState(emptyTitle, symbol: T.symbol, message: emptyMessage, actionTitle: newTitle, action: create)
                    .dropDestination(for: URL.self) { urls, _ in add(urls) }
            } else {
                ListDetailPage(T.page, label: label, sections: sections, selection: Binding(get: { selection }, set: { select($0) }),
                               file: ItemFile(.markdown, closed: { try? FileManager.default.removeItem(at: $0.deletingLastPathComponent()) }, write: file), onDelete: delete, onDrop: add, row: row) { item in
                    VStack(spacing: 0) {
                        header(item)
                        detail(item)
                    }
                } menu: { ids in
                    let chosen = items.filter { ids.contains($0.id) }
                    if chosen.isEmpty {
                        Button(newTitle, action: create)
                    } else {
                        menu(chosen)
                        if chosen.count == 1 { Button("Open in New Tab") { model.openRoute?(chosen[0].route, true) } }
                        Button("Copy") { copy(chosen) }
                        Divider()
                        Button("Delete", role: .destructive) { delete(ids) }
                    }
                }
            }
        }
        .copyable(selected.map(shared))
        .pasteDestination(for: String.self, action: add)
        .onChange(of: window.visits, initial: true) { if let id = window.route.item { selection = [id] } }
        .onChange(of: items.map(\.id), initial: true) { keepSelection() }
    }

    private func header(_ item: T) -> some View {
        HStack {
            Text("Created \(item.createdAt.formatted(date: .abbreviated, time: .omitted))").font(.callout).foregroundStyle(.secondary)
            Spacer()
            actions(item)
            Button(action: create) { icon(newTitle, "plus") }.help(Text(newTitle))
            ShareLink(item: shared(item), subject: Text(verbatim: item.name), preview: SharePreview(item.name)) { icon("Share…", "square.and.arrow.up") }.help("Share…")
            Button { delete([item.id]) } label: { icon("Delete", "trash") }.help("Delete")
        }
        .labelStyle(.iconOnly)
        .padding(.horizontal, 20)
        .padding(.top, 14)
    }

    /// One size for every symbol, so the buttons are equally high.
    private func icon(_ title: LocalizedStringResource, _ symbol: String) -> some View {
        Label { Text(title) } icon: { Image(systemName: symbol).frame(width: 16, height: 16) }
    }

    /// A choice the person makes is a place to come back to; one the page makes is not.
    private func select(_ ids: Set<String>) {
        selection = ids
        if ids.count == 1, let id = ids.first { window.go(Route(T.page, item: id)) }
    }

    private func keepSelection() {
        guard library.isLoaded else { return }
        selection.formIntersection(items.map(\.id))
        if selection.isEmpty, let first = items.first { selection = [first.id] }
    }

    private func create() { library.create(T(markdown: ""), newTitle, model, window) }

    private func delete(_ ids: Set<String>) {
        let gone = items.filter { ids.contains($0.id) }
        guard !gone.isEmpty, let undo = library.delete(gone, in: window) else { return }
        let text = gone.count == 1 ? String(localized: "Deleted “\(gone[0].name)”") : String(localized: "Deleted \(gone.count) items")
        window.toast = Toast(text, actionTitle: "Undo", action: undo)
    }

    private func shared(_ item: T) -> SharedText { SharedText(text: item.markdown, photos: library.photos) }

    private func copy(_ records: [T]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(records.map { library.photos.embedding($0.markdown) as NSString })
    }

    private func add(_ texts: [String]) {
        let new = texts.filter { !$0.allSatisfy(\.isWhitespace) }.map { T(markdown: library.photos.takingIn($0)) }
        guard let first = new.first, library.change(saving: new, "Paste", in: window) else { return }
        select([first.id])
    }

    private func add(_ files: [URL]) {
        let texts = files.compactMap { url -> String? in
            guard ["md", "markdown", "txt"].contains(url.pathExtension.lowercased()) else { return nil }
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            return try? String(contentsOf: url, encoding: .utf8)
        }
        add(texts)
        if texts.count < files.count { window.toast = Toast(String(localized: "Drop Markdown or text files here.")) }
    }

    /// The record as a Markdown file, for Finder and Quick Look.
    private func file(_ item: T) throws -> URL {
        let folder = model.identity.recordCopies.appending(path: item.id, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let url = folder.appending(path: item.name.replacing(/[\/:]/, with: "-").prefix(80) + ".md")
        try Data(library.photos.embedding(item.markdown).utf8).write(to: url)
        return url
    }
}

extension AppIdentity {
    /// Records as files, for Quick Look and for dragging. Every app of this account shares the temporary folder.
    var recordCopies: URL { FileManager.default.temporaryDirectory.appending(path: "\(bundleID).records", directoryHint: .isDirectory) }
}

/// A record's Markdown for other apps. Its photos go into it only when it is really used.
private nonisolated struct SharedText: Transferable {
    let text: String, photos: PhotoFolder
    static var transferRepresentation: some TransferRepresentation { ProxyRepresentation { $0.photos.embedding($0.text) } }
}

/// While the records are not on screen yet: a placeholder, or why they could not be read.
struct WaitingForRecords: View {
    @Environment(Library.self) private var library
    var body: some View {
        if let error = library.loadError { ErrorState(error) { Task { await library.reload() } } } else { LoadingState() }
    }
}

private extension UTType { static let markdown = UTType(filenameExtension: "md") ?? .plainText }
