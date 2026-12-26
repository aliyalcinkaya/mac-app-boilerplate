import QuickLook
import ShellCore
import ShellSidebar
import SwiftUI
import UniformTypeIdentifiers

/// A group of items in a list, with a heading when it has a title.
public struct ListSection<Item: Identifiable>: Identifiable {
    public var id: String
    public var title: String?
    public var items: [Item]
    public init(_ id: String, title: String? = nil, items: [Item]) { self.id = id; self.title = title; self.items = items }
}

/// Turns a list item into a file: dragged to Finder or another app, or opened in Quick Look with Space.
public struct ItemFile<Item> {
    public var type: UTType
    public var write: @MainActor (Item) async throws -> URL
    /// The file for Quick Look, when the whole item may be too large to wait for.
    public var preview: @MainActor (Item) async throws -> URL
    /// False for an item that makes no file.
    public var isOffered: (Item) -> Bool
    /// Gets the file when Quick Look closes, to delete a copy that was only made for it.
    public var closed: @MainActor (URL) -> Void
    public init(_ type: UTType, preview: (@MainActor (Item) async throws -> URL)? = nil, isOffered: @escaping (Item) -> Bool = { _ in true },
                closed: @escaping @MainActor (URL) -> Void = { _ in }, write: @escaping @MainActor (Item) async throws -> URL) {
        self.type = type; self.write = write; self.preview = preview ?? write; self.isOffered = isOffered; self.closed = closed
    }
}

/// A list on the left and the selected item on the right. The split is remembered per page.
/// Arrow keys, typing a name, Shift and Command selection, Delete and Space work as in Finder.
public struct ListDetailPage<Item: Identifiable, Row: View, Detail: View, RowMenu: View>: View where Item.ID: Sendable {
    @Environment(AppModel.self) private var model
    @Environment(WindowModel.self) private var window
    private let id: String
    private let label: LocalizedStringResource
    private let sections: [ListSection<Item>]
    @Binding private var selection: Set<Item.ID>
    private let file: ItemFile<Item>?
    private let detailID: (Item) -> AnyHashable
    private let onOpen: ((Item) -> Void)?
    private let onDelete: ((Set<Item.ID>) -> Void)?
    private let onDrop: (([URL]) -> Void)?
    private let row: (Item) -> Row
    private let detail: (Item) -> Detail
    private let menu: (Set<Item.ID>) -> RowMenu
    @State private var width = standardWidth
    @State private var dragged: Double?
    @State private var available = Double.infinity
    @State private var preview: URL?

    /// - Parameters:
    ///   - id: Names the remembered split. `label` is what VoiceOver calls the list.
    ///   - detailID: Items with the same value share one detail view, which stays when the selection moves between them.
    ///   - onOpen: Double-click or Return on one item.
    ///   - onDelete: The Delete key. Ask first, or offer Undo.
    ///   - onDrop: Files dropped on the list.
    ///   - menu: The right-click menu for these items.
    public init(_ id: String, label: LocalizedStringResource, sections: [ListSection<Item>], selection: Binding<Set<Item.ID>>, file: ItemFile<Item>? = nil,
                detailID: @escaping (Item) -> AnyHashable = { AnyHashable($0.id) }, onOpen: ((Item) -> Void)? = nil, onDelete: ((Set<Item.ID>) -> Void)? = nil, onDrop: (([URL]) -> Void)? = nil,
                @ViewBuilder row: @escaping (Item) -> Row, @ViewBuilder detail: @escaping (Item) -> Detail,
                @ViewBuilder menu: @escaping (Set<Item.ID>) -> RowMenu) {
        self.id = id; self.label = label; self.sections = sections; _selection = selection; self.file = file; self.detailID = detailID
        self.onOpen = onOpen; self.onDelete = onDelete; self.onDrop = onDrop; self.row = row; self.detail = detail; self.menu = menu
    }

    public var body: some View {
        let widths = Self.widths(in: available), shown = min(width, widths.upperBound)
        HStack(spacing: 0) {
            list
                .frame(width: dragged ?? shown)
            Divider()
            Group {
                if let item = selected, selection.count == 1 {
                    detail(item).id(detailID(item))
                } else if selection.count > 1 {
                    EmptyState("\(selection.count) selected", symbol: "checkmark.circle", message: "Right-click the list for what you can do with them.")
                } else {
                    EmptyState("Nothing selected", symbol: "sidebar.left", message: "Choose an item in the list.")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .leading) {
                ResizeHandle("List width", width: Binding(get: { shown }, set: { width = $0; try? model.services.store.setValue($0, forKey: key) }),
                             dragged: $dragged, in: widths, standard: standardWidth, pane: .leading)
            }
        }
        .onGeometryChange(for: Double.self) { $0.size.width } action: { available = $0 }
        .onAppear { if let saved = try? model.services.store.value(Double.self, forKey: key) { width = ResizeHandle.clamp(saved, to: listWidths) } }
        .quickLookPreview($preview)
        .onChange(of: preview) { old, _ in if let old { file?.closed(old) } }
    }

    /// How wide the list may be here. A narrow window keeps room for the item, and the saved width comes back with a wider one.
    static func widths(in available: Double) -> ClosedRange<Double> {
        listWidths.lowerBound...max(listWidths.lowerBound, min(listWidths.upperBound, available - detailMinimum))
    }

    private var key: String { "split.\(id)" }
    private var items: [Item] { sections.flatMap(\.items) }
    private var selected: Item? { items.first { selection.contains($0.id) } }

    private var list: some View {
        List(selection: $selection) {
            ForEach(sections) { section in
                Section {
                    ForEach(section.items) { item in row(item).itemProvider(provider(item)) }
                } header: {
                    if let title = section.title { Text(verbatim: title) }
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .contextMenu(forSelectionType: Item.ID.self, menu: menu) { ids in
            if let item = items.first(where: { ids.contains($0.id) }), ids.count == 1 { onOpen?(item) }
        }
        .onDeleteCommand(perform: onDelete.map { delete in { if !selection.isEmpty { delete(selection) } } })
        .onKeyPress(.space) {
            guard let file, let selected, file.isOffered(selected) else { return .ignored }
            Task { do { preview = try await file.preview(selected) } catch { window.toast = Toast(ShellError.wrap(error).message) } }
            return .handled
        }
        .dropDestination(for: URL.self, isEnabled: onDrop != nil) { urls, _ in onDrop?(urls.filter(\.isFileURL)) }
        .accessibilityLabel(Text(label))
    }

    private func provider(_ item: Item) -> (() -> NSItemProvider?)? {
        guard let file, file.isOffered(item) else { return nil }
        let write: @MainActor () async throws -> URL = { try await file.write(item) }
        return {
            let provider = NSItemProvider()
            provider.registerFileRepresentation(for: file.type) { done in
                // The receiving app asks from any thread; the closure is only called there, never shared.
                nonisolated(unsafe) let done = done
                Task { @MainActor in
                    do { done(try await write(), false, nil) } catch { done(nil, false, error) }
                }
                return nil
            }
            return provider
        }
    }
}

private let standardWidth = 220.0
private let listWidths = 160.0...420.0
private let detailMinimum = 300.0
