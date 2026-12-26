import AppKit
import SwiftUI
import Testing

/// Draws a view in a window that is never shown and compares it with a stored picture.
///
///     SHELL_COMPARE_SNAPSHOTS=1 swift test --filter ShellUITests.SnapshotTests    // compares with the pictures in this folder
///     SHELL_RECORD_SNAPSHOTS=1 swift test --filter ShellUITests.SnapshotTests     // makes the pictures again; look at them before you keep them
///
/// Two Macs with one version of macOS can still draw a little differently, so nothing is compared until you ask for it.
/// Glass and selected rows need a real screen. In pictures glass is flat and a selected row is black.
@MainActor enum Snapshot {
    /// Text and controls look a little different on each major version of macOS, so pictures count for one only.
    private struct Origin: Codable { var macOS: Int }

    nonisolated static let isRecording = ProcessInfo.processInfo.environment["SHELL_RECORD_SNAPSHOTS"] == "1"
    private nonisolated static let isAsked = ProcessInfo.processInfo.environment["SHELL_COMPARE_SNAPSHOTS"] == "1"
    /// Links resolved, because the tests may run from a package that links to this folder.
    private nonisolated static let folder = URL(filePath: #filePath).resolvingSymlinksInPath().deletingLastPathComponent()
    private nonisolated static let references = folder.appending(path: "References", directoryHint: .isDirectory)
    private nonisolated static let failures = folder.appending(path: "../../../.build/snapshots", directoryHint: .isDirectory).standardizedFileURL
    private nonisolated static let macOS = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
    private nonisolated static let recordedOn = (try? JSONDecoder().decode(Origin.self, from: Data(contentsOf: references.appending(path: "origin.json"))))?.macOS

    nonisolated static var canCompare: Bool { isRecording || isAsked && recordedOn == macOS }
    nonisolated static var whySkipped: Comment {
        guard let recordedOn else { return "There are no pictures to compare with. Record them with SHELL_RECORD_SNAPSHOTS=1." }
        guard isAsked else { return "Pictures are compared only with SHELL_COMPARE_SNAPSHOTS=1." }
        return "The pictures were made on macOS \(recordedOn) and this is macOS \(macOS). Record them again with SHELL_RECORD_SNAPSHOTS=1 to compare here."
    }

    /// With a mouse connected, macOS gives scroll bars a lane of their own, which moves what is beside them.
    private static let hidesScrollBars: Void = {
        let defaults = UserDefaults.standard, domain = UserDefaults.argumentDomain
        defaults.setVolatileDomain(defaults.volatileDomain(forName: domain).merging(["AppleShowScrollBars": "WhenScrolling"]) { $1 }, forName: domain)
    }()

    static func check(_ name: String, _ size: CGSize, dark: Bool, _ view: some View) async throws {
        let picture = try pixels(try await draw(view, size, dark: dark)), png = try #require(Self.png(picture, size))
        let reference = references.appending(path: "\(name).png")
        if isRecording { return try record(png, reference) }

        guard let data = try? Data(contentsOf: reference), let expected = NSBitmapImageRep(data: data) else {
            Issue.record("There is no picture for \(name). Record it with SHELL_RECORD_SNAPSHOTS=1."); return
        }
        let old = try pixels(expected)
        // Another size counts as all of it.
        let (share, marked) = old.count == picture.count ? compare(picture, old) : (1, picture)
        let failure = failures.appending(path: "\(name).png"), diff = failures.appending(path: "\(name).diff.png")
        for old in [failure, diff] { try? FileManager.default.removeItem(at: old) }
        guard share > tolerance else { return }
        try FileManager.default.createDirectory(at: failures, withIntermediateDirectories: true)
        try png.write(to: failure)
        try Self.png(marked, size)?.write(to: diff)
        Issue.record("\(name) looks different: \(share.formatted(.percent.precision(.fractionLength(2)))) of it changed. See \(failure.path) and \(diff.lastPathComponent).")
    }

    // MARK: Drawing

    private static func draw(_ view: some View, _ size: CGSize, dark: Bool) async throws -> NSBitmapImageRep {
        hidesScrollBars
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        // One pixel per point on every screen, which also keeps the files small.
        let picture = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8, samplesPerPixel: 4,
                                                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        // Views read their data and settle after they appear. Done when two pictures in a row are the same.
        var last: Data?
        for _ in 0..<20 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(150))
            if let bytes = picture.bitmapData { bytes.update(repeating: 0, count: picture.bytesPerRow * picture.pixelsHigh) }
            host.cacheDisplay(in: host.bounds, to: picture)
            let now = picture.tiffRepresentation
            if now == last { break }
            last = now
        }
        return picture
    }

    private static func record(_ png: Data, _ reference: URL) throws {
        let files = FileManager.default, origin = references.appending(path: "origin.json")
        // Pictures from another macOS never mix with new ones.
        if (try? JSONDecoder().decode(Origin.self, from: Data(contentsOf: origin)))?.macOS != macOS { try? files.removeItem(at: references) }
        try files.createDirectory(at: references, withIntermediateDirectories: true)
        try JSONEncoder().encode(Origin(macOS: macOS)).write(to: origin)
        try png.write(to: reference)
    }

    // MARK: Comparing

    /// The share of pixels that may differ. A changed word in a small part is more than this.
    private static let tolerance = 0.0005
    /// How far apart two color values, 0 to 255, may be before a pixel counts.
    private static let shade = 24

    /// The share that changed, and the old picture, faint, with what changed in red.
    private static func compare(_ new: [UInt8], _ old: [UInt8]) -> (share: Double, marked: [UInt8]) {
        var marked = old, changed = 0
        for i in stride(from: 0, to: new.count, by: 4) {
            let isChanged = (0..<3).contains { abs(Int(new[i + $0]) - Int(old[i + $0])) > shade }
            if isChanged { changed += 1 }
            for c in 0..<3 { marked[i + c] = isChanged ? (c == 0 ? 255 : 0) : UInt8(170 + Int(old[i + c]) / 3) }
        }
        return (Double(changed * 4) / Double(new.count), marked)
    }

    /// Four bytes a pixel, without see-through parts and in steps of 16 shades, which makes the files much smaller.
    private static func pixels(_ picture: NSBitmapImageRep) throws -> [UInt8] {
        let image = try #require(picture.cgImage), size = CGSize(width: image.width, height: image.height)
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        bytes.withUnsafeMutableBytes { context($0, size)?.draw(image, in: CGRect(origin: .zero, size: size)) }
        return bytes.map { UInt8(min(255, (Int($0) + 8) / 16 * 16)) }
    }

    private static func png(_ pixels: [UInt8], _ size: CGSize) -> Data? {
        var pixels = pixels
        return pixels.withUnsafeMutableBytes { context($0, size)?.makeImage() }.flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }

    private static func context(_ bytes: UnsafeMutableRawBufferPointer, _ size: CGSize) -> CGContext? {
        CGContext(data: bytes.baseAddress, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: Int(size.width) * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    }
}
