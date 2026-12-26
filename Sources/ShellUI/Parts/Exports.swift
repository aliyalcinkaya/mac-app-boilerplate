import AppKit
import QuickLook
import ShellCharts
import ShellCore
import SwiftUI
import UniformTypeIdentifiers

/// Everything macOS offers to get a chart, a table or a whole report out of the app.
public struct ExportMenu: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowModel.self) private var window
    @State private var preview: URL?
    private let title: LocalizedStringResource
    private let parts: [ExportPart]

    /// `parts` come from the charts and tables on the page: `[chart.part, table.part]`.
    public init(_ title: LocalizedStringResource, parts: [ExportPart]) { self.title = title; self.parts = parts }

    private var document: ExportDocument { ExportDocument(title: String(localized: title), parts: parts, accent: model.accentColor) }

    public var body: some View {
        Menu {
            Button("Export as PDF…", systemImage: "doc.richtext") { save(.pdf) }
            Button("Export as CSV…", systemImage: "tablecells") { save(.csv) }
            Button("Copy as Image", systemImage: "photo.on.rectangle") {
                attempt { try document.copyImage(); window.toast = Toast(String(localized: "Copied")) }
            }
            Divider()
            ShareLink(item: ExportFile(document, .pdf), preview: SharePreview(String(localized: title))) { Label("Share…", systemImage: "square.and.arrow.up") }
            Button("Quick Look", systemImage: "eye") { attempt { preview = try document.temporaryFiles(.pdf).first } }
        } label: {
            Label("Share", systemImage: "square.and.arrow.up")
        }
        .fixedSize()
        .disabled(parts.isEmpty)
        .exportCommand(parts.isEmpty ? nil : { save(.pdf) })
        .quickLookPreview($preview)
    }

    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { window.toast = Toast(ShellError.wrap(error).message) }
    }

    private func save(_ kind: ExportDocument.Kind) {
        let document = document
        Task {
            // One file is named in a save panel; several tables go into a folder the person picks.
            if kind == .csv, document.parts.count > 1 {
                guard let folder = await SavePanel.folder(in: window.window) else { return }
                attempt {
                    let files = try document.files(kind)
                    let taken = files.filter { FileManager.default.fileExists(atPath: folder.appending(path: $0.name).path) }
                    guard taken.isEmpty || SavePanel.confirmsReplacing(taken.map(\.name)) else { return }
                    done(try document.write(kind, to: folder))
                }
            } else if let url = await SavePanel.file(document.fileName, kind.type, in: window.window) {
                attempt { if let file = try document.files(kind).first { try file.data.write(to: url, options: .atomic); done([url]) } }
            }
        }
    }

    private func done(_ files: [URL]) {
        guard let folder = files.first?.deletingLastPathComponent().lastPathComponent else { return }
        window.toast = Toast(String(localized: "Saved to \(folder)"), actionTitle: "Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(files) }
    }
}

/// Asks where to save a file, in a sheet on the window. Nil when the person cancels.
public enum SavePanel {
    public static func file(_ name: String, _ type: UTType, in window: NSWindow?) async -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        panel.allowedContentTypes = [type]
        return await show(panel, in: window)
    }

    static func folder(in window: NSWindow?) async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
        panel.prompt = String(localized: "Export")
        panel.message = String(localized: "Choose a folder for the CSV files.")
        return await show(panel, in: window)
    }

    private static func show(_ panel: NSSavePanel, in window: NSWindow?) async -> URL? {
        let answer = if let window { await panel.beginSheetModal(for: window) } else { await panel.begin() }
        return answer == .OK ? panel.url : nil
    }

    static func confirmsReplacing(_ names: [String]) -> Bool {
        let alert = NSAlert()
        alert.messageText = String(localized: "Replace the files that are already there?")
        alert.informativeText = names.joined(separator: "\n")
        alert.addButton(withTitle: String(localized: "Replace")).hasDestructiveAction = true
        alert.addButton(withTitle: String(localized: "Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }
}

/// A chart or short table on a card. Drag the card out for a picture; right-click to copy.
public struct ChartCard<Content: View & Exportable>: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowModel.self) private var window
    private let content: Content
    public init(_ content: Content) { self.content = content }

    private var document: ExportDocument { ExportDocument(title: String(localized: content.part.title), parts: [content.part], accent: model.accentColor) }

    public var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                Text(content.part.title).font(.headline).accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .draggable(ExportFile(document, content.part.chart == nil ? .csv : .png))
                    .help("Drag to use this in another app")
                content
            }
            .padding(8)
        }
        .contextMenu {
            Button("Copy as Image") {
                do { try document.copyImage(); window.toast = Toast(String(localized: "Copied")) } catch { window.toast = Toast(ShellError.wrap(error).message) }
            }
            Button("Copy as CSV") { document.copyCSV(); window.toast = Toast(String(localized: "Copied")) }
        }
    }
}
