import Foundation
import ShellCore

/// GitHub repositories, and the issues and pull requests updated in the last 90 days.
public struct GitHubConnector: Connector {
    public enum SignIn: Sendable, Hashable {
        /// A personal access token.
        case token
        /// The person's own OAuth app. Without the `repo` scope GitHub returns public repositories only; `repo` also allows writing.
        case oauth(scopes: [String] = ["read:user"])
    }

    public let id = "github"
    public let name = "GitHub"
    public var summary: String { String(localized: "Your repositories and recent issues.") }
    public let symbol = "chevron.left.forwardslash.chevron.right"
    public let category = ConnectorCategory.platforms
    public let auth: ConnectorAuth
    private let http: ConnectorHTTP
    private static let api = URL(string: "https://api.github.com")!
    /// 100 rows each, so an account with a huge history still finishes.
    private static let maxPages = 50

    public init(signIn: SignIn = .token) { self.init(signIn: signIn, http: ConnectorHTTP(service: "GitHub")) }

    init(signIn: SignIn = .token, http: ConnectorHTTP) {
        self.http = http
        auth = switch signIn {
        case .token:
            .token(label: String(localized: "Personal access token"), help: String(localized: "Create a token that can read Metadata and Issues."),
                   helpURL: URL(string: "https://github.com/settings/personal-access-tokens/new"))
        case .oauth(let scopes):
            .oauth(OAuthProvider(authorizeURL: URL(string: "https://github.com/login/oauth/authorize")!,
                                 tokenURL: URL(string: "https://github.com/login/oauth/access_token")!,
                                 scopes: scopes, needsClientSecret: true, registerURL: URL(string: "https://github.com/settings/applications/new"),
                                 redirect: .loopback))
        }
    }

    public func verify(token: String) async throws -> String {
        let (user, _) = try await http.json(request(Self.api.appending(path: "user"), token))
        guard let login = user["login"]?.stringValue else { throw ShellError(.failed, String(localized: "GitHub sent a reply that could not be read.")) }
        return login
    }

    public func sync(token: String, progress: @escaping @Sendable (Double?, String) -> Void) async throws -> SyncOutput {
        progress(nil, String(localized: "Reading repositories…"))
        let repositories = try await all("user/repos", ["sort": "updated"], token) {
            progress(nil, String(localized: "\($0) repositories read"))
        }
        let since = Date.now.addingTimeInterval(-90 * 86_400).formatted(.iso8601)
        progress(nil, String(localized: "Reading issues…"))
        let issues = try await all("issues", ["filter": "all", "state": "all", "sort": "updated", "since": since], token) {
            progress(nil, String(localized: "\($0) issues read"))
        }
        return SyncOutput(tables: ["github_repositories": repositories.map(Self.repository), "github_issues": issues.map(Self.issue)])
    }

    private func request(_ url: URL, _ token: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        return request
    }

    private func all(_ path: String, _ query: [String: String], _ token: String, progress: (Int) -> Void) async throws -> [JSONValue] {
        var next: URL? = Self.api.appending(path: path).appending(queryItems: query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            + [URLQueryItem(name: "per_page", value: "100")])
        // A row that changes while the pages are read moves to the top, so the last one of a page comes again on the next.
        var rows: [JSONValue] = [], seen: Set<JSONValue> = [], pages = 0
        while let url = next, pages < Self.maxPages {
            let (page, response) = try await http.json(request(url, token))
            guard let items = page.arrayValue else { throw ShellError(.failed, String(localized: "GitHub sent a reply that could not be read.")) }
            rows += items.filter { $0["id"].map { seen.insert($0).inserted } ?? true }; pages += 1
            progress(rows.count)
            next = Self.nextPage(response.value(forHTTPHeaderField: "Link"))
        }
        return rows
    }

    /// `<https://api.github.com/…&page=2>; rel="next", <…>; rel="last"`. The token goes to GitHub's own host only.
    static func nextPage(_ link: String?) -> URL? {
        guard let part = link?.split(separator: ",").first(where: { $0.contains("rel=\"next\"") }),
              let start = part.firstIndex(of: "<"), let end = part.firstIndex(of: ">"), start < end,
              let url = URL(string: String(part[part.index(after: start)..<end])), url.scheme == "https", url.host == api.host else { return nil }
        return url
    }

    private static func repository(_ r: JSONValue) -> [String: JSONValue] {
        row(r, ["id", "name", "full_name", "description", "private", "fork", "archived", "language", "default_branch", "created_at", "updated_at", "pushed_at"],
            ["stars": r["stargazers_count"], "forks": r["forks_count"], "open_issues": r["open_issues_count"], "url": r["html_url"], "owner": r["owner"]?["login"]])
    }

    private static func issue(_ i: JSONValue) -> [String: JSONValue] {
        func names(_ list: String, _ field: String) -> JSONValue {
            .string((i[list]?.arrayValue ?? []).compactMap { $0[field]?.stringValue }.joined(separator: ", "))
        }
        return row(i, ["id", "number", "title", "state", "comments", "created_at", "updated_at", "closed_at"],
                   ["repository": i["repository"]?["full_name"], "is_pull_request": .bool(i["pull_request"] != nil), "author": i["user"]?["login"],
                    "assignees": names("assignees", "login"), "labels": names("labels", "name"), "url": i["html_url"]])
    }

    private static func row(_ value: JSONValue, _ same: [String], _ renamed: [String: JSONValue?]) -> [String: JSONValue] {
        Dictionary(uniqueKeysWithValues: same.map { ($0, value[$0] ?? .null) }).merging(renamed.mapValues { $0 ?? .null }) { $1 }
    }
}
