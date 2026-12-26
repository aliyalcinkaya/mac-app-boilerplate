import AppKit
import CoreTransferable
import ShellChatUI
import ShellCore
import SwiftUI
import UniformTypeIdentifiers

/// The pictures and files of one message, or of the one being written. A click opens one in Quick Look.
struct ChatAttachmentRow: View {
    let attachments: [ChatAttachment]
    let contents: (ChatAttachment) -> Data?
    var remove: ((ChatAttachment) -> Void)?
    @Environment(WindowModel.self) private var window
    @State private var preview: URL?

    var body: some View {
        HStack(spacing: 8) {
            ForEach(attachments) { file in Tile(file: file, contents: contents, open: { open(file) }, remove: remove.map { remove in { remove(file) } }) }
        }
        .quickLookPreview($preview)
        .onChange(of: preview) { old, _ in if let old { try? FileManager.default.removeItem(at: old.deletingLastPathComponent()) } }
    }

    private func open(_ file: ChatAttachment) {
        guard let data = contents(file) else { window.toast = Toast(String(localized: "“\(file.name)” is no longer there.")); return }
        do { preview = try Self.copy(file, data) } catch { window.toast = Toast(ShellError.wrap(error).message) }
    }

    /// Quick Look needs a file, in a folder of its own so that the name stays as it is.
    static func copy(_ file: ChatAttachment, _ data: Data) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "chat-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let name = file.name.replacing("/", with: "-")
        // Of a document only its text was kept.
        let url = folder.appending(path: file.kind == .image || name.lowercased().hasSuffix(".txt") ? name : name + ".txt")
        try data.write(to: url)
        return url
    }

    private struct Tile: View {
        let file: ChatAttachment
        let contents: (ChatAttachment) -> Data?
        let open: () -> Void
        let remove: (() -> Void)?
        @State private var picture: CGImage?

        var body: some View {
            ChatAttachmentTile(name: file.name, isPicture: file.kind == .image, picture: picture.map { Image(decorative: $0, scale: 2) }, open: open, remove: remove)
                .task(id: file.id) {
                    guard file.kind == .image, let data = contents(file) else { return }
                    picture = await Self.small(data)
                }
        }

        @concurrent private nonisolated static func small(_ data: Data) async -> CGImage? {
            CGImageSourceCreateWithData(data as CFData, nil).flatMap { ChatFileReader.thumbnail($0, 256) }
        }
    }
}

/// Adds files: from a dialog, or what is on the clipboard.
struct AddFilesMenu: View {
    let add: (ChatDrop) -> Void
    @State private var choosing = false

    var body: some View {
        Menu("Add Files", systemImage: "plus") {
            Button("Choose Files…", systemImage: "folder") { choosing = true }
            Button("Paste from Clipboard", systemImage: "doc.on.clipboard") { if let drop = NSPasteboard.general.chatFiles { add(drop) } }
                .disabled(NSPasteboard.general.chatFiles == nil)
        }
        .menuStyle(.button).buttonStyle(.borderless).labelStyle(.iconOnly).menuIndicator(.hidden).fixedSize()
        .help("Add pictures, PDFs or text files")
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.item], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { add(.files(urls)) }
        }
    }
}

/// A file from Finder, or a picture from another app.
struct ChatDropItem: Transferable {
    let drop: ChatDrop
    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation { (url: URL) in ChatDropItem(drop: .files([url])) }
        DataRepresentation(importedContentType: .image) { ChatDropItem(drop: .picture($0)) }
    }
}

extension View {
    /// Command-V with files or a picture on the clipboard. A text field only takes text, so the menu's Paste does nothing then.
    func onPasteFiles(isEnabled: Bool, _ add: @escaping (ChatDrop) -> Void) -> some View { background(PasteWatcher(isEnabled: isEnabled, add: add)) }
}

private struct PasteWatcher: NSViewRepresentable {
    let isEnabled: Bool
    let add: (ChatDrop) -> Void

    func makeNSView(context: Context) -> Watcher { Watcher() }
    func updateNSView(_ view: Watcher, context: Context) { view.add = isEnabled ? add : nil }

    final class Watcher: NSView {
        var add: ((ChatDrop) -> Void)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = window == nil ? nil : NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in self?.takes(event) == true ? nil : event }
        }
        isolated deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

        func takes(_ event: NSEvent, from pasteboard: NSPasteboard = .general) -> Bool {
            guard let add, event.window == window, event.charactersIgnoringModifiers == "v",
                  event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command, let drop = pasteboard.chatFiles else { return false }
            add(drop)
            return true
        }
    }
}
