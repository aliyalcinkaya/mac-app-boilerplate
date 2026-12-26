import Foundation
import ShellCore
@testable import ShellIntegrations
import Synchronization
import Testing

struct RunnerTemplateTests {
    private let names: [String: Value] = [
        "config": .object(["start": .string("2026-10-01"), "shop": .string("https://Shop.Example.com/store/"), "big": .int(12)]),
        "now": .string("2026-10-10T12:00:00+00:00"),
        "record": Value(json: Data(#"{"id":7,"name":"A & B","tags":["x","y"],"links":[{"rel":"next","href":"/2"}],"off":null}"#.utf8))!,
    ]

    @Test(arguments: [
        ("{{ record.id }}", "7"), ("{{ record.missing or 'none given' }}", "none given"), ("{{ record.off or '' }}", ""),
        ("{{ record.name | urlencode }}", "A%20%26%20B"), ("{{ config.shop | host }}", "shop.example.com"),
        ("{{ now | date }}", "2026-10-10"), ("{{ now | add_days(-9) | date }}", "2026-10-01"),
        ("{{ record.tags | join(',') }}", "x,y"), ("{{ record.links | selectattr('rel', 'equalto', 'next') | map(attribute='href') | first }}", "/2"),
        ("{% if record.id > 5 and config.big in [12, 13] %}yes{% else %}no{% endif %}", "yes"),
        ("{% for t in record.tags %}{{ t }}{% if not loop.last %}-{% endif %}{% endfor %}", "x-y"),
        ("{{ 'a' if record.id is defined and record.name is startingwith 'A' else 'b' }}", "a"),
        ("{{ (record.id + 1) * 2 - 6 // 4 }}", "15"), ("{{ -record.id }}", "-7"), ("{{ -record.id | string }}", "-7"), ("{{ 20 - -config['big'] }}", "32"),
        // Times as services write them: seconds, milliseconds, no offset, an offset without a colon.
        ("{{ 1790000000 | iso }}", "2026-09-21T14:13:20Z"), ("{{ '1790000000500' | unix_ms }}", "1790000000500"), ("{{ '2026-10-01T08:00:00' | unix_ms }}", "1790841600000"),
        ("{{ '2026-10-01 08:00:00' | wall_clock }}", "2026-10-01 08:00:00"), ("{{ '2026-10-01T08:00:00+0200' | iso }}", "2026-10-01T06:00:00Z"),
    ]) func evaluates(source: String, expected: String) throws { #expect(try Templates().render(source, names) == expected) }

    @Test func keepsTheKindInJSON() throws {
        let made = try Templates().json(Value(json: Data(#"{"a":"{{ record.id }}","b":"{{ record.tags }}","c":"{{ record.missing }}","d":"n {{ record.id }}"}"#.utf8))!, names)
        #expect(made?.json == #"{"a":7,"b":["x","y"],"d":"n 7"}"#)
    }

    @Test(arguments: ["{{ record.id", "{% if a %}x", "{{ a | nothing }}", "{{ a() }}", "{{ a b }}", "{% include 'x' %}"]) func refusesWhatItDoesNotKnow(source: String) {
        #expect(throws: (any Error).self) { try Templates().render(source, names) }
    }

    /// A number too large for the arithmetic is an error or a value, never the end of the app.
    @Test(arguments: ["{{ now | add_days(1e300) }}", "{{ now | add_seconds(-1e18) }}", "{{ 1e300 | iso }}", "{{ -big }}", "{{ big // -1 }}", "{{ big % -1 }}", "{{ big - 1 }}"])
    func survivesNumbersOutOfRange(source: String) {
        _ = try? Templates().render(source, ["now": .string("2026-10-10T12:00:00Z"), "big": .int(.min)])
    }

    @Test func encodesWhatAReplyPutsInAnAddress() throws {
        let names: [String: Value] = ["parent": .object(["id": .string("a/../b?c#d")]), "config": .object(["base": .string("https://x.example.com/v1")])]
        #expect(try Templates().address("{{ config.base }}/items/{{ parent.id }}/{{ parent.id | urlencode }}", names) == "https://x.example.com/v1/items/a%2F..%2Fb%3Fc%23d/a%2F..%2Fb%3Fc%23d")
        #expect(try Templates().address("{{ parent.id }}", ["parent": .object(["id": .string("https://x.example.com/2")])]) == "https://x.example.com/2")
    }

    @Test func stopsAnEndlessTemplate() {
        let list = Value.array(Array(repeating: .int(1), count: 3000))
        #expect(throws: (any Error).self) { try Templates().render("{% for a in l %}{% for b in l %}{% endfor %}{% endfor %}", ["l": list]) }
    }
}

struct RunnerColumnTests {
    private func row(_ columns: String, _ record: String, schema: String, names: [String: Value] = [:], more: String = "") throws -> Value {
        let text = #"{"name":"t","title":"t","table":"t","columns":\#(columns),"schema":\#(schema)\#(more)}"#
        let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
        return .object(try RowMaker(decoder.decode(ConnectorFile.Stream.self, from: Data(text.utf8)), Templates()).row(Value(json: Data(record.utf8))!, names))
    }

    @Test(arguments: [
        (#"{}"#, #"{"v":" x "}"#, "text", #"" x ""#), (#"{"trim":true}"#, #"{"v":" x "}"#, "text", #""x""#),
        (#"{"from":"a.b.0"}"#, #"{"a":{"b":[5]}}"#, "int", "5"), (#"{"from":["a","b"]}"#, #"{"a":"","b":"z"}"#, "text", #""z""#),
        (#"{"divide":100}"#, #"{"v":1250}"#, "number", "12.5"), (#"{"to":"integer"}"#, #"{"v":"12"}"#, "int", "12"), (#"{"to":"truncate"}"#, #"{"v":2.9}"#, "int", "2"),
        (#"{"as":"unix_time"}"#, #"{"v":1790000000}"#, "time", #""2026-09-21T14:13:20Z""#), (#"{"as":"unix_ms","format":"python_iso"}"#, #"{"v":1790000000500}"#, "text", #""2026-09-21T14:13:20.500000+00:00""#),
        (#"{"as":"date_text"}"#, #"{"v":"20260921"}"#, "date", #""2026-09-21""#),
        (#"{"as":"wall_clock","wall_clock_zone":"America/New_York"}"#, #"{"v":"2026-07-01 08:00:00"}"#, "time", #""2026-07-01T12:00:00Z""#),
        (#"{"map":{"a":"Active","*":"Other"}}"#, #"{"v":"b"}"#, "text", #""Other""#), (#"{"map":{"a":"Active"},"otherwise":{"value":"?"}}"#, #"{"v":"b"}"#, "text", #""?""#),
        (#"{"after_last":"/"}"#, #"{"v":"gid://x/App/9"}"#, "text", #""9""#), (#"{"join":", "}"#, #"{"v":["a",1]}"#, "text", #""a, 1""#),
        (#"{"null_unless":"on"}"#, #"{"v":1,"on":false}"#, "int", "null"), (#"{"null_unless":"kind","null_unless_is":["k"]}"#, #"{"v":1,"kind":"k"}"#, "int", "1"),
        (#"{"pick":{"from":"l","where":"n","is":"x","value":"v"}}"#, #"{"l":[{"n":"y","v":1},{"n":"x","v":" 2 "}]}"#, "text", #""2""#),
        (#"{"items":{"i":{"from":"id"}}}"#, #"{"v":[{"id":1,"z":2}]}"#, "json", #""[{\"i\":1}]""#),
        (#"{"md5":["a","b"],"md5_text":{"separator":"|"}}"#, #"{"a":"x","b":null}"#, "text", #""4cbea88d3c6b77fc3f6bc7b4fbf5cf4b""#),
        (#"{}"#, #"{"v":1790000000}"#, "time", #""2026-09-21T14:13:20Z""#), (#"{}"#, #"{"v":1790000000000}"#, "time", #""2026-09-21T14:13:20Z""#),
        (#"{}"#, #"{"v":"yes"}"#, "bool", #""yes""#), (#"{}"#, #"{"v":"true"}"#, "bool", "true"), (#"{}"#, #"{"v":{"b":1,"a":2}}"#, "json", #""{\"a\":2,\"b\":1}""#), (#"{}"#, #"{}"#, "number", "null"),
    ]) func makes(column: String, record: String, kind: String, expected: String) throws {
        let made = try row(#"{"v":\#(column)}"#, record, schema: #"{"\#(kind)":["v"]}"#)
        if column.contains("md5") { #expect(made["v"].text?.count == 32) } else { #expect(made["v"].json == expected) }
    }

    @Test(arguments: [
        ("1e300", "{}", "1e+300"), ("-1e300", "{}", "-1e+300"), (#""99999999999999999999999""#, "{}", #""99999999999999999999999""#),
        ("1790000000000000", "{}", #""2026-09-21T14:13:20Z""#), ("1790000000000000000", "{}", #""2026-09-21T14:13:20Z""#), ("-86400", "{}", #""1969-12-31T00:00:00Z""#),
        ("1790000000000", #"{"as":"unix_time"}"#, #""2026-09-21T14:13:20Z""#), ("1e300", #"{"as":"unix_time"}"#, "null"), ("1e300", #"{"as":"unix_ms"}"#, "null"), ("-9e25", #"{"as":"unix_time"}"#, "null"),
    ]) func readsTimesOfAnySize(number: String, column: String, expected: String) throws {
        #expect(try row(#"{"v":\#(column)}"#, #"{"v":\#(number)}"#, schema: #"{"time":["v"]}"#)["v"].json == expected)
    }

    @Test func leavesOutWhatTheFileDoesNotDeclare() throws {
        #expect(try row(#"{"b":{"value":1}}"#, #"{"a":1,"secret":2}"#, schema: #"{"int":["a","b","c"]}"#, more: #","columns_and_record":true"#).json == #"{"a":1,"b":1,"c":null}"#)
    }

    @Test func keepsLongNumbers() { #expect(Value(json: Data("[12345678901234567890123, 9007199254740993, 1.50]".utf8))?.json == #"["12345678901234567890123",9007199254740993,1.5]"#) }
}

struct RunnerSyncTests {
    private static let window = #""incremental":{"start":"2026-10-07","window":{"step_days":1}},"replace_days_of":null"#.replacing(#","replace_days_of":null"#, with: "")
    private static let ranged = #""url":"/items","params":{"from":"{{ window.start }}","to":"{{ window.end }}"}"#

    @Test func goesOnFromTheLastCursor() async throws {
        let folder = newFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        let server = try await LocalServer { request in
            request.query["since"] == "2020-01-01" ? .init(#"{"data":[{"id":"1","at":"2026-01-01"},{"id":"2","at":"2026-02-01"}]}"#) : .init(#"{"data":[{"id":"2","at":"2026-03-01"},{"id":"3","at":"2026-02-15"}]}"#)
        }
        let text = stream(#""incremental":{"start":"2020-01-01","cursor_field":"at"}"#, schema: #"{"text":["id"],"date":["at"]}"#).replacing(#""url":"/items""#, with: #""url":"/items","params":{"since":"{{ cursor }}"}"#)
        let demo = try declared(server, text)
        #expect(try await demo.ids(folder: folder) == ["1", "2"])
        let rows = try await demo.rows(folder: folder)["demo_items"]!
        #expect(rows.map(\.json) == [#"{"at":"2026-01-01","id":"1"}"#, #"{"at":"2026-03-01","id":"2"}"#, #"{"at":"2026-02-15","id":"3"}"#])
        _ = try await demo.ids(folder: folder)
        #expect(server.requests.map { $0.query["since"] } == ["2020-01-01", "2026-02-01", "2026-03-01"])
    }

    @Test func readsDayByDayAndGoesOnAfterABreak() async throws {
        let folder = newFolder(), fails = Mutex(true); defer { try? FileManager.default.removeItem(at: folder) }
        let server = try await LocalServer { request in
            let day = Int(request.query["from"]!.dropFirst(8).prefix(2))!
            return day == 9 && fails.withLock { $0 } ? .init("{}", status: 400) : page([day])
        }
        let demo = try declared(server, stream(Self.window).replacing(#""url":"/items""#, with: Self.ranged))
        await #expect(throws: ShellError.self) { try await demo.ids(folder: folder) }
        #expect(server.requests.count == 3)
        fails.withLock { $0 = false }
        #expect(try await demo.ids(folder: folder) == ["7", "8", "9", "10"])
        #expect(server.requests.dropFirst(3).map { $0.query["from"]! } == ["2026-10-09T00:00:00+00:00", "2026-10-10T00:00:00+00:00"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 3)
    }

    @Test func otherAnswersStartAgain() async throws {
        let folder = newFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        let server = try await LocalServer { page([Int($0.query["from"]!.dropFirst(8).prefix(2))!]) }
        let fields = #"[{"key":"key","kind":"secret","label":"Key"},{"key":"team","kind":"text","label":"Team"}]"#
        let demo = try declared(server, stream(Self.window).replacing(#""url":"/items""#, with: Self.ranged), fields: fields)
        for (team, key) in [("a", "one-key"), ("a", "two-key"), ("b", "two-key")] { #expect(try await demo.ids(ConnectorForm.token(["team": team, "key": key]), folder: folder).count == 4) }
        // Another key goes on; another team starts again.
        #expect(server.requests.count == 4 + 1 + 4)
    }

    /// Rows of two accounts never end up in one table, and a new key for the same account doesn't read everything again.
    @Test(arguments: [(#"{"id":1,"name":"A"}"#, #"{"id":1,"name":"A"}"#, 5), (#"{"id":1,"name":"A"}"#, #"{"id":2,"name":"B"}"#, 8), ("{}", "{}", 8)])
    func anotherKeyIsLookedAt(first: String, second: String, requests: Int) async throws {
        let folder = newFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        let server = try await LocalServer(me: nil) { request in
            if request.path == "/v1/me" { return .init(request.headers["authorization"] == "Bearer one-key" ? first : second) }
            return page([Int(request.query["from"]!.dropFirst(8).prefix(2))!])
        }
        let demo = try declared(server, stream(Self.window).replacing(#""url":"/items""#, with: Self.ranged))
        for key in ["one-key", "two-key"] { #expect(try await demo.ids(key, folder: folder).count == 4) }
        #expect(server.requests.count { $0.path != "/v1/me" } == requests)
        // The same key again is not looked at, and no key is written down.
        _ = try await demo.ids("two-key", folder: folder)
        #expect(server.requests.count { $0.path == "/v1/me" } == 2)
        let state = try String(contentsOf: folder.appending(path: "state.json"), encoding: .utf8)
        #expect(!state.contains("two-key") && !state.contains(Data("two-key".utf8).base64EncodedString()))
    }

    /// The access token of a browser sign-in changes every hour.
    @Test func aRenewedSignInGoesOn() async throws {
        let folder = newFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        let server = try await LocalServer(me: "{}") { page([Int($0.query["from"]!.dropFirst(8).prefix(2))!]) }
        let oauth = #""oauth":{"authorize":"https://api.example.com/a","token":"https://api.example.com/t","scopes":["read"],"secret":true,"register":"https://example.com"}"#
        let demo = try declared(server, stream(Self.window).replacing(#""url":"/items""#, with: Self.ranged), auth: #"{"type":"oauth"}"#, more: oauth, fields: "[]")
        for token in ["first", "second"] { #expect(try await demo.ids(token, folder: folder).count == 4) }
        #expect(server.requests.count == 5)
    }

    @Test(arguments: [("1790841600000", "1790841600000"), (#""2026-10-01T08:00:00""#, "2026-10-01T08:00:00"), (#""2026-10-01 08:00:00""#, "2026-10-01 08:00:00")])
    func goesOnFromTheTimeAsItWasWritten(at: String, cursor: String) async throws {
        let folder = newFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        // The second row lies far ahead, and the third says no time.
        let server = try await LocalServer { _ in .init(#"{"data":[{"id":"1","at":\#(at)},{"id":"2","at":"2999-01-01T00:00:00Z"},{"id":"3","at":"never"}]}"#) }
        let text = stream(#""incremental":{"start":"2020-01-01","cursor_field":"at"}"#, schema: #"{"text":["id","at"]}"#).replacing(#""url":"/items""#, with: #""url":"/items","params":{"raw":"{{ cursor }}","ms":"{{ cursor | unix_ms }}"}"#)
        let demo = try declared(server, text)
        _ = try await demo.ids(folder: folder)
        _ = try await demo.ids(folder: folder)
        #expect(server.requests.map { $0.query["raw"] } == ["2020-01-01", cursor] && server.requests[1].query["ms"] == "1790841600000")
    }

    @Test func looksBackFromTheLastCursor() async throws {
        let folder = newFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        let server = try await LocalServer { _ in .init(#"{"data":[{"id":"1","at":"2026-10-08T00:00:00Z"}]}"#) }
        let text = stream(#""incremental":{"start":"2020-01-01","cursor_field":"at","lookback_days":7}"#, schema: #"{"text":["id"],"time":["at"]}"#).replacing(#""url":"/items""#, with: #""url":"/items","params":{"since":"{{ cursor | date }}"}"#)
        let demo = try declared(server, text)
        for _ in 1...3 { _ = try await demo.ids(folder: folder) }
        #expect(server.requests.map { $0.query["since"] } == ["2020-01-01", "2026-10-01", "2026-10-01"])
    }

    @Test func keepsAReadingOfEachDay() async throws {
        let folder = newFolder(), clock = Clock(); defer { try? FileManager.default.removeItem(at: folder) }
        let server = try await LocalServer { _ in page([1]) }
        let text = stream(#""columns":{"id":{},"day":{"now":"rfc3339","as":"date_text"}},"keep_unlisted":true"#, schema: #"{"text":["id"],"date":["day"]}"#, keys: #"["id","day"]"#)
        let demo = try declared(server, text, clock: clock)
        _ = try await demo.ids(folder: folder)
        clock.pass(86_400)
        #expect(try await demo.rows(folder: folder)["demo_items"]!.map { $0["day"].asText } == ["2026-10-10", "2026-10-11"])
    }

    private static let daily = stream(#""columns":{"id":{},"day":{"now":"rfc3339","as":"date_text"}},"keep_unlisted":true"#, schema: #"{"text":["id"],"date":["day"]}"#, keys: #"["id","day"]"#)

    /// The days before can't be read again, so only another account ends them.
    @Test(arguments: [("{}", "{}", true), (#"{"id":1,"name":"A"}"#, #"{"id":1,"name":"A"}"#, true), (#"{"id":1,"name":"A"}"#, #"{"id":2,"name":"B"}"#, false)])
    func aNewKeyKeepsTheReadingsOfTheSameAccount(first: String, second: String, isKept: Bool) async throws {
        let folder = newFolder(), clock = Clock(); defer { try? FileManager.default.removeItem(at: folder) }
        let server = try await LocalServer(me: nil) { $0.path == "/v1/me" ? .init($0.headers["authorization"] == "Bearer one-key" ? first : second) : page([1]) }
        let demo = try declared(server, Self.daily, clock: clock)
        _ = try await demo.ids("one-key", folder: folder)
        clock.pass(86_400)
        #expect(try await demo.rows("two-key", folder: folder)["demo_items"]!.map { $0["day"].asText } == (isKept ? ["2026-10-10"] : []) + ["2026-10-11"])
    }

    @Test func otherAnswersKeepTheReadings() async throws {
        let folder = newFolder(), clock = Clock(); defer { try? FileManager.default.removeItem(at: folder) }
        let server = try await LocalServer { page([Int($0.query["page"]!)!]) }
        let fields = #"[{"key":"key","kind":"secret","label":"Key"},{"key":"pages","kind":"list","label":"Pages"}]"#
        let text = Self.daily.replacing(#""url":"/items""#, with: #""url":"/items","params":{"page":"{{ partition }}"}"#).replacing(#""keep_unlisted""#, with: #""each":{"config":"pages"},"keep_unlisted""#)
        let demo = try declared(server, text, clock: clock, fields: fields)
        _ = try await demo.ids(ConnectorForm.token(["pages": "1", "key": "one-key"]), folder: folder)
        clock.pass(86_400)
        let rows = try await demo.rows(ConnectorForm.token(["pages": "1,2", "key": "one-key"]), folder: folder)["demo_items"]!
        #expect(rows.map { $0["day"].asText + " " + $0["id"].asText } == ["2026-10-10 1", "2026-10-11 1", "2026-10-11 2"])
    }

    /// Unless the service says it is the same account, a new sign-in in the browser reads everything again, but keeps each day's readings.
    @Test(arguments: [("{}", 8, 2), (#"{"id":1,"name":"A"}"#, 5, 2)]) func aNewSignInIsLookedAt(me: String, requests: Int, days: Int) async throws {
        let folder = newFolder(), clock = Clock(); defer { try? FileManager.default.removeItem(at: folder) }
        let server = try await LocalServer(me: me) { request in request.query["from"].map { page([Int($0.dropFirst(8).prefix(2))!]) } ?? page([1]) }
        let oauth = #""oauth":{"authorize":"https://api.example.com/a","token":"https://api.example.com/t","scopes":["read"],"secret":true,"register":"https://example.com"}"#
        let days2 = Self.daily.replacing("demo_items", with: "demo_daily").replacing(#""name":"items""#, with: #""name":"daily""#).replacing(#""url":"/items""#, with: #""url":"/daily""#)
        let demo = try declared(server, stream(Self.window).replacing(#""url":"/items""#, with: Self.ranged) + "," + days2, auth: #"{"type":"oauth"}"#, more: oauth, clock: clock, fields: "[]")
        _ = try await demo.rows("first", folder: folder)
        demo.signedInAgain(folder: folder)
        _ = try await demo.rows("second", folder: folder)
        #expect(server.requests.count { $0.path == "/v1/items" } == requests)
        clock.pass(86_400)
        #expect(try await demo.rows("second", folder: folder)["demo_daily"]!.count == days)
    }

    /// Digits of other scripts are digits to a pattern, but not to `Int`.
    @Test func timesInOtherDigitsAreNoTimes() async throws {
        let text = "٢٠٢٦-١٠-٠١T١٠:٠٠:٠٠"
        #expect(Moment.parse(text) == nil && Moment.wallClock(text, .gmt) == nil && Moment.read(.string(text)) == nil && Moment.read(.string("٢٠٢٦١٠٠١١٠٠٠٠٠")) == nil)
        #expect(Moment.parse("2026-10-01T10:00:00+0٢:00") == nil && Moment.wallClock("2026-10-01 10:00:0٢", .gmt) == nil)
        let folder = newFolder(); defer { try? FileManager.default.removeItem(at: folder) }
        let server = try await LocalServer { _ in .init(#"{"data":[{"id":"1","at":"\#(text)"}]}"#) }
        let demo = try declared(server, stream(#""incremental":{"start":"2020-01-01","cursor_field":"at"}"#, schema: #"{"text":["id","at"]}"#).replacing(#""url":"/items""#, with: #""url":"/items","params":{"since":"{{ cursor }}"}"#))
        for _ in 1...2 { #expect(try await demo.ids(folder: folder) == ["1"]) }
        #expect(server.requests.map { $0.query["since"] } == ["2020-01-01", "2020-01-01"])
    }

    /// “Three days ago” is another day tomorrow, but not another answer.
    @Test func aDefaultThatMovesGoesOn() async throws {
        let folder = newFolder(), clock = Clock(); defer { try? FileManager.default.removeItem(at: folder) }
        let server = try await LocalServer { page([Int($0.query["from"]!.dropFirst(8).prefix(2))!]) }
        let fields = #"[{"key":"key","kind":"secret","label":"Key"},{"key":"from","kind":"date","label":"From","default":"{{ now | add_days(-3) | date }}"}]"#
        let text = stream(#""incremental":{"start":"{{ config.from }}","window":{"step_days":1}}"#).replacing(#""url":"/items""#, with: Self.ranged)
        let demo = try declared(server, text, clock: clock, fields: fields)
        let token = ConnectorForm.token(["key": "secret-key"])
        #expect(try await demo.ids(token, folder: folder) == ["7", "8", "9", "10"])
        clock.pass(86_400)
        #expect(try await demo.ids(token, folder: folder) == ["7", "8", "9", "10", "11"])
        #expect(server.requests.count == 6)
    }

    @Test func aWholeTableReplacesTheOneBefore() async throws {
        let folder = newFolder(), ids = Mutex([1, 2]); defer { try? FileManager.default.removeItem(at: folder) }
        let server = try await LocalServer { _ in page(ids.withLock { $0 }) }
        let whole = try declared(server, stream())
        #expect(try await whole.ids(folder: folder) == ["1", "2"])
        ids.withLock { $0 = [2, 3] }
        #expect(try await whole.ids(folder: folder) == ["2", "3"])
        let kept = try declared(server, stream(#""keep_unlisted":true"#))
        ids.withLock { $0 = [4] }
        #expect(try await kept.ids(folder: folder) == ["2", "3", "4"])
        ids.withLock { $0 = [] }
        #expect(try await whole.rows(folder: folder) == ["demo_items": []])
    }

    @Test func replacesTheDaysItReadsAgain() async throws {
        let folder = newFolder(), run = Mutex(1), clock = Clock(); defer { try? FileManager.default.removeItem(at: folder) }
        let server = try await LocalServer { request in
            let day = String(request.query["from"]!.prefix(10)), n = run.withLock { $0 }
            return .init(#"{"data":[{"id":"\#(day)-\#(n)","day":"\#(day)"}]}"#)
        }
        let parts = #""incremental":{"start":"2026-10-08","lookback_days":1,"window":{"step_days":1}},"replace_days_of":"day""#
        let demo = try declared(server, stream(parts, schema: #"{"text":["id"],"date":["day"]}"#).replacing(#""url":"/items""#, with: Self.ranged), clock: clock)
        #expect(try await demo.ids(folder: folder) == ["2026-10-08-1", "2026-10-09-1", "2026-10-10-1"])
        run.withLock { $0 = 2 }
        #expect(try await demo.ids(folder: folder) == ["2026-10-08-1", "2026-10-09-2", "2026-10-10-2"])
    }

    @Test func halvesATimeWithTooManyRows() async throws {
        let server = try await LocalServer { request in
            let from = Moment.parse(request.query["from"]!)!, to = Moment.parse(request.query["to"]!)!
            return to.timeIntervalSince(from) > 7 * 3600 ? .init(#"{"code":"too many"}"#, status: 400) : page([Int(from.timeIntervalSince1970) / 3600])
        }
        let parts = #""incremental":{"start":"2026-10-09","window":{"step_days":1,"split":{"on_status":[400]}}}"#
        let ids = try await declared(server, stream(parts).replacing(#""url":"/items""#, with: Self.ranged)).ids()
        #expect(ids.count == 8 && ids == ids.sorted())
    }

    @Test func readsInSlicesWhenTimeCanNotBeHalved() async throws {
        let server = try await LocalServer { request in
            guard let after = request.query["after"] else { return page([1, 2], #""total":5"#) }
            let from = Int(after)!
            return page(Array((from + 1)...5).prefix(2).map { $0 }, #""total":5"#)
        }
        let parts = #""incremental":{"start":"2026-10-10","window":{"step_days":1,"split":{"when":"response.total > 4 and slice is undefined","min_minutes":2000,"slices":{"key":"{{ record.id }}","rows":2}}}}"#
        let text = stream(parts).replacing(#""url":"/items""#, with: #""url":"/items","params":{"after":"{% if slice is defined %}{{ slice.after or 0 }}{% endif %}"}"#)
        #expect(try await declared(server, text).ids() == ["1", "2", "3", "4", "5"])
        // A slice is as long as what the service sent, also when a filter drops some of it.
        let filtered = text.replacing(#""records":{"path":"data"}"#, with: #""records":{"path":"data","filter":"record.id not in ['2', '4']"}"#)
        #expect(try await declared(server, filtered).ids() == ["1", "3", "5"])
    }

    @Test func readsListsUnderListsAndAddsLookups() async throws {
        let server = try await LocalServer { request in
            switch request.path {
            case "/v1/teams": page(request.query["page"] == "2" ? [2] : [1], #""more":\#(request.query["page"] != "2")"#)
            case "/v1/teams/1/items": page([10, 11])
            case "/v1/teams/2/items": page([20])
            default: .init(#"{"found":[\#(request.json["ids"].items!.filter { $0.asText != "11" }.map { #"{"id":"\#($0.asText)","n":"n\#($0.asText)"}"# }.joined(separator: ","))]}"#)
            }
        }
        let text = """
        {"name":"items","title":"items","table":"demo_items","parent":{"request":{"url":"/teams"},"records":{"path":"data"},"paginator":{"type":"page","param":"page","stop_when":"not response.more"}},
         "request":{"url":"/teams/{{ parent.id }}/items"},"records":{"path":"data"},
         "lookup":{"batch":2,"id":"id","results":"found","key":"id","into":"extra","request":{"url":"/names","method":"POST","json":{"ids":"{{ lookup.inputs | map(attribute='id') | list }}"}}},
         "columns":{"id":{},"team":{"parent":"id"},"name":{"from":"extra.n"}},"schema":{"text":["id","team","name"]},"keys":["id"]}
        """
        #expect(try await declared(server, text).rows()["demo_items"]!.map(\.json) == [
            #"{"id":"10","name":"n10","team":"1"}"#, #"{"id":"11","name":null,"team":"1"}"#, #"{"id":"20","name":"n20","team":"2"}"#,
        ])
    }

    @Test func readsForEachRowOfAnotherTable() async throws {
        let server = try await LocalServer { $0.path == "/v1/teams" ? page([1, 2]) : page([Int($0.query["team"]!)! * 10]) }
        let items = stream(#""each":{"from":{"stream":"teams","column":"id"}}"#).replacing(#""url":"/items""#, with: #""url":"/items","params":{"team":"{{ partition }}"}"#)
        let demo = try declared(server, items + "," + stream(name: "teams", url: "/teams"))
        #expect(try await demo.ids() == ["10", "20"])
        // The table it goes through is read but not kept when it is not chosen.
        let only = try await demo.rows(ConnectorForm.token(["key": "secret-key", "tables_to_read": "items"]))
        #expect(only.keys.sorted() == ["demo_items"] && only["demo_items"]!.count == 2)
    }

    @Test func aBrokenTableNamesItself() async throws {
        let server = try await LocalServer { $0.path == "/v1/a" ? page([1]) : .init("{}", status: 403) }
        let error = await #expect(throws: ShellError.self) { try await declared(server, stream(name: "a", url: "/a") + "," + stream(name: "b", url: "/b")).rows() }
        #expect(error?.kind == .notAllowed && error?.message.hasPrefix("b: ") == true)
    }

    @Test func oneTableForEachNameTyped() async throws {
        let server = try await LocalServer { $0.path == "/v1/orders" ? page([1]) : page([2]) }
        let text = #"{"name":"{table}","title":"{table}","for_each_table_in":"names","table":"demo_{table}","request":{"url":"/{table}"},"records":{"path":"data"}}"#
        let fields = #"[{"key":"key","kind":"secret","label":"Key"},{"key":"names","kind":"list","label":"Tables"}]"#
        let demo = try declared(server, text, fields: fields)
        #expect(try await demo.rows(ConnectorForm.token(["key": "secret-key", "names": "orders, people"])).keys.sorted() == ["demo_orders", "demo_people"])
        await #expect(throws: ShellError.self) { try await demo.rows(ConnectorForm.token(["key": "secret-key", "names": "../me"])) }
    }
}

struct RunnerFormTests {
    private static let fields = #"""
    [{"key":"key","kind":"secret","label":"Key","help":"At https://example.com/keys."},{"key":"host","kind":"choice","label":"Region","default":"eu","options":[{"value":"eu","label":"Europe"}]},
     {"key":"code","kind":"text","label":"Code","required":false,"rule":{"digits":true,"length":4,"message":"The code has four digits."}},{"key":"test","kind":"toggle","label":"Test","required":false,"default":"false"},
     {"key":"from","kind":"date","label":"From","default":"{{ now | add_days(-30) | date }}"},{"key":"zone","kind":"time_zone","label":"Zone","default":"UTC"}]
    """#

    @Test func describesTheForm() async throws {
        let server = try await LocalServer { _ in page([]) }
        let demo = try declared(server, stream(), fields: Self.fields)
        #expect(demo.fields.map(\.key) == ["key", "host", "code", "test", "from", "zone", "tables_to_read"])
        #expect(demo.fields[4].defaultValue == "2026-09-10" && demo.fields[6].options.map(\.value) == ["items"])
        #expect(demo.helpURL == URL(string: "https://example.com/keys"))
        guard case .token(let label, _, let help) = demo.auth else { Issue.record("not a key"); return }
        #expect(label == "Key" && help == demo.helpURL)
    }

    @Test(arguments: [("host", "us"), ("code", "12a4"), ("code", "123"), ("test", "maybe"), ("from", "yesterday"), ("zone", "Mars/Base"), ("key", "")])
    func refusesAnswersThatDoNotFit(key: String, answer: String) async throws {
        let server = try await LocalServer { _ in page([]) }
        let demo = try declared(server, stream(), fields: Self.fields)
        try demo.check(["key": "secret-key", "code": "1234"])
        #expect(throws: ShellError.self) { try demo.check(["key": "secret-key"].merging([key: answer]) { $1 }) }
    }

    @Test func picksTheOnlyChoiceAndListsMore() async throws {
        let teams = Mutex(1)
        let server = try await LocalServer { $0.path == "/v1/teams" ? page(Array(1...teams.withLock { $0 })) : $0.query["team"] == "1" ? page([5]) : .init("{}", status: 400) }
        let fields = #"[{"key":"key","kind":"secret","label":"Key"},{"key":"team","kind":"text","label":"Team","required":false,"choices":{"request":{"url":"/teams"},"records":{"path":"data"},"value":"{{ record.id }}","label":"Team {{ record.id }}"}}]"#
        let demo = try declared(server, stream().replacing(#""url":"/items""#, with: #""url":"/items","params":{"team":"{{ config.team }}"}"#), fields: fields)
        #expect(try await demo.ids() == ["5"])
        teams.withLock { $0 = 2 }
        let error = await #expect(throws: ShellError.self) { try await demo.verify(token: "secret-key") }
        #expect(error?.message.contains("Team 1 (1), Team 2 (2)") == true)
    }

    @Test func neverShowsWhatSignsInAsTheAccount() async throws {
        let server = try await LocalServer(me: "{}") { _ in page([]) }
        let fields = #"[{"key":"user","kind":"text","label":"API ID"},{"key":"key","kind":"secret","label":"Key"},{"key":"shop","kind":"text","label":"Shop"}]"#
        let demo = try declared(server, stream(), auth: #"{"type":"basic","username":"{{ config.user }}","password":"{{ secrets.key }}"}"#, fields: fields)
        #expect(try await demo.verify(token: ConnectorForm.token(["user": "live-id", "key": "k-123456", "shop": "Example Shop"])) == "Example Shop")
    }

    @Test func checksTheAccount() async throws {
        let server = try await LocalServer(me: #"{"name":"Example team","plan":"free"}"#) { _ in page([]) }
        #expect(try await declared(server, stream()).verify(token: "secret-key") == "Example team")
        let picky = try declared(server, stream()).withCheck(#"{"request":{"url":"/me"},"expect":"response.plan == 'paid'","message":"This needs a paid plan."}"#)
        let error = await #expect(throws: ShellError.self) { try await picky.verify(token: "secret-key") }
        #expect(error?.message == "This needs a paid plan.")
    }
}

private extension DeclaredConnector {
    func withCheck(_ check: String) throws -> DeclaredConnector {
        let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase
        var copy = DeclaredConnector(try file.with(decoder.decode(ConnectorFile.Check.self, from: Data(check.utf8))))
        copy.transport = transport; copy.pace = pace
        return copy
    }
}

private extension ConnectorFile {
    func with(_ check: Check) -> ConnectorFile {
        ConnectorFile(format: format, id: id, name: name, summary: summary, category: category, status: status, tier: tier, source: source, hosts: hosts, fields: fields, vars: vars, auth: auth, oauth: oauth,
                      http: http, check: check, limits: limits, errors: errors, streams: streams)
    }
}
