import AVFoundation
import Foundation
import ImageIO
import ShellCore
import UniformTypeIdentifiers

/// The app's own folder for the photos, films and sounds in notes. A note names one as `files/<name>`, which the editor page shows and
/// nothing else can read. Outside the app such a name says nothing, so a text that leaves the app carries its files inside it.
public nonisolated struct PhotoFolder: Sendable {
    public struct Photo: Codable, Sendable, Equatable { public var src: String, alt: String }
    public let folder: URL
    private static let largest = 50_000_000
    /// Films and sounds that WebKit plays. The page knows them by the same endings, in `mediaOf` of addresses.ts.
    static let films: Set = ["mp4", "m4v", "mov"], sounds: Set = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "caf", "flac"]
    private static let largestFilm = 2_000_000_000
    /// A film above this stays out of a text that leaves the app: as text it is a third larger again, and few programs open that.
    static let largestInside = 25_000_000

    public init(_ folder: URL) { self.folder = folder }

    // MARK: Adding

    @concurrent public func add(contentsOf file: URL) async throws -> Photo {
        let type = try file.resourceValues(forKeys: [.contentTypeKey]).contentType ?? UTType(filenameExtension: file.pathExtension)
        guard type?.conforms(to: .audiovisualContent) == true else { return try save(try Data(contentsOf: file, options: .mappedIfSafe), name: file.lastPathComponent) }
        return try await copy(file)
    }

    /// Copies a film or a sound. It is never read into memory.
    private func copy(_ file: URL) async throws -> Photo {
        let kind = file.pathExtension.lowercased(), isKnown = Self.films.contains(kind) || Self.sounds.contains(kind)
        guard isKnown, (try? await AVURLAsset(url: file).load(.isPlayable)) == true else {
            throw ShellError(.invalid, String(localized: "“\(file.lastPathComponent)” cannot be played in a note. Save it as MP4, MOV, MP3 or M4A first."))
        }
        guard try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 <= Self.largestFilm else {
            throw ShellError(.invalid, String(localized: "“\(file.lastPathComponent)” is too large. A video or sound can have up to 2 GB."))
        }
        try makeFolder()
        let name = "\(UUID().uuidString).\(kind)", place = folder.appending(path: name)
        try FileManager.default.copyItem(at: file, to: place)
        // A copy keeps the date of the original, and `removeUnused` goes by when the file came here.
        try FileManager.default.setAttributes([.creationDate: Date.now, .posixPermissions: 0o600], ofItemAtPath: place.path)
        return Photo(src: "files/\(name)", alt: file.deletingPathExtension().lastPathComponent)
    }

    private func makeFolder() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
    @concurrent public func add(_ data: Data, name: String) async throws -> Photo { try save(data, name: name) }

    /// Only what macOS can read as a picture, in a format that every browser shows too.
    private func save(_ data: Data, name: String) throws -> Photo {
        guard data.count <= Self.largest else { throw ShellError(.invalid, String(localized: "This photo is too large. A photo can have up to 50 MB.")) }
        // Drawing it is the only way to know: half a file also calls itself complete.
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceCreateImageAtIndex(source, 0, nil)?.dataProvider?.data != nil,
              let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) }), type.conforms(to: .image) else {
            throw ShellError(.invalid, String(localized: "This file is not a photo that can be shown."))
        }
        var kind = type, bytes = data
        if ![.png, .jpeg, .gif, .webP].contains(type) {
            // A photo from an iPhone stays small as JPEG. Anything else may have see-through parts.
            kind = type.conforms(to: .heic) || type.conforms(to: .heif) ? .jpeg : .png
            let result = NSMutableData()
            guard let made = CGImageDestinationCreateWithData(result, kind.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
            CGImageDestinationAddImageFromSource(made, source, 0, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
            guard CGImageDestinationFinalize(made) else { throw ShellError(.invalid, String(localized: "This file is not a photo that can be shown.")) }
            bytes = result as Data
        }
        try makeFolder()
        let file = "\(UUID().uuidString).\(kind.preferredFilenameExtension ?? "png")"
        try bytes.write(to: folder.appending(path: file), options: .atomic)
        let title = (name as NSString).deletingPathExtension
        // The name of every pasted picture.
        return Photo(src: "files/\(file)", alt: title == "image" ? "" : title)
    }

    // MARK: Out of the app and back

    private static var reference: Regex<(Substring, Substring)> { /files\/([0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}\.[a-z0-9]{3,4})/ }

    /// The text with every photo, film and sound inside it. A very large film stays outside, and then only its name is left.
    public func embedding(_ text: String) -> String {
        text.replacing(Self.reference) { match in
            let file = folder.appending(path: String(match.1))
            guard !isTooLarge(file), let data = try? Data(contentsOf: file) else { return String(match.0) }
            let type = UTType(filenameExtension: String(match.1.split(separator: ".").last ?? ""))?.preferredMIMEType ?? "image/png"
            return "data:\(type);base64,\(data.base64EncodedString())"
        }
    }

    /// How many files `embedding` leaves out of this text.
    public func leftOut(of text: String) -> Int {
        Set(text.matches(of: Self.reference).map { String($0.1) }).count { isTooLarge(folder.appending(path: $0)) }
    }
    private func isTooLarge(_ file: URL) -> Bool { (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).map { $0 > Self.largestInside } ?? false }

    /// The text with the files inside it kept as files again. One that cannot be read stays as it is.
    public func takingIn(_ text: String) -> String {
        var result = "", rest = text[...]
        while let start = rest.firstRange(of: /data:(?:image|video|audio)\//) {
            result += rest[..<start.lowerBound]
            let end = rest[start.lowerBound...].utf8.firstIndex { !Self.mayBeInAddress($0) } ?? rest.endIndex
            let address = rest[start.lowerBound..<end]
            let photo = address.range(of: ";base64,").flatMap { comma in
                Data(base64Encoded: String(address[comma.upperBound...])).flatMap { try? keep($0, type: String(address[..<comma.lowerBound].dropFirst("data:".count))) }
            }
            result += photo?.src ?? String(address)
            rest = rest[end...]
        }
        return result + rest
    }
    private func keep(_ data: Data, type: String) throws -> Photo {
        guard !type.hasPrefix("image/") else { return try save(data, name: "image") }
        guard let known = UTType(mimeType: type), !data.isEmpty, data.count <= Self.largest,
              let kind = Self.films.union(Self.sounds).sorted().first(where: { UTType(filenameExtension: $0) == known }) else {
            throw ShellError(.invalid, String(localized: "This file cannot be played in a note."))
        }
        try makeFolder()
        let file = "\(UUID().uuidString).\(kind)"
        try data.write(to: folder.appending(path: file), options: .atomic)
        return Photo(src: "files/\(file)", alt: "")
    }
    private static func mayBeInAddress(_ letter: UInt8) -> Bool {
        switch letter { case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"): true
        default: "+/=;,:.-".utf8.contains(letter) }
    }

    // MARK: Tidying

    /// Deletes files that none of these texts name. One from the last day stays, because a text may just be on its way.
    @concurrent public func removeUnused(in texts: [String], olderThan age: TimeInterval = 86_400) async {
        let used = Set(texts.flatMap { $0.matches(of: Self.reference).map { String($0.1) } })
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? [] {
            guard "files/\(file.lastPathComponent)".wholeMatch(of: Self.reference) != nil, !used.contains(file.lastPathComponent),
                  let made = try? file.resourceValues(forKeys: [.creationDateKey]).creationDate, -made.timeIntervalSinceNow > age else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }
}
