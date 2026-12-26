import Foundation
import ShellCore
import UniformTypeIdentifiers
import WebKit

/// Serves one folder at `shell-web://local/`, and nothing outside it. With `media`, the pictures, films and sounds in that folder are at
/// `shell-web://local/files/<name>`. Only those: a page or script that somebody put there is not served.
final class FolderSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "shell-web"
    private let folder: URL
    private let media: URL?
    private let policy: String
    private var running: [ObjectIdentifier: Task<Void, Never>] = [:]

    init(folder: URL, media: URL? = nil, allowedHosts: Set<String>) {
        self.folder = folder.resolvingSymlinksInPath().standardizedFileURL
        self.media = media
        policy = Self.policy(allowedHosts)
    }

    /// The page's Content Security Policy. This is what keeps it off the network.
    static func policy(_ allowedHosts: Set<String>) -> String {
        let own = "\(scheme)://local", remote = allowedHosts.sorted().map { " https://\($0)" }.joined()
        return ["default-src \(own) data: blob:\(remote)", "script-src \(own) 'unsafe-inline' 'wasm-unsafe-eval' blob:", "style-src \(own) 'unsafe-inline'\(remote)",
                "object-src 'none'", "base-uri \(own)", "form-action \(own)"].joined(separator: "; ")
    }

    /// The file for a page's address. Nil when it is missing or outside the folder, also through a link inside it.
    func file(for url: URL) -> URL? {
        guard url.host() == "local" else { return nil }
        let path = url.path(percentEncoded: false)
        guard let media, path.hasPrefix("/files/") else { return Self.file(path, in: folder) }
        // The folder may be made later than the panel, so links in its own address are followed now.
        guard let file = Self.file(String(path.dropFirst("/files/".count)), in: media.resolvingSymlinksInPath().standardizedFileURL),
              let type = UTType(filenameExtension: file.pathExtension), type.conforms(to: .image) || type.conforms(to: .audiovisualContent),
              // A drawing in SVG can hold a script, and it would run as the page.
              !type.conforms(to: .svg) else { return nil }
        return file
    }

    private static func file(_ path: String, in folder: URL) -> URL? {
        let file = folder.appending(path: path).resolvingSymlinksInPath().standardizedFileURL
        let path = file.path(percentEncoded: false), root = folder.path(percentEncoded: false)
        guard path.hasPrefix(root.hasSuffix("/") ? root : root + "/"), (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return nil }
        return file
    }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, let file = file(for: url) else {
            ShellLog.logger("web").error("Missing: \(task.request.url?.path() ?? "", privacy: .public)")
            // A missing page has to fail visibly; a missing part of a page is an ordinary 404.
            // An NSError, because WebKit sends it through another process and only these keep their text.
            if task.request.url == task.request.mainDocumentURL {
                task.didFailWithError(NSError(domain: "ShellWeb", code: 404, userInfo: [NSLocalizedDescriptionKey: String(localized: "This page is missing from the app.")]))
            } else { respond(task, status: 404, type: "text/plain", data: Data()) }
            return
        }
        let id = ObjectIdentifier(task), wanted = task.request.value(forHTTPHeaderField: "Range")
        running[id] = Task {
            let data = await Task.detached { try? Data(contentsOf: file, options: .mappedIfSafe) }.value
            // Answering a task WebKit has stopped raises an exception.
            guard !Task.isCancelled else { return }
            guard let data else { running[id] = nil; respond(task, status: 500, type: "text/plain", data: Data()); return }
            // A film is asked for in parts. Without them WebKit plays nothing and cannot jump.
            let part = wanted.flatMap { Self.part($0, of: data.count) }
            guard start(task, status: part == nil ? 200 : 206, type: Self.type(of: file), size: part?.count ?? data.count,
                        more: part.map { ["Content-Range": "bytes \($0.lowerBound)-\($0.upperBound - 1)/\(data.count)"] } ?? [:]) else { return }
            let whole = part ?? 0..<data.count
            for from in stride(from: whole.lowerBound, to: whole.upperBound, by: Self.piece) {
                task.didReceive(data.subdata(in: from..<min(from + Self.piece, whole.upperBound)))
                // WebKit stops asking for a part as soon as it has enough of it, and has to get a turn to say so.
                await Task.yield()
                guard !Task.isCancelled else { return }
            }
            running[id] = nil
            task.didFinish()
        }
    }
    private static let piece = 1 << 20

    /// The bytes that a `Range` header asks for. Nil for one that names several parts or none in the file, which then gets the whole file.
    static func part(_ header: String, of size: Int) -> Range<Int>? {
        guard let match = header.wholeMatch(of: /bytes=(\d*)-(\d*)/), size > 0 else { return nil }
        switch (Int(match.1), Int(match.2)) {
        case (let from?, let to): return from < size && from <= to ?? from ? from..<min(size, (to ?? size - 1) + 1) : nil
        case (nil, let last?): return last > 0 ? max(0, size - last)..<size : nil
        case (nil, nil): return nil
        }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) { running.removeValue(forKey: ObjectIdentifier(task))?.cancel() }

    /// macOS knows no type for these three, and WebAssembly loads only with the right one.
    private static func type(of file: URL) -> String {
        let name = file.pathExtension.lowercased()
        return ["wasm": "application/wasm", "woff": "font/woff", "woff2": "font/woff2"][name]
            ?? UTType(filenameExtension: name)?.preferredMIMEType ?? "application/octet-stream"
    }

    private func respond(_ task: any WKURLSchemeTask, status: Int, type: String, data: Data) {
        guard start(task, status: status, type: type, size: data.count) else { return }
        task.didReceive(data); task.didFinish()
    }

    private func start(_ task: any WKURLSchemeTask, status: Int, type: String, size: Int, more: [String: String] = [:]) -> Bool {
        let isText = type.hasPrefix("text/") || type.hasSuffix("javascript") || type.hasSuffix("json")
        let fields = ["Content-Type": type + (isText ? "; charset=utf-8" : ""), "Content-Length": String(size), "Accept-Ranges": "bytes",
                      "Content-Security-Policy": policy, "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff"]
        guard let url = task.request.url,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields.merging(more) { $1 }) else { return false }
        task.didReceive(response)
        return true
    }
}
