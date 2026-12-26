import Foundation
import ShellCore

/// One connector as a file. docs/connections.md explains the format. Text with `{{ … }}` is a template.
struct ConnectorFile: Decodable, Sendable {
    struct Source: Decodable, Sendable { let from: String, version: String, commit: String?, licence: String, docs: String? }

    struct Field: Decodable, Sendable {
        struct Option: Decodable, Sendable { let value: String, label: String }
        struct Rule: Decodable, Sendable { let digits: Bool?, length: Int?, message: String }
        /// A list the provider gives after sign-in, such as the person's organisations.
        struct Choices: Decodable, Sendable { let request: Request, records: Records, when: String?, value: String, label: String }
        let key: String, label: String, kind: ConnectorField.Kind
        let help: String?, placeholder: String?, `default`: String?, options: [Option]?, required: Bool?, allowCustom: Bool?, rule: Rule?, choices: Choices?
    }

    struct Auth: Decodable, Sendable {
        enum Kind: String, Decodable, Sendable {
            case none, bearer, basic, oauth
            case apiKey = "api_key", clientCredentials = "client_credentials", refreshToken = "refresh_token", tokenLogin = "token_login"
        }
        let type: Kind
        let token: String?, username: String?, password: String?, `in`: String?, name: String?, value: String?
        let tokenUrl: String?, clientId: String?, clientSecret: String?, refreshToken: String?, clientAuth: String?, scope: String?, tokenField: String?, header: String?
        let loginUrl: String?, bodyFormat: String?, body: [String: String]?, tokenPath: String?
        var templates: [String] { [token, username, password, value, clientId, clientSecret, refreshToken].compactMap(\.self) + (body.map { Array($0.values) } ?? []) }
    }

    struct OAuth: Decodable, Sendable { let authorize: URL, token: URL, register: URL?, scopes: [String], secret: Bool, basic: Bool? }

    struct HTTP: Decodable, Sendable { let baseUrl: String, headers: [String: String]?, timeoutSeconds: Double? }

    /// One text, or several under the same name.
    enum Param: Decodable, Sendable {
        case one(String), many([String])
        init(from decoder: any Decoder) throws {
            let value = try decoder.singleValueContainer()
            self = if let text = try? value.decode(String.self) { .one(text) } else { .many(try value.decode([String].self)) }
        }
        var texts: [String] { switch self { case .one(let text): [text]; case .many(let texts): texts } }
    }

    struct Request: Decodable, Sendable {
        let url: String, method: String?, params: [String: Param]?, headers: [String: String]?, form: [String: String]?, json: Value?, budget: String?, idempotent: Bool?
    }

    struct Records: Decodable, Sendable {
        var path: String?, when: String?, field: String?, nested: String?, filter: String?
        /// The service leaves the list out when it is empty.
        var mayBeMissing: Bool?
    }

    struct Paginator: Decodable, Sendable {
        enum Kind: String, Decodable, Sendable { case nextUrl = "next_url", cursor, page, offset }
        let type: Kind
        let from: String?, samePath: Bool?, token: String?, params: [String: String]?, form: [String: String]?, json: [String: String]?, stopWhen: String?
        let param: String?, start: Int?, sizeParam: String?, size: Int?, limitParam: String?, limit: Int?, location: String?
    }

    struct Check: Decodable, Sendable {
        let request: Request, expect: String?, message: String?
        /// Says which account a reply is about, where the usual fields don't.
        var account: String?
    }

    struct Budget: Decodable, Sendable {
        struct Rule: Decodable, Sendable { let requests: Int?, per: String?, concurrent: Int? }
        let rules: [Rule]
    }

    struct Errors: Decodable, Sendable {
        struct Rule: Decodable, Sendable { let status: [Int]?, when: String?, category: String, message: String?, waitSeconds: String? }
        let messagePath: String?, rules: [Rule]?, defaultMessage: String?, maxWaitSeconds: Double?, onSuccess: String?
    }

    struct Stream: Decodable, Sendable {
        struct Embedded: Decodable, Sendable { let records: String, when: String?, only: Bool?, index: String? }
        struct Parent: Decodable, Sendable { let request: Request, records: Records?, paginator: Paginator?, embedded: Embedded? }
        struct Each: Decodable, Sendable {
            struct From: Decodable, Sendable { let stream: String, column: String }
            let values: [String]?, config: String?, from: From?
        }
        struct Lookup: Decodable, Sendable { let batch: Int, id: String, results: String, key: String, into: String, request: Request }
        struct Split: Decodable, Sendable {
            struct Slices: Decodable, Sendable { let key: String, rows: Int }
            let when: String?, onStatus: [Int]?, minMinutes: Int?, slices: Slices?
        }
        struct Window: Decodable, Sendable { let stepDays: Int, backfillStepDays: Int?, zone: String?, split: Split? }
        struct Incremental: Decodable, Sendable {
            let start: String, cursorField: String?, lookbackDays: Int?, maxLookbackDays: Int?, window: Window?
            /// Read from the start every time.
            let whole: Bool?
        }
        let name: String, title: String, `default`: Bool?, when: String?, forEachTableIn: String?
        let each: Each?, parent: Parent?, request: Request?, records: Records?, paginator: Paginator?, lookup: Lookup?, incremental: Incremental?
        let columns: [String: Column]?, columnsAndRecord: Bool?
        let table: String, schema: [String: [String]]?, keys: [String]?, keepUnlisted: Bool?, replaceDaysOf: String?
    }

    let format: Int, id: String, name: String, summary: String, category: ConnectorCategory, status: ConnectorStatus, tier: Int, source: Source
    let hosts: [String], fields: [Field], vars: [[String]]?, auth: Auth, oauth: OAuth?, http: HTTP, check: Check
    let limits: [String: Budget]?, errors: Errors?, streams: [Stream]

    static func read(_ data: Data) throws -> ConnectorFile {
        let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(ConnectorFile.self, from: data)
    }
}

/// How one column is made from a record.
final class Column: Decodable, Sendable {
    enum Paths: Decodable, Sendable {
        case one(String), first([String])
        init(from decoder: any Decoder) throws {
            let value = try decoder.singleValueContainer()
            self = if let path = try? value.decode(String.self) { .one(path) } else { .first(try value.decode([String].self)) }
        }
    }
    struct Pick: Decodable, Sendable { let from: String, `where`: String, `is`: String, value: String }
    struct Digest: Decodable, Sendable { let prefix: String?, separator: String?, skipEmpty: Bool? }
    struct Keys: Decodable, Sendable { let stripPrefix: String?, drop: [String]? }

    let from: Paths?, value: Value?, config: String?, run: String?, parent: String?, partition: String?, record: Bool?, pick: Pick?, now: String?, md5: [String]?, md5Text: Digest?
    let `as`: String?, wallClockZone: String?, format: String?, dateInZone: String?, keys: Keys?, emptyAsNull: Bool?, falsyAsNull: Bool?, trim: Bool?, lower: Bool?
    let map: [String: Value]?, afterLast: String?, divide: Double?, multiply: Double?, to: String?, join: String?, pluck: [String]?
    let columns: [String: Column]?, items: [String: Column]?, otherwise: Column?, nullUnless: String?, nullUnlessIs: [String]?
}
