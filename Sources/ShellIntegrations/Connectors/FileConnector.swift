import Foundation
import ShellCore

/// A CSV or JSON file at an https link, read again on every sync.
/// The link takes the place of the token, with an access token after a space when the file needs one.
public struct FileConnector: Connector {
    public let id = "file"
    public var name: String { String(localized: "File link") }
    public var summary: String { String(localized: "A CSV or JSON file on the web.") }
    public let symbol = "link"
    public var auth: ConnectorAuth {
        .token(label: String(localized: "Link to the file"),
               help: String(localized: "An https link to a CSV or JSON file. If the file needs an access token, add it after a space."), helpURL: nil)
    }
    private let http: ConnectorHTTP

    public init() { self.init(http: ConnectorHTTP(service: String(localized: "The file’s server"))) }
    init(http: ConnectorHTTP) { self.http = http }

    /// Checks the link without downloading the file.
    public func verify(token: String) async throws -> String {
        let request = try Self.request(token)
        try Self.refuseWebPage(try await http.headers(request))
        let host = request.url?.host() ?? "", file = request.url?.lastPathComponent ?? ""
        return file.isEmpty || file == "/" ? host : "\(file) (\(host))"
    }

    public func sync(token: String, progress: @escaping @Sendable (Double?, String) -> Void) async throws -> SyncOutput {
        let request = try Self.request(token)
        progress(nil, String(localized: "Downloading…"))
        let (file, response) = try await http.download(request)
        do {
            try Self.refuseWebPage(response)
            let named = file.deletingLastPathComponent().appending(path: "\(UUID().uuidString).\(try Self.fileType(request.url!, response, file))")
            try FileManager.default.moveItem(at: file, to: named)
            return SyncOutput(files: [Self.tableName(request.url!): named])
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    private static func request(_ text: String) throws -> URLRequest {
        let parts = text.split(whereSeparator: \.isWhitespace)
        guard (1...2).contains(parts.count), let url = URL(string: String(parts[0])), url.scheme?.lowercased() == "https", url.host()?.isEmpty == false else {
            throw ShellError(.invalid, String(localized: "Enter a link that starts with https://."))
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        if parts.count == 2 { request.setValue("Bearer \(parts[1])", forHTTPHeaderField: "Authorization") }
        return request
    }

    /// Mostly a sign-in page, or a preview page around the file.
    private static func refuseWebPage(_ response: HTTPURLResponse) throws {
        guard response.mimeType != "text/html" else {
            throw ShellError(.invalid, String(localized: "This link opens a web page, not a CSV or JSON file."), recovery: String(localized: "Use the file’s direct download link."))
        }
    }

    private static func fileType(_ url: URL, _ response: HTTPURLResponse, _ file: URL) throws -> String {
        let known = ["csv", "tsv", "json", "jsonl", "ndjson"]
        for name in [url.pathExtension.lowercased(), URL(filePath: response.suggestedFilename ?? "").pathExtension.lowercased()] where known.contains(name) { return name }
        switch response.mimeType {
        case "text/csv": return "csv"
        case "text/tab-separated-values": return "tsv"
        case "application/json", "application/x-ndjson": return "json"
        default: break
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let start = String(decoding: try handle.read(upToCount: 64) ?? Data(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines.union(["\u{FEFF}"]))
        return start.hasPrefix("{") || start.hasPrefix("[") ? "json" : "csv"
    }

    static func tableName(_ url: URL) -> String {
        let name = tableSlug(url.deletingPathExtension().lastPathComponent)
        return name.isEmpty ? "file" : "file_\(name)"
    }
}

/// "Q3 Sales (EU)" becomes "q3_sales_eu", so a table can be queried without quotes.
func tableSlug(_ text: String) -> String {
    text.lowercased().split { !($0.isLetter || $0.isNumber) }.joined(separator: "_")
}
