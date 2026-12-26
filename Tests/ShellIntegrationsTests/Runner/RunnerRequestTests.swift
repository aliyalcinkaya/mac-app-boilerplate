import Foundation
import ShellCore
@testable import ShellIntegrations
import Synchronization
import Testing

struct RunnerPageTests {
    @Test func followsTheNextAddress() async throws {
        let server = try await LocalServer { $0.query["after"] == nil ? page([1, 2], #""next":"https://api.example.com/v1/items?after=2""#) : page([3], #""next":null"#) }
        let demo = try declared(server, stream(#""paginator":{"type":"next_url","from":"{{ response.next or '' }}","same_path":true}"#))
        #expect(try await demo.ids() == ["1", "2", "3"])
        #expect(server.requests.map(\.target) == ["/v1/items", "/v1/items?after=2"])
    }

    @Test(arguments: ["/v1/items?after=2", "?after=2", "items?after=2"], [true, false]) func followsANextAddressWithoutItsHost(next: String, isSame: Bool) async throws {
        let server = try await LocalServer { $0.query["after"] == nil ? page([1, 2], #""next":"\#(next)""#) : page([3], #""next":null"#) }
        let demo = try declared(server, stream(#""paginator":{"type":"next_url","from":"{{ response.next or '' }}","same_path":\#(isSame)}"#))
        #expect(try await demo.ids() == ["1", "2", "3"])
        #expect(server.requests.map(\.target) == ["/v1/items", "/v1/items?after=2"])
    }

    @Test(arguments: ["//elsewhere.example.org/v1/items", "http://api.example.com/v1/items"]) func followsNoNextAddressElsewhere(next: String) async throws {
        let server = try await LocalServer { _ in page([1], #""next":"\#(next)""#) }
        let demo = try declared(server, stream(#""paginator":{"type":"next_url","from":"{{ response.next }}"}"#))
        await #expect(throws: ShellError.self) { try await demo.ids() }
        #expect(server.requests.count == 1)
    }

    @Test(arguments: ["\"none\"", "7", "true"]) func aListThatIsNoListIsAMistake(data: String) async throws {
        let server = try await LocalServer { _ in .init(#"{"data":\#(data)}"#) }
        let error = await #expect(throws: ShellError.self) { try await declared(server, stream()).ids() }
        #expect(error?.message.contains("data") == true)
    }

    @Test func oneObjectIsOneRow() async throws {
        let server = try await LocalServer { _ in .init(#"{"data":{"id":"1"}}"#) }
        #expect(try await declared(server, stream()).ids() == ["1"])
    }

    @Test func keepsToTheSamePathWhenToldTo() async throws {
        let server = try await LocalServer { _ in page([1], #""next":"https://api.example.com/v1/other""#) }
        let demo = try declared(server, stream(#""paginator":{"type":"next_url","from":"{{ response.next }}","same_path":true}"#))
        await #expect(throws: ShellError.self) { try await demo.ids() }
        #expect(server.requests.count == 1)
    }

    @Test(arguments: ["params", "form", "json"]) func sendsTheCursor(place: String) async throws {
        let server = try await LocalServer { request in
            let cursor = switch place { case "params": request.query["cursor"]; case "form": request.form["cursor"]; default: request.json.at("page.cursor").text }
            return cursor == nil ? page([1], #""next":"a b&c""#) : cursor == "a b&c" ? page([2], #""next":"""#) : .init("{}", status: 400)
        }
        let key = place == "json" ? "page.cursor" : "cursor"
        let body = switch place { case "form": #","method":"POST","form":{"size":"2"}"#; case "json": #","method":"POST","json":{"page":{"size":2}}"#; default: "" }
        let text = stream(#""paginator":{"type":"cursor","token":"{{ response.next }}","\#(place)":{"\#(key)":"{{ page.token }}"}}"#).replacing(#""url":"/items""#, with: #""url":"/items"\#(body)"#)
        #expect(try await declared(server, text).ids() == ["1", "2"])
    }

    @Test(arguments: ["query", "json"]) func countsPages(location: String) async throws {
        let server = try await LocalServer { request in
            let number = location == "json" ? request.json["page"].number.map { Int($0) } : request.query["page"].flatMap(Int.init)
            return number == 1 ? page([1, 2]) : number == 2 ? page([3]) : .init("{}", status: 400)
        }
        let text = stream(#""paginator":{"type":"page","param":"page","size_param":"size","size":2,"location":"\#(location)"}"#)
            .replacing(#""url":"/items""#, with: location == "json" ? #""url":"/items","method":"POST""# : #""url":"/items""#)
        #expect(try await declared(server, text).ids() == ["1", "2", "3"])
        #expect(server.requests.count == 2)
    }

    @Test(arguments: ["query", "json"]) func movesTheOffset(location: String) async throws {
        let server = try await LocalServer { request in
            let offset = location == "json" ? request.json["offset"] : Value.string(request.query["offset"]!)
            return ["0": page([1, 2]), "2": page([3, 4]), "4": page([])][offset.asText] ?? .init("{}", status: 400)
        }
        let text = stream(#""paginator":{"type":"offset","param":"offset","limit_param":"limit","limit":2,"location":"\#(location)"}"#)
            .replacing(#""url":"/items""#, with: location == "json" ? #""url":"/items","method":"POST""# : #""url":"/items""#)
        #expect(try await declared(server, text).ids() == ["1", "2", "3", "4"])
    }

    @Test func stopsWhenThePageNeverChanges() async throws {
        let server = try await LocalServer { _ in page([1], #""next":"same""#) }
        let demo = try declared(server, stream(#""paginator":{"type":"cursor","token":"{{ response.next }}","params":{"cursor":"{{ page.token }}"}}"#))
        let error = await #expect(throws: ShellError.self) { try await demo.ids() }
        #expect(error?.message.contains("same page") == true)
        #expect(server.requests.count == 2)
    }

    @Test(arguments: ["cursor", "next_url"]) func readsOnAfterAnEmptyPage(type: String) async throws {
        let server = try await LocalServer { request in
            func next(_ n: Int) -> String { type == "cursor" ? #""next":"\#(n)""# : #""next":"https://api.example.com/v1/items?at=\#(n)""# }
            switch request.query["at"] {
            case nil: return page([1], next(2))
            case "2": return page([], next(3))
            case "3": return page([2], next(4))
            // Some services give the same place again at the end.
            default: return page([], next(4))
            }
        }
        let paginator = type == "cursor" ? #"{"type":"cursor","token":"{{ response.next }}","params":{"at":"{{ page.token }}"}}"# : #"{"type":"next_url","from":"{{ response.next }}"}"#
        #expect(try await declared(server, stream(#""paginator":\#(paginator)"#)).ids() == ["1", "2"])
        #expect(server.requests.count == 4)
    }

    @Test func aTokenMadeFromThePageEndsWithAnEmptyOne() async throws {
        let server = try await LocalServer { $0.query["at"] == nil ? page([1]) : page([]) }
        #expect(try await declared(server, stream(#""paginator":{"type":"cursor","token":"{{ page.number + 1 }}","params":{"at":"{{ page.token }}"}}"#)).ids() == ["1"])
        #expect(server.requests.count == 2)
    }

    @Test(arguments: [(#"{"items":[]}"#, false), (#"{"data":null}"#, true), (#"{"data":[]}"#, true), ("{}", true), ("[]", true)])
    func aReplyWithoutItsListIsAnError(reply: String, isEmpty: Bool) async throws {
        let server = try await LocalServer { _ in .init(reply) }
        if isEmpty { #expect(try await declared(server, stream()).ids() == []) } else {
            let error = await #expect(throws: ShellError.self) { try await declared(server, stream()).ids() }
            #expect(error?.message.hasPrefix("items: ") == true)
        }
        #expect(try await declared(server, stream().replacing(#"{"path":"data"}"#, with: #"{"path":"data","may_be_missing":true}"#)).ids() == [])
    }

    @Test func aPageSentAgainIsTheEnd() async throws {
        let server = try await LocalServer { $0.query["page"] == "1" ? page([1]) : page([2]) }
        #expect(try await declared(server, stream(#""paginator":{"type":"page","param":"page"}"#)).ids() == ["1", "2"])
        #expect(server.requests.count == 3)
    }

    @Test func stopsWhenTheFileSaysSo() async throws {
        let server = try await LocalServer { _ in page([1, 2], #""total":2"#) }
        let demo = try declared(server, stream(#""paginator":{"type":"page","param":"page","stop_when":"page.fetched >= response.total"}"#))
        #expect(try await demo.ids().count == 2)
        #expect(server.requests.count == 1)
    }
}

struct RunnerSignInTests {
    private func authorization(_ auth: String, _ fields: String = #"[{"key":"key","kind":"secret","label":"Key"}]"#, token: String = "secret-key") async throws -> LocalServer.Request {
        let server = try await LocalServer { _ in page([1]) }
        _ = try await declared(server, stream(), auth: auth, fields: fields).ids(token)
        return try #require(server.requests.first)
    }

    @Test func bearer() async throws { #expect(try await authorization(#"{"type":"bearer","token":"{{ secrets.key }}"}"#).headers["authorization"] == "Bearer secret-key") }

    @Test func basic() async throws {
        let sent = try await authorization(#"{"type":"basic","username":"{{ secrets.key }}","password":"x"}"#)
        #expect(sent.headers["authorization"] == "Basic " + Data("secret-key:x".utf8).base64EncodedString())
    }

    @Test func keyInAHeader() async throws {
        #expect(try await authorization(#"{"type":"api_key","in":"header","name":"X-Key","value":"Key {{ secrets.key }}"}"#).headers["x-key"] == "Key secret-key")
    }

    @Test func keyInTheAddress() async throws {
        #expect(try await authorization(#"{"type":"api_key","in":"query","name":"api_key","value":"{{ secrets.key }}"}"#, token: "a&b=c").query == ["api_key": "a&b=c"])
    }

    @Test(arguments: ["body", "basic"]) func clientCredentials(place: String) async throws {
        let server = try await LocalServer { request in
            guard request.path == "/token" else { return request.headers["authorization"] == "Bearer t1" ? page([1]) : .init("{}", status: 401) }
            let good = place == "basic" ? request.headers["authorization"] == "Basic " + Data("me:hush".utf8).base64EncodedString()
                : request.form["client_id"] == "me" && request.form["client_secret"] == "hush"
            return good && request.form["grant_type"] == "client_credentials" ? .init(#"{"access_token":"t1","expires_in":3600}"#) : .init("{}", status: 400)
        }
        let demo = try declared(server, stream(), auth: #"{"type":"client_credentials","token_url":"https://api.example.com/token","client_id":"{{ config.id }}","client_secret":"{{ secrets.key }}","client_auth":"\#(place)"}"#,
                                fields: #"[{"key":"id","kind":"text","label":"ID"},{"key":"key","kind":"secret","label":"Key"}]"#)
        #expect(try await demo.ids(ConnectorForm.token(["id": "me", "key": "hush"])) == ["1"])
        #expect(server.requests.count { $0.path == "/token" } == 1)
    }

    @Test func aRefreshTokenRenewsOnceWhenRefused() async throws {
        let issued = Mutex(0)
        let server = try await LocalServer { request in
            if request.path == "/token" {
                let count = issued.withLock { $0 += 1; return $0 }
                return request.form["refresh_token"] == (count == 1 ? "secret-key" : "r1") ? .init(#"{"access_token":"t\#(count)","refresh_token":"r\#(count)"}"#) : .init("{}", status: 400)
            }
            return request.headers["authorization"] == "Bearer t2" ? page([1]) : .init("{}", status: 401)
        }
        let demo = try declared(server, stream(), auth: #"{"type":"refresh_token","token_url":"https://api.example.com/token","client_id":"a","client_secret":"b","refresh_token":"{{ secrets.key }}"}"#)
        #expect(try await demo.ids() == ["1"])
        #expect(issued.withLock { $0 } == 2)
    }

    @Test(arguments: ["json", "form"]) func signsInWithALogin(format: String) async throws {
        let server = try await LocalServer { request in
            guard request.path == "/login" else { return request.headers["x-token"] == "t1" ? page([1]) : .init("{}", status: 401) }
            return (format == "json" ? request.json["secret"].text : request.form["secret"]) == "secret-key" ? .init(#"{"data":{"token":"t1"}}"#) : .init("{}", status: 401)
        }
        let demo = try declared(server, stream(), auth: #"{"type":"token_login","login_url":"https://api.example.com/login","body_format":"\#(format)","body":{"secret":"{{ secrets.key }}"},"token_path":"data.token","header":"X-Token"}"#)
        #expect(try await demo.ids() == ["1"])
        let error = await #expect(throws: ShellError.self) { try await demo.ids("wrong-key") }
        #expect(error?.kind == .signInExpired)
    }

    @Test func aBrowserSignInSendsItsAccessToken() async throws {
        let server = try await LocalServer { $0.headers["authorization"] == "Bearer fresh" ? page([1]) : .init("{}", status: 401) }
        let oauth = #""oauth":{"authorize":"https://api.example.com/a","token":"https://api.example.com/t","scopes":["read"],"secret":true,"register":"https://example.com"}"#
        let demo = try declared(server, stream(), auth: #"{"type":"oauth"}"#, more: oauth, fields: "[]")
        guard case .oauth(let provider) = demo.auth else { Issue.record("not a browser sign-in"); return }
        #expect(provider.needsClientSecret && provider.scopes == ["read"])
        #expect(try await demo.ids("fresh") == ["1"])
        #expect(try await demo.ids(ConnectorForm.token([:], accessToken: "fresh")) == ["1"])
        // This kind makes the app renew the sign-in and try again.
        let error = await #expect(throws: ShellError.self) { try await demo.ids("old") }
        #expect(error?.kind == .signInExpired)
    }
}

struct RunnerSafetyTests {
    @Test(arguments: ["https://evil.example.net/x", "http://api.example.com/x", "https://api.example.com.evil.net/x", "https://me:pw@api.example.com/x", "https://pages.example.com/x",
                      "https://anyone.pages.example.com/x", "https://api.example.com:8443/x", "https://api.example.com/v1/%2e%2e/admin"])
    func asksNoOtherAddress(address: String) async throws {
        let server = try await LocalServer { _ in page([1], #""next":"\#(address)""#) }
        let demo = try declared(server, stream(#""paginator":{"type":"next_url","from":"{{ response.next }}"}"#))
        let error = await #expect(throws: ShellError.self) { try await demo.ids() }
        #expect(error?.kind == .notAllowed)
        #expect(server.requests.count == 1)
    }

    @Test func aRedirectToAnotherHostLosesTheSignIn() async throws {
        let server = try await LocalServer { request in
            request.path == "/v1/items" ? .init("", status: 302, headers: ["Location": "https://eu.pages.example.com/moved?api_key="]) : page([1])
        }
        let demo = try declared(server, stream(), auth: #"{"type":"api_key","in":"header","name":"X-Key","value":"{{ secrets.key }}"}"#)
        #expect(try await demo.ids() == ["1"])
        #expect(server.requests.map { $0.headers["x-key"] } == ["secret-key", nil])
        #expect(server.requests[1].headers["x-host"] == "eu.pages.example.com")
    }

    @Test func aRedirectElsewhereIsRefused() async throws {
        let server = try await LocalServer { _ in .init("", status: 302, headers: ["Location": "https://evil.example.net/"]) }
        let error = await #expect(throws: ShellError.self) { try await declared(server, stream()).ids() }
        #expect(error?.kind == .notAllowed)
        #expect(server.requests.count == 1)
    }

    @Test func redirectsEnd() async throws {
        let server = try await LocalServer { _ in .init("", status: 302, headers: ["Location": "/v1/items"]) }
        await #expect(throws: ShellError.self) { try await declared(server, stream()).ids() }
        #expect(server.requests.count == 6)
    }

    @Test func errorsNeverShowTheKey() async throws {
        let key = "s3cret/key+1", encoded = Data(key.utf8).base64EncodedString()
        let server = try await LocalServer { _ in .init(#"{"error":{"message":"Key \#(key) or \#(key.percentEncoded()) or \#(encoded) is wrong"}}"#, status: 400) }
        let error = try #require(await #expect(throws: ShellError.self) { try await declared(server, stream()).ids(key) })
        let shown = "\(error.message) \(error.recovery ?? "")"
        #expect(shown.contains("is wrong"))
        for text in [key, key.percentEncoded(), encoded] { #expect(!shown.contains(text)) }
    }

    @Test(arguments: [
        #"{"type":"basic","username":"{{ config.name }}","password":"{{ secrets.key }}"}"#, #"{"type":"basic","username":"{{ secrets.key }}","password":""}"#,
    ], [true, false]) func errorsNeverShowTheSignInAsSent(auth: String, isWhole: Bool) async throws {
        let server = try await LocalServer { request in
            let sent = request.headers["authorization"]!
            return .init(#"{"message":"Bad header \#(isWhole ? sent[...] : sent.prefix { $0 != "=" })."}"#, status: 400)
        }
        let demo = try declared(server, stream(), auth: auth, fields: #"[{"key":"name","kind":"text","label":"Name"},{"key":"key","kind":"secret","label":"Key"}]"#)
        let error = try #require(await #expect(throws: ShellError.self) { try await demo.ids(ConnectorForm.token(["name": "someone", "key": "s3cret-key"])) })
        let sent = server.requests[0].headers["authorization"]!.dropFirst(6), shown = "\(error.message) \(error.recovery ?? "")"
        #expect(shown.contains("Bad header") && !shown.contains(sent) && !shown.contains(sent.prefix { $0 != "=" }))
    }

    @Test func anIDCanNotLeadElsewhere() async throws {
        let server = try await LocalServer { $0.path == "/v1/teams" ? .init(#"{"data":[{"id":"a/b?x=1"}]}"#) : page([1]) }
        let text = stream(#""parent":{"request":{"url":"/teams"},"records":{"path":"data"}}"#, url: "/teams/{{ parent.id }}/items")
        #expect(try await declared(server, text).ids() == ["1"])
        #expect(server.requests[1].target == "/v1/teams/a%2Fb%3Fx%3D1/items")
        for id in ["..", "../../admin"] {
            let up = try await LocalServer { $0.path == "/v1/teams" ? .init(#"{"data":[{"id":"\#(id)"}]}"#) : page([1]) }
            let error = await #expect(throws: ShellError.self) { try await declared(up, text).ids() }
            #expect(error?.kind == .notAllowed && up.requests.count == 1)
        }
    }

    @Test func templatesOutsideTheSignInSeeNoSecrets() async throws {
        let server = try await LocalServer { _ in page([1]) }
        let demo = try declared(server, stream(url: "/items/{{ secrets.key }}x"), auth: #"{"type":"none"}"#)
        _ = try? await demo.ids()
        #expect(server.requests.allSatisfy { !$0.target.contains("secret-key") })
    }

    @Test func aKeyWithALineBreakIsRefused() async throws {
        let server = try await LocalServer { _ in page([1]) }
        await #expect(throws: ShellError.self) { try await declared(server, stream()).ids("abc\r\nX-Evil: 1") }
        #expect(server.requests.isEmpty)
    }

    @Test func aHugeReplyIsCutOff() async throws {
        let server = try await LocalServer { _ in page([1], #""junk":"\#(String(repeating: "x", count: 200_000))""#) }
        var demo = try declared(server, stream()); demo.limits.replyBytes = 100_000
        let error = await #expect(throws: ShellError.self) { try await demo.ids() }
        #expect(error?.message.contains("more in one reply") == true)
    }

    @Test func pagesRowsAndTimeEnd() async throws {
        let count = Mutex(0), clock = Clock()
        let server = try await LocalServer { _ in clock.pass(60); let n = count.withLock { $0 += 1; return $0 }; return page([n * 2, n * 2 + 1]) }
        let forever = stream(#""paginator":{"type":"page","param":"page"}"#)
        var pages = try declared(server, forever); pages.limits.pages = 3
        await #expect(throws: ShellError.self) { try await pages.ids() }
        #expect(server.requests.count == 3)
        var rows = try declared(server, forever); rows.limits.rows = 5
        await #expect(throws: ShellError.self) { try await rows.ids() }
        #expect(server.requests.count == 6)
        var time = try declared(server, forever, clock: clock); time.limits.duration = .seconds(150)
        await #expect(throws: ShellError.self) { try await time.ids() }
        #expect(server.requests.count == 9)
    }

    @Test func waitsAsLongAsItIsAskedTo() async throws {
        let count = Mutex(0), clock = Clock()
        let server = try await LocalServer { _ in
            switch count.withLock({ $0 += 1; return $0 }) {
            case 1: .init("{}", status: 429, headers: ["Retry-After": "7"])
            case 2: .init("{}", status: 503, headers: ["Retry-After": "Sat, 10 Oct 2026 12:00:17 GMT"])
            case 3: .init("{}", status: 500)
            default: page([1])
            }
        }
        #expect(try await declared(server, stream(), clock: clock).ids() == ["1"])
        #expect(clock.waits == [7, 11, 4])
    }

    /// Neither a number nor a date, so the usual wait applies.
    @Test(arguments: ["nan", "inf", "-5", "1e400", "99999999999999999999", "9999999999999999", "soon"]) func aWaitThatIsNoTimeIsIgnored(after: String) async throws {
        let clock = Clock(), first = Mutex(true)
        let server = try await LocalServer { _ in first.withLock { isFirst in let was = isFirst; isFirst = false; return was } ? .init("{}", status: 429, headers: ["Retry-After": after]) : page([1]) }
        #expect(try await declared(server, stream(), clock: clock).ids() == ["1"])
        #expect(clock.waits.count == 1 && clock.waits.allSatisfy { $0 > 0 && $0 <= 60 })
    }

    @Test func aWaitPastMidnightSaysTheDay() async throws {
        let clock = Clock("2026-10-10T12:00:00Z"), server = try await LocalServer { _ in .init("{}", status: 429, headers: ["Retry-After": "172800"]) }
        let error = try #require(await #expect(throws: ShellError.self) { try await declared(server, stream(), clock: clock).ids() })
        let until = Moment.parse("2026-10-12T12:00:00Z")!.formatted(date: .abbreviated, time: .shortened)
        #expect("\(error.message) \(error.recovery ?? "")".contains(until))
    }

    @Test func aLongWaitEndsTheSync() async throws {
        let clock = Clock(), server = try await LocalServer { _ in .init("{}", status: 429, headers: ["Retry-After": "9000"]) }
        let error = await #expect(throws: ShellError.self) { try await declared(server, stream(), clock: clock).ids() }
        #expect(error?.kind == .unavailable && clock.waits.isEmpty)
    }

    @Test func aRequestThatMayChangeSomethingIsSentOnce() async throws {
        let server = try await LocalServer { _ in .init("{}", status: 500) }
        let post = stream().replacing(#""url":"/items""#, with: #""url":"/items","method":"POST""#)
        await #expect(throws: ShellError.self) { try await declared(server, post).ids() }
        #expect(server.requests.count == 1)
        await #expect(throws: ShellError.self) { try await declared(server, post.replacing(#""POST""#, with: #""POST","idempotent":true"#)).ids() }
        #expect(server.requests.count == 6)
    }

    @Test func keepsToTheRateLimit() async throws {
        let clock = Clock(), server = try await LocalServer { $0.query["page"] == "5" ? page([]) : page([Int($0.query["page"]!)!]) }
        let text = stream(#""paginator":{"type":"page","param":"page"}"#).replacing(#""url":"/items""#, with: #""url":"/items","budget":"api""#)
        #expect(try await declared(server, text, more: #""limits":{"api":{"rules":[{"requests":2,"per":"minute"}]}}"#, clock: clock).ids().count == 4)
        #expect(clock.waits == [60, 60])
    }

    @Test func stopsWhenCancelled() async throws {
        let server = try await LocalServer { _ in try? await Task.sleep(for: .seconds(20)); return page([1]) }
        let demo = try declared(server, stream()), started = Date.now
        let task = Task { try await demo.ids() }
        while server.requests.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(Date.now.timeIntervalSince(started) < 10)
    }

    @Test func rulesExplainRefusals() async throws {
        let server = try await LocalServer { request in
            request.path == "/v1/empty" ? .init(#"{"code":"no_plan"}"#, status: 403) : .init(#"{"ok":false,"code":"bad_team"}"#)
        }
        let rules = #""errors":{"message_path":"code","on_success":"response.ok == false","rules":[{"status":[403],"when":"response.code == 'no_plan'","category":"empty"},{"when":"error == 'bad_team'","category":"config","message":"{{ display_name }} does not know this team."}]}"#
        #expect(try await declared(server, stream(url: "/empty"), more: rules).ids() == [])
        let error = await #expect(throws: ShellError.self) { try await declared(server, stream(), more: rules).ids() }
        #expect(error?.kind == .invalid && error?.message == "items: Demo does not know this team.")
    }
}
