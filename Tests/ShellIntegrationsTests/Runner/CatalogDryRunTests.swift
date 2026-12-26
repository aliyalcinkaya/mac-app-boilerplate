import Foundation
import ShellCore
@testable import ShellIntegrations
import Synchronization
import Testing

/// Reads each table of each connector from made-up answers of the shape its file expects. This finds a file whose addresses, templates or columns the runner can't work with,
/// and one that can't go on from its own last sync. It can't show that the real service answers this way. One at a time, so that tests that wait for each other keep a processor.
@Suite(.serialized) struct CatalogDryRunTests {
    static let ids = connectorFiles.map { $0.deletingPathExtension().lastPathComponent }.sorted()

    /// A service that writes the time another way needs an entry in `written`.
    private static let moment = "2026-10-01T08:00:00Z"
    private static let written: [String: Value] = [:]

    @Test(arguments: ids) func syncsEveryTableTwice(id: String) async throws {
        let kit = try Kit(id)
        for stream in kit.file.streams {
            let folder = newFolder(); defer { try? FileManager.default.removeItem(at: folder) }
            let clock = Clock(), chain = kit.chain(stream), kept = stream.when == nil && stream.records?.filter == nil && stream.records?.when == nil && stream.incremental?.window?.split == nil
            do {
                var counts: [Int] = []
                for _ in 1...2 {
                    // Only the first sync asks whose key it is.
                    let rows = try await kit.connector(clock, (counts.isEmpty ? [.object([:])] : []) + chain).rows(kit.token(stream), folder: folder)
                    #expect(!rows.isEmpty, "\(id) \(stream.name)")
                    if kept { #expect(rows.values.allSatisfy { !$0.isEmpty }, "\(id) \(stream.name) has no row") }
                    counts.append(rows.values.map(\.count).max() ?? 0)
                    clock.pass(86_400)
                }
                // A reading of each day adds a row; anything else is the same row again.
                let isDaily = stream.keys?.contains { kit.column($0, of: stream)["now"].text != nil } == true
                // A row named after the window it was read in is new when the second sync looks back to other windows.
                if stream.keys != nil, kept, stream.keys?.contains(where: { kit.column($0, of: stream)["run"].text == "window_first" }) != true { #expect(counts[1] == counts[0] * (isDaily ? 2 : 1), "\(id) \(stream.name) has \(counts) rows") }
                if stream.incremental?.cursorField != nil, stream.incremental?.window == nil {
                    let state = try #require(Value(json: Data(contentsOf: folder.appending(path: "state.json"))))
                    let cursor = state["tables"][stream.table]["cursor"].text
                    #expect(cursor.flatMap { Moment.read(.string($0)) } == Moment.parse(Self.moment), "\(id) \(stream.name) goes on from \(cursor ?? "nothing")")
                }
            } catch { Issue.record("\(id) \(stream.name): \((error as? ShellError)?.message ?? "\(error)")") }
        }
    }

    /// A reply without the table's list is a mistake, unless the file says the service leaves an empty list out.
    @Test(arguments: ids) func noticesAMissingList(id: String) async throws {
        let kit = try Kit(id)
        for stream in kit.file.streams where stream.records?.path?.isEmpty == false && stream.records?.when == nil && stream.request != nil && stream.when == nil && stream.parent?.embedded == nil {
            let reply = Value.object(["unexpected": .bool(true)]), above = kit.chain(stream).dropLast(stream.lookup == nil ? 1 : 2)
            do {
                let rows = try await kit.connector(Clock(), above + [reply], last: reply).rows(kit.token(stream))
                #expect(stream.records?.mayBeMissing == true && rows.values.allSatisfy(\.isEmpty), "\(id) \(stream.name) takes a reply without its list as an empty one")
            } catch { #expect(stream.records?.mayBeMissing != true, "\(id) \(stream.name): \(error)") }
        }
    }

    /// Whatever number a service sends, it is a value or an error, never the end of the app.
    @Test(arguments: ids) func survivesNumbersOutOfRange(id: String) async throws {
        let kit = try Kit(id)
        for stream in kit.file.streams {
            for number in [Value.double(1e300), .double(-1e300), .int(.max), .int(.min)] {
                _ = try? await kit.connector(Clock(), kit.chain(stream, number: number)).rows(kit.token(stream))
            }
        }
    }

    /// Every table whose next page is named by one plain field of the reply reads on after a page without records.
    @Test func readsOnAfterAnEmptyPage() async throws {
        var tables = 0
        for id in Self.ids {
            let kit = try Kit(id)
            for stream in kit.file.streams where stream.parent == nil && stream.each == nil && stream.lookup == nil && stream.when == nil && stream.incremental?.window == nil && stream.records?.filter == nil && stream.records?.when == nil {
                guard let paginator = stream.paginator, let text = paginator.token ?? paginator.from, let match = text.wholeMatch(of: /\{\{ response((?:\.[A-Za-z_]\w*)+)(?: or '')? \}\}/),
                      let request = stream.request, let key = stream.keys?.first, kit.column(key, of: stream).isMissing else { continue }
                let path = String(match.1).split(separator: ".").map(String.init), step = Mutex(0), full = kit.chain(stream).last!, asked = Mutex<[URL]>([])
                // The list may be the whole reply, with no room for a next page.
                guard full.fields != nil else { continue }
                var connector = kit.connector(Clock(), [])
                connector.transport = Transport { sent, _ in
                    if let token = kit.signIn(sent) { return kit.reply(sent, token) }
                    let n = step.withLock { $0 += 1; return $0 }
                    asked.withLock { $0.append(sent.url!) }
                    var body = n == 2 ? kit.chain(stream, isEmpty: true).last! : n == 3 ? kit.chain(stream, name: "2").last! : full
                    if n < 3 {
                        let first = asked.withLock { $0[0] }
                        body.set(.string(paginator.type == .cursor ? "next\(n)" : "https://\(first.host()!)\(first.path())?next=\(n)"), at: path[...])
                    }
                    return kit.reply(sent, body)
                }
                do {
                    let rows = try await connector.rows(kit.token(stream))[stream.table] ?? []
                    // Some files stop at an empty page because the service names a next one for ever.
                    let ends = paginator.stopWhen?.contains("page.records") == true
                    #expect(rows.count == (ends ? 1 : 2) || paginator.stopWhen != nil && !ends, "\(id) \(stream.name) has \(rows.count) rows for \(request.url)")
                    tables += 1
                } catch { Issue.record("\(id) \(stream.name): \((error as? ShellError)?.message ?? "\(error)")") }
            }
        }
        #expect(tables > 0)
    }

    /// One connector, and answers for it.
    private struct Kit: Sendable {
        let id: String, base: DeclaredConnector, tables: [String: Value]
        var file: ConnectorFile { base.file }

        init(_ id: String) throws {
            let address = try connectorFile(id)
            self.id = id; base = try ConnectorCatalog.read(address)
            tables = Dictionary(uniqueKeysWithValues: Value(json: try Data(contentsOf: address))!["streams"].items!.map { ($0["name"].asText, $0) })
        }

        /// Gives `answers` in the order the requests come, then `last`.
        func connector(_ clock: Clock, _ answers: [Value], last: Value = .array([])) -> DeclaredConnector {
            let turn = Mutex(0)
            var connector = base
            connector.pace = clock.pace
            connector.transport = Transport { request, _ in
                if let token = signIn(request) { return reply(request, token) }
                return reply(request, turn.withLock { turn in defer { turn += 1 }; return turn < answers.count ? answers[turn] : last })
            }
            return connector
        }

        func reply(_ request: URLRequest, _ body: Value) -> (Data, HTTPURLResponse) {
            (Data(body.json.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: [:])!)
        }

        func column(_ name: String, of stream: ConnectorFile.Stream) -> Value { tables[stream.name]?["columns"][name] ?? .undefined }

        func token(_ stream: ConnectorFile.Stream) -> String {
            var answers = answers
            if stream.forEachTableIn == nil { answers["tables_to_read"] = stream.name }
            return ConnectorForm.token(answers, accessToken: file.oauth == nil ? nil : "access")
        }

        /// The answers to give, in the order a sync asks: the table it goes through, the list above, then its own.
        func chain(_ stream: ConnectorFile.Stream, name: String = "1", number: Value? = nil, isEmpty: Bool = false) -> [Value] {
            var made: [Value] = []
            if let from = stream.each?.from, let source = file.streams.first(where: { $0.name == from.stream }) { made += chain(source) }
            let own = row(stream, name, number)
            if let parent = stream.parent {
                var above: Value = .object(["id": .string("1")])
                for match in (tables[stream.name]?.json ?? "").matches(of: /parent\.([a-zA-Z0-9_.]+)/) where above.at(String(match.1)).isMissing { above.set(.string("1"), at: match.1.split(separator: ".").map(String.init)[...]) }
                if let cursor = stream.incremental?.cursorField, let field = column(cursor, of: stream)["parent"].text { above.set(moment, at: field.split(separator: ".").map(String.init)[...]) }
                if let embedded = parent.embedded { above.set(.array([own]), at: embedded.records.split(separator: ".").map(String.init)[...]) }
                made.append(place(above, parent.records))
            }
            if stream.request != nil { made.append(place(own, stream.records, isEmpty: isEmpty)) }
            if let lookup = stream.lookup {
                var found = own
                found.set(own.at(lookup.id), at: lookup.key.split(separator: ".").map(String.init)[...])
                var body: Value = .object([:])
                body.set(.array([found]), at: lookup.results.split(separator: ".").map(String.init)[...])
                made.append(body)
            }
            return made
        }

        private var moment: Value { CatalogDryRunTests.written[id] ?? .string(CatalogDryRunTests.moment) }

        /// One record with something of the right kind in every column.
        private func row(_ stream: ConnectorFile.Stream, _ name: String, _ number: Value?) -> Value {
            var made: Value = .object(["id": .string(name)])
            // Objects first, since other columns are read from inside them.
            for (kind, names) in (stream.schema ?? [:]).sorted(by: { $0.key == "json" && $1.key != "json" }) {
                for column in names {
                    let value: Value = switch kind {
                    case "int": number ?? .int(Int64(name) ?? 1)
                    case "number": number ?? .double((Double(name) ?? 1) + 0.5)
                    case "bool": .bool(true)
                    case "time": number ?? .string("2026-10-01T00:00:00Z")
                    case "date": number ?? .string("2026-10-01")
                    case "json": .object([:])
                    default: .string(name)
                    }
                    for path in paths(column, stream) where path == [column] || made.at(path.joined(separator: ".")).isMissing || number != nil { made = Self.with(value, at: path[...], in: made) }
                }
            }
            if let cursor = stream.incremental?.cursorField { for path in paths(cursor, stream) { made = Self.with(number ?? moment, at: path[...], in: made) } }
            return made
        }

        /// Where in a record a column comes from.
        private func paths(_ name: String, _ stream: ConnectorFile.Stream) -> [[String]] {
            let from = column(name, of: stream)["from"], paths = from.text.map { [$0] } ?? from.items?.compactMap(\.text) ?? []
            return [[name]] + paths.map { $0.split(separator: ".").map(String.init) }
        }

        /// Also makes the lists a path goes through; a number is a place in one.
        private static func with(_ value: Value, at path: ArraySlice<String>, in old: Value) -> Value {
            guard let first = path.first else { return value }
            // A larger one is the name of a field.
            if let place = Int(first), place < 40 {
                var items = old.items ?? []
                while items.count <= place { items.append(.null) }
                items[place] = with(value, at: path.dropFirst(), in: items[place])
                return .array(items)
            }
            var fields = old.fields ?? [:]
            fields[first] = with(value, at: path.dropFirst(), in: fields[first] ?? .null)
            return .object(fields)
        }

        private func place(_ record: Value, _ records: ConnectorFile.Records?, isEmpty: Bool = false) -> Value {
            var item = record
            if let field = records?.field { item = .object([:]); item.set(record, at: field.split(separator: ".").map(String.init)[...]) }
            let list = Value.array(isEmpty ? [] : [item])
            var body: Value = .object([:])
            let path = (records?.path ?? "").split(separator: ".").map(String.init)
            if path.isEmpty { return list }
            // A number in a path is a place in a list.
            if let index = path.firstIndex(where: { Int($0) != nil }) {
                var inner: Value = .object([:]); inner.set(list, at: path[(index + 1)...])
                body.set(.array([inner]), at: path[..<index])
                return body
            }
            body.set(list, at: path[...])
            return body
        }

        func signIn(_ request: URLRequest) -> Value? {
            guard [.clientCredentials, .refreshToken, .tokenLogin].contains(file.auth.type), request.httpMethod == "POST",
                  let body = request.httpBody.map({ String(decoding: $0, as: UTF8.self) }), body.contains("secret") || body.contains("grant_type") else { return nil }
            var reply: Value = .object(["expires_in": .int(3600)])
            reply.set(.string("t1"), at: (file.auth.tokenPath ?? file.auth.tokenField ?? "access_token").split(separator: ".").map(String.init)[...])
            return reply
        }

        private var answers: [String: String] {
            let usesHost = file.hosts.joined() + file.http.baseUrl
            return Dictionary(uniqueKeysWithValues: file.fields.filter { $0.kind == .date || $0.default == nil && ($0.required != false || $0.choices != nil) }.map { field in
                (field.key, field.options?.first?.value ?? { switch field.kind {
                case .date: "2026-10-07"
                case .timeZone: "UTC"
                case .toggle: "false"
                default: field.rule.map { String(repeating: "1", count: $0.length ?? 3) } ?? (usesHost.contains("config.\(field.key) | host") || field.placeholder?.hasPrefix("https") == true ? "https://app.example.com" : field.kind == .secret ? "a-secret" : "1")
                } }())
            })
        }
    }
}
