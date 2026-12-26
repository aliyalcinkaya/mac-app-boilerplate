import CryptoKit
import Foundation
import ShellCore

/// A stretch of time one round of requests asks for.
struct Window: Equatable { var start: Date, end: Date }

/// Reads a connector's tables, one after another.
struct Reader {
    let file: ConnectorFile, settings: Settings, templates: Templates, gateway: Gateway, names: [String: Value], now: Date, limits: SyncLimits
    let progress: @Sendable (Double?, String) -> Void
    /// Rows read in this sync, all tables together.
    let total = Counter()

    final class Counter { var rows = 0 }

    /// The answers every template may read. Secrets are not among them.
    static func names(_ file: ConnectorFile, _ settings: Settings, now: Date, templates: Templates) throws -> [String: Value] {
        var names: [String: Value] = ["config": .object(settings.config), "now": .string(Moment.rfc3339(now)), "cursor": .null, "app": .string(Gateway.appName), "vars": .object([:])]
        var vars: [String: Value] = [:]
        for pair in file.vars ?? [] { vars[pair[0]] = .string(try templates.render(pair[1], names)); names["vars"] = .object(vars) }
        return names
    }

    // MARK: Checking

    /// Asks the service for one small thing, and gives back a name for the account.
    func check() async throws -> String {
        guard let reply = try await gateway.read(file.check.request, names) else { return file.name }
        let context = names.merging(["response": reply.body, "headers": reply.headers]) { $1 }
        if let expect = file.check.expect, try !templates.test(expect, context) {
            let message = try file.check.message.map { try templates.render(translated($0), context) } ?? String(localized: "\(file.name) answered, but not as expected.")
            throw ShellError(.invalid, await gateway.clean(message), recovery: String(localized: "Check the answers in the setup form."))
        }
        for path in ["name", "email", "login", "username", "company", "data.name", "data.email", "user.name", "user.email", "account.name", "resource.name"] {
            if let text = reply.body.at(path).text, !text.isEmpty, !text.contains("/") { return await gateway.clean(String(text.prefix(80))) }
        }
        if let template = file.check.account {
            let text = try templates.render(template, context)
            if !text.isEmpty, text != "none" { return await gateway.clean(String(text.prefix(80))) }
        }
        // Else the first answer in words says best which account this is. What signs in may be a key, so it is never shown.
        let signsIn = file.auth.templates.joined()
        for field in file.fields where [.text, .choice].contains(field.kind) && field.required != false && !field.key.contains("client") && !field.key.contains("key") && !signsIn.contains("config.\(field.key)") {
            if let answer = settings.config[field.key]?.text, !answer.isEmpty { return answer }
        }
        return file.name
    }

    /// Something that stays the same for one account, whatever key reads it. Nil when the service does not say.
    func account() async throws -> String? {
        guard let reply = try await gateway.read(file.check.request, names) else { return nil }
        if let template = file.check.account {
            let text = try templates.render(template, names.merging(["response": reply.body]) { $1 })
            return text.isEmpty || text == "none" ? nil : text
        }
        for place in ["", "data", "user", "account", "resource", "content"] {
            let body = reply.body.at(place), id = body["id"], email = body["email"]
            // An id alone may be of something every account has.
            guard !email.isMissing || !id.isMissing && ["name", "username", "login"].contains(where: { !body[$0].isMissing }) else { continue }
            return Value.array([id, email] + ["uuid", "account_id", "company_id", "account.id", "app.id_code"].map(body.at)).json
        }
        return nil
    }

    /// Fills in an answer the service itself can give: the only organisation, the only site.
    static func choose(_ field: ConnectorFile.Field, _ choices: ConnectorFile.Field.Choices, _ reader: Reader) async throws -> String {
        guard let reply = try await reader.gateway.read(choices.request, reader.names) else { return "" }
        var found: [(value: String, label: String)] = []
        for record in try await reader.records(choices.records, reply, reader.names) {
            let names = reader.names.merging(["record": record]) { $1 }
            guard try choices.when.map({ try reader.templates.test($0, names) }) ?? true else { continue }
            found.append((try reader.templates.render(choices.value, names), try reader.templates.render(choices.label, names)))
        }
        if found.count == 1 { return found[0].value }
        let label = field.shownLabel
        if found.isEmpty { throw ShellError(.notFound, String(localized: "\(reader.file.name) lists nothing for “\(label)”."), recovery: String(localized: "Check what this sign-in may see.")) }
        let list = found.prefix(20).map { $0.label == $0.value ? $0.value : "\($0.label) (\($0.value))" }.joined(separator: ", ")
        throw ShellError(.invalid, String(localized: "Fill in “\(label)”. This sign-in has: \(await reader.gateway.clean(list))"))
    }

    // MARK: Tables

    /// Reads every chosen table into `folder` and gives back the tables with a file each; a table without rows has none.
    func read(into folder: URL, state: inout SyncState) async throws -> [(table: String, file: String?)] {
        var streams = try file.streams.flatMap(expanded).filter { settings.tables?.contains($0.name) ?? ($0.default != false) }
        let wanted = Set(streams.map(\.table))
        if let missing = settings.tables?.first(where: { name in !streams.contains { $0.name == name } && file.streams.allSatisfy { $0.forEachTableIn == nil } }) {
            throw ShellError(.invalid, String(localized: "\(file.name) has no table “\(missing)”."))
        }
        // A table that goes through another one's rows needs that one first.
        for stream in streams { if let from = stream.each?.from?.stream, !streams.contains(where: { $0.name == from }), let source = file.streams.first(where: { $0.name == from }) { streams.insert(source, at: 0) } }
        streams.sort { ($0.each?.from == nil ? 0 : 1, order($0)) < ($1.each?.from == nil ? 0 : 1, order($1)) }
        var logs: [String: TableLog] = [:]
        defer { logs.values.forEach { $0.close() } }
        for (index, stream) in streams.enumerated() {
            let title = translated(stream.title), done = Double(index) / Double(streams.count)
            progress(done, String(localized: "Reading \(title)…"))
            do {
                let log = try await read(stream, folder, &state, logs) { progress(done, String(localized: "\(title): \($0) rows read")) }
                logs[stream.name] = log
            } catch { throw await explained(error, title) }
        }
        return streams.filter { wanted.contains($0.table) }.map { stream in (stream.table, logs[stream.name].flatMap { $0.rows > 0 ? $0.file : nil }) }
    }

    private func order(_ stream: ConnectorFile.Stream) -> Int { file.streams.firstIndex { $0.name == stream.name } ?? 0 }

    /// Says which table a problem is about.
    func explained(_ error: any Error, _ title: String?) async -> any Error {
        if error is CancellationError { return error }
        var shown: ShellError
        switch error {
        case let error as Refusal: shown = error.error
        case let error as ShellError: shown = error
        case let error as Templates.Failure:
            shown = ShellError(.failed, String(localized: "\(file.name) sent something this app does not understand (\(await gateway.clean(error.description)))."))
        case let error as RowMaker.Failure:
            shown = ShellError(.failed, String(localized: "\(file.name) sent something this app does not understand (\(await gateway.clean(error.description)))."))
        default: shown = ShellError.wrap(error)
        }
        // `.signInExpired` goes through as it is, so a browser sign-in can be renewed.
        if let title, shown.kind != .signInExpired { shown.message = "\(title): \(shown.message)" }
        return shown
    }

    /// One table for each name the person typed, for a service whose tables are their own.
    private func expanded(_ stream: ConnectorFile.Stream) throws -> [ConnectorFile.Stream] {
        guard let key = stream.forEachTableIn else { return [stream] }
        return try Settings.list(settings.config[key]?.items?.map(\.asText).joined(separator: ",") ?? settings.config[key]?.text ?? "").map { table in
            guard table.utf8.count <= 63, table.wholeMatch(of: /[A-Za-z0-9_]+/) != nil else {
                throw ShellError(.invalid, String(localized: "“\(table)” is not a table name."), recovery: String(localized: "Use letters, digits and underscores."))
            }
            return ConnectorFile.Stream(copy: stream, table: table, prefix: file.id)
        }
    }

    private func read(_ stream: ConnectorFile.Stream, _ folder: URL, _ state: inout SyncState, _ logs: [String: TableLog], _ report: @escaping (Int) -> Void) async throws -> TableLog {
        let incremental = stream.incremental, isWhole = incremental == nil || incremental?.whole == true
        let keepsOld = !isWhole || stream.keepUnlisted == true
        let saved = keepsOld ? state.tables[stream.table].flatMap { TableLog.isIntact($0, folder) ? $0 : nil } : nil
        let log = try TableLog(stream.table, keys: stream.keys, folder: folder, saved: saved)
        var run = Run(reader: self, stream: stream, log: log, maker: RowMaker(stream, templates), names: names, report: report)
        var cursor = isWhole ? nil : saved?.cursor
        run.names["cursor"] = cursor.map { Value.string($0) } ?? Value.null
        func save(_ state: inout SyncState) throws {
            try log.flush()
            let old = state.tables[stream.table]?.file
            var table = log.state; table.cursor = cursor
            state.tables[stream.table] = table
            try state.save(folder)
            if let old, old != log.file { for name in [old, old + ".keys"] { try? FileManager.default.removeItem(at: folder.appending(path: name)) } }
        }
        if try stream.when.map({ try templates.test($0, run.names) }) ?? true {
            let partitions = try partitions(stream, logs)
            if let incremental, incremental.cursorField == nil || incremental.window != nil {
                let zone = try zone(incremental, run.names)
                for window in try windows(incremental, cursor: cursor, whole: isWhole, zone, run.names) {
                    if let column = stream.replaceDaysOf, !isWhole {
                        try log.remove(days: Moment.day(window.start, zone)...Moment.day(max(window.end.addingTimeInterval(-0.001), window.start), zone), column: column)
                    }
                    for partition in partitions { try await run.read(window, partition, zone) }
                    guard !isWhole else { continue }
                    let reached = window.end <= now ? window.end : window.start <= now ? window.start : nil
                    if let reached, cursor.flatMap({ Moment.read(.string($0)) }).map({ reached > $0 }) ?? true { cursor = Moment.rfc3339(reached) }
                    try save(&state)
                }
            } else {
                if let incremental, cursor == nil { run.names["cursor"] = .string(try templates.render(incremental.start, run.names)) }
                else if let days = incremental?.lookbackDays, let time = cursor.flatMap({ Moment.read(.string($0)) }) {
                    run.names["cursor"] = .string(Moment.rfc3339(time.addingTimeInterval(-86_400 * Double(days))))
                }
                run.cursorField = isWhole ? nil : incremental?.cursorField
                run.newest = cursor
                for partition in partitions { try await run.read(nil, partition, Moment.utc) }
                cursor = run.newest
            }
        }
        try log.finish()
        try save(&state)
        return log
    }

    private func zone(_ incremental: ConnectorFile.Stream.Incremental, _ names: [String: Value]) throws -> TimeZone {
        guard let text = try incremental.window?.zone.map({ try templates.render($0, names) }), !text.isEmpty else { return Moment.utc }
        guard let zone = TimeZone(identifier: text) else { throw ShellError(.invalid, String(localized: "“\(text)” is not a time zone.")) }
        return zone
    }

    /// The stretches of time to ask for. The last one ends now, or tonight when the file reads whole days.
    func windows(_ incremental: ConnectorFile.Stream.Incremental, cursor: String?, whole: Bool, _ zone: TimeZone, _ names: [String: Value]) throws -> [Window] {
        let text = try templates.render(incremental.start, names)
        guard var start = Moment.parse(text, day: zone) else { throw ShellError(.invalid, String(localized: "“\(text)” is not a date.")) }
        if let cursor = cursor.flatMap({ Moment.read(.string($0)) }) { start = cursor.addingTimeInterval(-86_400 * Double(incremental.lookbackDays ?? 0)) }
        let today = Moment.addDays(now, 0, zone)
        if let days = incremental.maxLookbackDays { start = max(start, Moment.addDays(now, -(days - 1), zone)) }
        guard let step = incremental.window, !whole else { return start < now ? [Window(start: start, end: now)] : [] }
        var day = Moment.addDays(start, 0, zone), made: [Window] = []
        while day <= now {
            let next = day < today ? min(Moment.addDays(day, max(step.backfillStepDays ?? step.stepDays, 1), zone), today) : Moment.addDays(day, max(step.stepDays, 1), zone)
            made.append(Window(start: day, end: next))
            day = next
        }
        return made
    }

    private func partitions(_ stream: ConnectorFile.Stream, _ logs: [String: TableLog]) throws -> [Value?] {
        guard let each = stream.each else { return [nil] }
        if let values = each.values { return values.map(Value.string) }
        if let from = each.from { return try logs[from.stream]?.values(of: from.column) ?? [] }
        guard let key = each.config else { return [nil] }
        let answer = settings.config[key] ?? .null
        return answer.items ?? Settings.list(answer.text ?? "").map(Value.string)
    }

    /// The records in a reply, before any is filtered out. A first page without the list the file names is a mistake, not an empty table.
    func records(_ spec: ConnectorFile.Records?, _ reply: Gateway.Reply, _ names: [String: Value], isFirst: Bool = true) async throws -> [Value] {
        if let when = spec?.when, try !templates.test(when, names.merging(["response": reply.body, "headers": reply.headers]) { $1 }) { return [] }
        if isFirst, let path = spec?.path, spec?.mayBeMissing != true, reply.body.lacks(path), await !gateway.meansNothing(reply, names) {
            throw Templates.Failure(description: "a reply without “\(path)”")
        }
        let found = reply.body.at(spec?.path ?? "")
        if let path = spec?.path, !found.isMissing, found.items == nil, found.fields == nil { throw Templates.Failure(description: "a reply without a list in “\(path)”") }
        var records = found.isMissing ? [] : found.items ?? [found]
        if let field = spec?.field { records = records.map { $0.at(field) }.filter { !$0.isMissing } }
        if let nested = spec?.nested {
            records = records.flatMap { record in
                guard var fields = record.fields, let inner = fields.removeValue(forKey: nested)?.items else { return [record] }
                return [.object(fields)] + inner
            }
        }
        return records
    }
}

/// Reads one table: goes through its pages, lists under lists and lookups, and writes the rows.
private struct Run {
    private struct TooMuch: Error {}
    let reader: Reader, stream: ConnectorFile.Stream, log: TableLog, maker: RowMaker
    var names: [String: Value]
    let report: (Int) -> Void
    var cursorField: String?
    /// The latest time in `cursorField` so far, as the service wrote it.
    var newest: String?

    init(reader: Reader, stream: ConnectorFile.Stream, log: TableLog, maker: RowMaker, names: [String: Value], report: @escaping (Int) -> Void) {
        self.reader = reader; self.stream = stream; self.log = log; self.maker = maker; self.names = names; self.report = report
    }

    mutating func read(_ window: Window?, _ partition: Value?, _ zone: TimeZone) async throws {
        let split = window == nil || stream.incremental?.whole == true ? nil : stream.incremental?.window?.split
        var waiting = [window]
        while !waiting.isEmpty {
            let window = waiting.removeFirst()
            var names = names
            names["partition"] = partition
            if let window {
                names["window"] = .object(["start": .string(Moment.rfc3339(window.start)), "end": .string(Moment.rfc3339(window.end)),
                                           "days": .double(window.end.timeIntervalSince(window.start) / 86_400), "first": .string(Moment.day(window.start, zone))])
            }
            let minutes = Double(split?.minMinutes ?? 60) * 60
            let maySplit = split != nil && window.map { $0.end.timeIntervalSince($0.start) > minutes } ?? false
            let maySlice = split?.slices != nil && !maySplit
            do { try await read(names, split: maySplit || maySlice ? split : nil) }
            catch is TooMuch {
                if maySplit, let window {
                    let middle = Date(timeIntervalSince1970: ((window.start.timeIntervalSince1970 + window.end.timeIntervalSince1970) / 2).rounded())
                    waiting.insert(contentsOf: [Window(start: window.start, end: middle), Window(start: middle, end: window.end)], at: 0)
                } else if let slices = split?.slices { try await read(slices, names) }
            }
        }
    }

    /// Too many rows for one answer: asks for those after the last one read, until there are no more.
    private mutating func read(_ slices: ConnectorFile.Stream.Split.Slices, _ names: [String: Value]) async throws {
        var names = names, last: String?
        while true {
            names["slice"] = .object(["after": last.map(Value.string) ?? .null])
            let (count, record) = try await read(names, split: nil)
            guard count >= slices.rows, let record else { return }
            let key = try reader.templates.render(slices.key, names.merging(["record": record]) { $1 })
            guard key != last else { throw stuck }
            last = key
        }
    }

    private var stuck: ShellError { ShellError(.failed, String(localized: "\(reader.file.name) keeps sending the same page, so reading stopped.")) }

    @discardableResult
    private mutating func read(_ names: [String: Value], split: ConnectorFile.Stream.Split?) async throws -> (Int, Value?) {
        guard let parent = stream.parent else {
            guard let request = stream.request else { return (0, nil) }
            return try await pages(request, stream.records, stream.paginator, names, split: split)
        }
        var state = PageState()
        while let page = try await next(parent.request, parent.records, parent.paginator, names, &state, split: split) {
            for record in page.records {
                var names = page.names
                names["parent"] = record
                if let embedded = parent.embedded, try embedded.only == true || embedded.when.map({ try reader.templates.test($0, names) }) ?? true {
                    let items = record.at(embedded.records).items ?? []
                    try await write(items.enumerated().map { index, item in
                        guard let name = embedded.index, var fields = item.fields else { return item }
                        fields[name] = .int(Int64(index)); return .object(fields)
                    }, names)
                } else if let request = stream.request {
                    _ = try await pages(request, stream.records, stream.paginator, names, split: nil)
                }
            }
        }
        return (state.fetched, state.record)
    }

    private mutating func pages(_ request: ConnectorFile.Request, _ spec: ConnectorFile.Records?, _ paginator: ConnectorFile.Paginator?, _ names: [String: Value],
                                split: ConnectorFile.Stream.Split?) async throws -> (Int, Value?) {
        var state = PageState()
        while let page = try await next(request, spec, paginator, names, &state, split: split) {
            try await write(page.records, page.names)
        }
        return (state.fetched, state.record)
    }

    // MARK: Pages

    private struct PageState {
        /// `fetched` and `record`, the last one, also count what the filter leaves out.
        var number = 0, fetched = 0, record: Value?, token: String?, address: URL?, home: URL?, isDone = false
        var seen = Set<String>(), last: [Value] = []
    }

    private func next(_ request: ConnectorFile.Request, _ spec: ConnectorFile.Records?, _ paginator: ConnectorFile.Paginator?, _ names: [String: Value],
                      _ state: inout PageState, split: ConnectorFile.Stream.Split?) async throws -> (records: [Value], names: [String: Value])? {
        guard !state.isDone else { return nil }
        guard state.number < reader.limits.pages else {
            throw ShellError(.failed, String(localized: "\(reader.file.name) sent more pages than this app reads."), recovery: String(localized: "Choose a later start date or fewer tables."))
        }
        let templates = reader.templates
        func page(_ records: Int, _ last: Value?) -> Value {
            .object(["number": .int(Int64(state.number)), "token": .string(state.token ?? ""), "fetched": .int(Int64(state.fetched)), "records": .int(Int64(records)), "last": last ?? .null])
        }
        var names = names
        names["page"] = page(0, nil)
        var ask = Gateway.Page()
        ask.address = state.address?.absoluteString
        if let p = paginator, state.address == nil {
            func place(_ name: String?, _ value: Int) { if let name { if p.location == "json" { ask.json.append((name, .int(Int64(value)))) } else { ask.params.append((name, String(value))) } } }
            switch p.type {
            case .page: place(p.param, (p.start ?? 1) + state.number); if let size = p.size { place(p.sizeParam, size) }
            case .offset: place(p.param, state.number * (p.limit ?? 0)); place(p.limitParam, p.limit ?? 0)
            case .cursor where state.token != nil:
                ask.params += try (p.params ?? [:]).sorted { $0.key < $1.key }.map { ($0.key, try templates.render($0.value, names)) }
                ask.form += try (p.form ?? [:]).sorted { $0.key < $1.key }.map { ($0.key, try templates.render($0.value, names)) }
                ask.json += try (p.json ?? [:]).sorted { $0.key < $1.key }.compactMap { key, text in try templates.json(.string(text), names).map { (key, $0) } }
            default: break
            }
        }
        let isFirst = state.number == 0
        if isFirst, paginator?.type == .nextUrl { state.home = try await reader.gateway.address(request, names) }
        let reply: Gateway.Reply?
        do { reply = try await reader.gateway.read(request, names, page: ask, failing: isFirst ? Set(split?.onStatus ?? []) : []) }
        catch let refusal as Refusal where isFirst && split?.onStatus?.contains(refusal.status) == true { throw TooMuch() }
        guard let reply else { state.isDone = true; return nil }
        names["response"] = reply.body; names["headers"] = reply.headers
        if isFirst, let when = split?.when, try templates.test(when, names) { throw TooMuch() }
        var records = try await reader.records(spec, reply, names, isFirst: isFirst)
        // A service that has no more pages may send the last one again.
        if [.page, .offset].contains(paginator?.type) {
            guard records.isEmpty || records != state.last else { state.isDone = true; return nil }
            state.last = records
        }
        let count = records.count
        state.fetched += count; state.record = records.last ?? state.record
        names["page"] = page(count, records.last)
        state.isDone = try !advance(paginator, count, names, &state)
        if let filter = spec?.filter { records = try records.filter { try templates.test(filter, names.merging(["record": $0]) { $1 }) } }
        return (records, names)
    }

    /// Whether there is another page, and where.
    private func advance(_ paginator: ConnectorFile.Paginator?, _ count: Int, _ names: [String: Value], _ state: inout PageState) throws -> Bool {
        guard let p = paginator else { return false }
        // An address or token in the reply says there is more, even after a page without records. One made from the page itself does not.
        if count == 0, ![.cursor, .nextUrl].contains(p.type) || (p.token ?? p.from ?? "").contains(/(^|[^.\w])page\./) { return false }
        if let stop = p.stopWhen, try reader.templates.test(stop, names) { return false }
        state.number += 1
        switch p.type {
        case .page: return p.size.map { count >= $0 } ?? true
        case .offset: return count >= p.limit ?? 1
        case .cursor:
            let token = try reader.templates.render(p.token ?? "", names).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty, token != "none" else { return false }
            guard state.seen.insert(token).inserted else { if count == 0 { return false }; throw stuck }
            state.token = token
            return true
        case .nextUrl:
            let address = try reader.templates.render(p.from ?? "", names).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !address.isEmpty, address != "none" else { return false }
            guard state.seen.insert(address).inserted else { if count == 0 { return false }; throw stuck }
            // Some services leave the host out.
            guard let next = URL(string: address, relativeTo: state.address ?? state.home)?.absoluteURL,
                  p.samePath != true || next.path(percentEncoded: true) == state.home?.path(percentEncoded: true) else {
                throw ShellError(.notAllowed, String(localized: "\(reader.file.name) sent this app to an address it may not use, so it stopped."))
            }
            state.address = next
            return true
        }
    }

    // MARK: Rows

    private mutating func write(_ records: [Value], _ names: [String: Value]) async throws {
        let records = try await looked(up: records, names)
        for record in records {
            let row = try maker.row(record, names)
            if let field = cursorField { note(row[field]?.isMissing == false ? row[field]! : record.at(field)) }
            try log.add(row)
        }
        reader.total.rows += records.count
        guard reader.total.rows <= reader.limits.rows else {
            throw ShellError(.failed, String(localized: "\(reader.file.name) sent more rows than this app reads in one sync."), recovery: String(localized: "Choose a later start date or fewer tables."))
        }
        if !records.isEmpty { report(log.rows) }
    }

    private mutating func note(_ value: Value) {
        // One that is no time, or lies ahead, would make every later sync fail or miss rows. Clocks differ by up to 14 hours.
        guard let time = Moment.read(value), time < reader.now.addingTimeInterval(86_400) else { return }
        if newest.flatMap({ Moment.read(.string($0)) }).map({ time > $0 }) ?? true { newest = value.asText }
    }

    /// Adds what a second request says about each record.
    private func looked(up records: [Value], _ names: [String: Value]) async throws -> [Value] {
        guard let lookup = stream.lookup, !records.isEmpty else { return records }
        var made: [Value] = []
        for start in stride(from: 0, to: records.count, by: max(lookup.batch, 1)) {
            let batch = Array(records[start..<min(start + max(lookup.batch, 1), records.count)])
            let ids = batch.map { $0.at(lookup.id) }.filter { !$0.isMissing }
            var found: [String: Value] = [:]
            if !ids.isEmpty {
                let context = names.merging(["lookup": .object(["inputs": .array(ids.map { .object(["id": $0]) })])]) { $1 }
                let reply = try await reader.gateway.read(lookup.request, context)
                for answer in reply?.body.at(lookup.results).items ?? [] { found[answer.at(lookup.key).asText] = answer }
            }
            made += batch.map { record in
                guard var fields = record.fields else { return record }
                fields[lookup.into] = found[record.at(lookup.id).asText] ?? .null
                return .object(fields)
            }
        }
        return made
    }
}

extension ConnectorFile.Stream {
    init(copy: ConnectorFile.Stream, table: String, prefix: String) {
        func named(_ text: String) -> String { text.replacingOccurrences(of: "{table}", with: table) }
        name = table; title = table; `default` = nil; when = copy.when; forEachTableIn = nil; each = copy.each; parent = copy.parent
        request = copy.request.map { ConnectorFile.Request(url: named($0.url), method: $0.method, params: $0.params, headers: $0.headers, form: $0.form, json: $0.json, budget: $0.budget, idempotent: $0.idempotent) }
        records = copy.records; paginator = copy.paginator; lookup = copy.lookup; incremental = copy.incremental; columns = copy.columns; columnsAndRecord = copy.columnsAndRecord
        self.table = "\(prefix)_\(table)"; schema = copy.schema; keys = copy.keys; keepUnlisted = copy.keepUnlisted; replaceDaysOf = copy.replaceDaysOf
    }
}
