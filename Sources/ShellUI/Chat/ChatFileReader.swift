import AppKit
import ImageIO
import PDFKit
import ShellCore
import UniformTypeIdentifiers

/// Turns a file the person adds to a chat into what an agent can use: a picture of a sensible size, or text. The original stays as it is.
nonisolated enum ChatFileReader {
    static let mostFiles = 10
    /// About 60,000 tokens. More belongs in a data table.
    static let mostText = 256 * 1024
    /// Models scale larger pictures down themselves.
    static let mostPixels = 1568
    private static let mostBytes = 100 * 1024 * 1024
    private static let documents: [UTType] = [.rtf, .rtfd] + ["org.openxmlformats.wordprocessingml.document", "com.microsoft.word.doc"].compactMap { UTType($0) }

    @concurrent static func read(_ url: URL) async throws -> ChatFile {
        let isOpen = url.startAccessingSecurityScopedResource()
        defer { if isOpen { url.stopAccessingSecurityScopedResource() } }
        let name = url.lastPathComponent
        let values: URLResourceValues
        do { values = try url.resourceValues(forKeys: [.contentTypeKey, .fileSizeKey, .isDirectoryKey]) }
        catch { throw ShellError(.notFound, String(localized: "“\(name)” is no longer there.")) }
        guard values.fileSize ?? 0 <= mostBytes else { throw ShellError(.invalid, String(localized: "“\(name)” is too large.")) }
        let type = values.contentType ?? .data
        if type.conforms(to: .image), !type.conforms(to: .svg) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { throw unreadable(name) }
            return try picture(source, name: name)
        }
        if type.conforms(to: .pdf) { return try text(PDFDocument(url: url)?.string ?? "", name: name) }
        if documents.contains(where: type.conforms) {
            guard let document = try? NSAttributedString(url: url, options: [:], documentAttributes: nil) else { throw unreadable(name) }
            return try text(document.string, name: name)
        }
        // Many text files have no type of their own, so what is inside decides.
        guard values.isDirectory != true, let data = try? Data(contentsOf: url), !data.prefix(4096).contains(0),
              let words = String(data: data, encoding: .utf8) ?? (type.conforms(to: .text) ? String(data: data, encoding: .windowsCP1252) : nil) else {
            throw ShellError(.invalid, String(localized: "“\(name)” cannot be added."), recovery: String(localized: "Add a picture, a PDF or a text file."))
        }
        return try text(words, name: name)
    }

    /// A picture from the clipboard, or dragged from a web page.
    @concurrent static func read(picture data: Data) async throws -> ChatFile {
        let name = String(localized: "Picture") + ".png"
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw unreadable(name) }
        return try picture(source, name: name)
    }

    private static func unreadable(_ name: String) -> ShellError { ShellError(.invalid, String(localized: "“\(name)” could not be read.")) }

    private static func text(_ text: String, name: String) throws -> ChatFile {
        guard text.contains(where: { !$0.isWhitespace }) else {
            throw ShellError(.invalid, String(localized: "There is no text in “\(name)”."), recovery: String(localized: "Add a picture of it instead."))
        }
        guard text.utf8.count <= mostText else {
            throw ShellError(.invalid, String(localized: "“\(name)” has too much text for a chat."), recovery: String(localized: "Add the part you want to ask about."))
        }
        return ChatFile(ChatAttachment(name: name, kind: .text, type: "text/plain"), data: Data(text.utf8))
    }

    /// Always drawn anew, so a photo does not carry the place where it was taken to an agent.
    private static func picture(_ source: CGImageSource, name: String) throws -> ChatFile {
        guard let image = thumbnail(source, mostPixels) else { throw unreadable(name) }
        let base = name.contains(".") ? String(name[..<name.lastIndex(of: ".")!]) : name
        let isDrawing = CGImageSourceGetType(source).flatMap { UTType($0 as String) } == .png || ![.none, .noneSkipLast, .noneSkipFirst].contains(image.alphaInfo)
        if isDrawing, let png = encoded(image, .png), png.count <= 1_500_000 {
            return ChatFile(ChatAttachment(name: base + ".png", kind: .image, type: "image/png"), data: png)
        }
        guard let jpeg = encoded(onWhite(image) ?? image, .jpeg) else { throw unreadable(name) }
        return ChatFile(ChatAttachment(name: base + ".jpg", kind: .image, type: "image/jpeg"), data: jpeg)
    }

    static func thumbnail(_ source: CGImageSource, _ pixels: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: pixels,
        ] as CFDictionary)
    }

    /// JPEG has no transparency; without this, clear parts turn black.
    private static func onWhite(_ image: CGImage) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let all = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fill(all); context.draw(image, in: all)
        return context.makeImage()
    }

    private static func encoded(_ image: CGImage, _ type: UTType) -> Data? {
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(target) ? data as Data : nil
    }
}

extension NSPasteboard {
    /// Files or a picture to add to a chat. Nil when there is text to paste, or nothing of use.
    var chatFiles: ChatDrop? {
        // A file copied in Finder also carries its name as text.
        if let urls = readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty { return .files(urls) }
        guard string(forType: .string) == nil else { return nil }
        return (data(forType: .png) ?? data(forType: .tiff)).map(ChatDrop.picture)
    }
}

/// What a person drops or pastes.
nonisolated enum ChatDrop: Sendable { case files([URL]), picture(Data) }
