import CryptoKit
import Foundation
import GRDB
import ShellCore
import ShellStore

/// A record the person makes. Lists, search, undo, copy and paste, files and links work for any type that has these.
public protocol AppRecord: Codable, Sendable, Identifiable, Hashable, FetchableRecord, PersistableRecord where ID == String {
    /// The page that shows it, and the first part of its link.
    static var page: String { get }
    static var symbol: String { get }
    var name: String { get }
    var searchText: String { get }
    var kind: String { get }
    var createdAt: Date { get }
    var updatedAt: Date { get set }
    /// How it leaves the app and comes back: copy, paste, drag, drop, Quick Look.
    var markdown: String { get }
    init(markdown: String)
}

public extension AppRecord {
    var route: Route { Route(Self.page, item: id) }
    var searchResult: SearchResult { SearchResult(id: "\(Self.page)-\(id)", title: name, subtitle: kind, symbol: Self.symbol, route: route) }
}

/// A record with a text that the person writes in the editor.
public protocol WrittenRecord: AppRecord {
    var written: EditorText { get set }
    /// What an AI tool replaced, until the person decides about it.
    var replaced: ReplacedText? { get set }
}

public struct ReplacedText: Codable, Hashable, Sendable {
    /// The last text of the person's own.
    public var text: EditorText
    /// The Markdown the tool put in its place.
    public var tool: String
}

public extension WrittenRecord {
    /// For AI tools: a short name for this exact text, so that a tool can show it has read what it replaces.
    var version: String { SHA256.hash(data: Data(written.markdown.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined() }

    /// Puts an AI tool's text in place of the person's, which stays at hand. When a tool goes over its own text again, the person's stays.
    mutating func replaceText(byTool markdown: String) {
        let old = written
        guard markdown != old.markdown else { return }
        if replaced?.tool == old.markdown { replaced?.tool = markdown }
        else if !old.markdown.allSatisfy(\.isWhitespace) { replaced = ReplacedText(text: old, tool: markdown) }
        written = EditorText(markdown)
    }
}

public struct Project: WrittenRecord {
    public enum Status: String, Codable, Sendable, CaseIterable {
        case active, waiting, done
        public var title: String {
            switch self {
            case .active: String(localized: "Active")
            case .waiting: String(localized: "Waiting on you")
            case .done: String(localized: "Done")
            }
        }
    }
    public static let databaseTableName = "project", page = "projects", symbol = "folder"
    public var id: String
    public var title: String
    public var notes: String
    public var status: Status
    /// A calendar day such as 2026-12-31, and not a moment: it is the same day in every time zone.
    public var due: String?
    public var createdAt: Date
    public var updatedAt: Date
    /// The editor's own form of the notes. See `EditorText`.
    public var document: String?
    public var replaced: ReplacedText?

    public init(id: String = UUID().uuidString, title: String = "", notes: String = "", status: Status = .active, due: String? = nil, createdAt: Date = .now) {
        self.id = id; self.title = title; self.notes = notes; self.status = status; self.due = due
        self.createdAt = createdAt; updatedAt = createdAt
    }

    public var written: EditorText { get { EditorText(notes, document: document) } set { notes = newValue.markdown; document = newValue.document } }
    public var name: String { title.isEmpty ? String(localized: "Untitled project") : title }
    public var searchText: String { "\(title)\n\(notes)" }
    public var kind: String { String(localized: "Project, \(status.title)") }

    public var markdown: String {
        ["# \(title)", ["Status: \(status.rawValue)", due.map { "Due: \($0)" }].compactMap(\.self).joined(separator: "\n"), notes]
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// The first line is the title. Status and due lines count when they come right after it, up to an empty line.
    public init(markdown: String) {
        self.init()
        var lines = markdown.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines)[...]
        title = lines.popFirst().map { $0.trimmingPrefix(/#+\s+/).trimmingCharacters(in: .whitespaces) } ?? ""
        while lines.first?.allSatisfy(\.isWhitespace) == true { lines.removeFirst() }
        let fields = lines.startIndex
        while let line = lines.first {
            if let match = line.wholeMatch(of: /Status: (\w+)/), let status = Status(rawValue: String(match.1)) { self.status = status }
            else if let match = line.wholeMatch(of: /Due: (\S+)/), Date(day: String(match.1)) != nil { due = String(match.1) }
            else { break }
            lines.removeFirst()
        }
        if lines.startIndex > fields, lines.first?.allSatisfy(\.isWhitespace) == true { lines.removeFirst() }
        notes = lines.joined(separator: "\n")
    }
}

public struct Note: WrittenRecord {
    public static let databaseTableName = "note", page = "notes", symbol = "note.text"
    public var id: String
    /// Markdown. The first line is the note's name.
    public var text: String
    public var createdAt: Date
    public var updatedAt: Date
    /// The editor's own form of the text. See `EditorText`.
    public var document: String?
    public var replaced: ReplacedText?

    public init(id: String = UUID().uuidString, text: String = "", createdAt: Date = .now) {
        self.id = id; self.text = text; self.createdAt = createdAt; updatedAt = createdAt
    }
    public init(markdown: String) { self.init(text: markdown) }

    public var written: EditorText { get { EditorText(text, document: document) } set { text = newValue.markdown; document = newValue.document } }

    /// Puts a summary below the line that is the note's name.
    public static func inserting(_ summary: String, into text: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var next = (lines.firstIndex { words(in: $0) != nil } ?? lines.firstIndex { !$0.allSatisfy(\.isWhitespace) } ?? lines.startIndex) + 1
        // Not into a table.
        if lines[next - 1].hasPrefix("|") { while next < lines.count, lines[next].hasPrefix("|") { next += 1 } }
        let rest = lines[next...].joined(separator: "\n").trimmingPrefix(/\n+/)
        return [lines[..<next].joined(separator: "\n"), summary, String(rest)].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// The first line that has words.
    public var name: String {
        text.split(whereSeparator: \.isNewline).lazy.prefix(20).compactMap(Self.words).first ?? String(localized: "New note")
    }

    /// A line without the marks of headings, lists, quotes, bold, links and sections. Nil when nothing is left.
    private static func words(in line: Substring) -> String? {
        let line = String(line.trimmingPrefix(/\s*(>\s*)*((#+|[-*+](\s+\[[ xX]\])?|\d+\.)\s+)?/))
        // The kind of a callout, which the editor shows as a word of its own.
        if line.wholeMatch(of: /\[!\w+\]\s*/) != nil { return nil }
        let words = (try? AttributedString(markdown: line, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))).map { words in
            words.runs.filter { $0.inlinePresentationIntent?.contains(.inlineHTML) != true }.map { String(words[$0.range].characters) }.joined()
                // Foundation's sign for a photo without a description.
                .replacing("\u{FFFC}", with: "")
        } ?? line
        return words.allSatisfy(\.isWhitespace) ? nil : words.trimmingCharacters(in: .whitespaces)
    }
    public var searchText: String { text }
    public var kind: String { String(localized: "Note") }
    public var markdown: String { text }
}

public extension Date {
    /// A calendar day on this Mac, such as 2026-12-31.
    var day: String { formatted(dayStyle) }
    /// Nil for a day that does not exist. The parser alone makes 3 March of 2026-02-31.
    init?(day: String) {
        guard let date = try? Date(day, strategy: dayStyle), date.day == day else { return nil }
        self = date
    }
}

private var dayStyle: Date.ISO8601FormatStyle { Date.ISO8601FormatStyle(timeZone: .current).year().month().day() }

/// The app's own tables, in the same file as the shell's.
public struct Records: Sendable {
    let pool: DatabasePool

    /// Never change a migration that has shipped; add the next one. The app and the helper both run these.
    public static func migrations(_ migrator: inout DatabaseMigrator) {
        migrator.registerMigration("1-projects-and-notes") { db in
            try db.create(table: Project.databaseTableName) { t in
                t.primaryKey("id", .text)
                t.column("title", .text).notNull()
                t.column("notes", .text).notNull()
                t.column("status", .text).notNull()
                t.column("due", .datetime)
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
            try db.create(table: Note.databaseTableName) { t in
                t.primaryKey("id", .text)
                t.column("text", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("updatedAt", .datetime).notNull()
            }
        }
        // Every text stays as it is. The editor adds its document when somebody next changes one.
        migrator.registerMigration("2-documents") { db in
            for table in [Project.databaseTableName, Note.databaseTableName] {
                try db.alter(table: table) { t in
                    t.add(column: "document", .text)
                    t.add(column: "replaced", .text)
                }
            }
        }
        // A due date was the moment the day began. Each becomes the day that this Mac shows for it.
        migrator.registerMigration("3-due-days") { db in
            for row in try Row.fetchAll(db, sql: "SELECT id, due FROM project WHERE due IS NOT NULL") {
                guard let due = Date.fromDatabaseValue(row["due"]) else { continue }
                try db.execute(sql: "UPDATE project SET due = ? WHERE id = ?", arguments: [due.day, row["id"] as String])
            }
        }
    }

    /// Newest first, by creation, so nothing moves while someone types.
    public func all<T: AppRecord>(_ type: T.Type = T.self) throws -> [T] {
        try pool.read { try Self.newestFirst().fetchAll($0) }
    }

    /// Both lists as they were at one moment.
    public func everything() async throws -> (projects: [Project], notes: [Note]) {
        try await pool.read { db in (try Self.newestFirst().fetchAll(db), try Self.newestFirst().fetchAll(db)) }
    }

    private static func newestFirst<T: AppRecord>() -> QueryInterfaceRequest<T> { T.order(Column("createdAt").desc, Column("id")) }

    public func find<T: AppRecord>(_ id: String, _ type: T.Type = T.self) throws -> T? { try pool.read { try T.fetchOne($0, key: id) } }

    /// All of it or nothing. Swapping the two lists takes a change back. `merge` gets each record as it is in the file now and the new one,
    /// and says what to save. Gives the records as they were saved.
    @discardableResult public func replace<T: AppRecord>(_ old: [T], with new: [T], merge: (_ now: T, _ new: T) -> T = { $1 }) throws -> [T] {
        let gone = Set(old.map(\.id)).subtracting(new.map(\.id))
        return try pool.write { db in
            _ = try T.deleteAll(db, keys: Array(gone))
            return try new.map { new in
                let record = try T.fetchOne(db, key: new.id).map { merge($0, new) } ?? new
                try record.save(db)
                return record
            }
        }
    }

    public func save<T: AppRecord>(_ record: T) throws { try replace([], with: [record]) }

    /// Reads one record, changes it and saves it in one step, so that nothing saved meanwhile is lost. Gives the record as it is afterwards,
    /// or nil when it is gone.
    public func change<T: AppRecord>(_ id: String, _ type: T.Type = T.self, _ change: (inout T) throws -> Void) throws -> T? {
        try pool.write { db in
            guard var record = try T.fetchOne(db, key: id) else { return nil }
            try change(&record)
            record.updatedAt = .now
            try record.update(db)
            return record
        }
    }

    /// Saves what the person typed into one record's text, and nothing else of it. `known` is the text they typed over. When there is another
    /// by now, an AI tool was faster, and nothing is saved. Gives the record as it is afterwards, or nil when it is gone.
    public func write<T: WrittenRecord>(_ text: EditorText, over known: EditorText, in id: String, _ type: T.Type = T.self) throws -> T? {
        try pool.write { db in
            guard var record = try T.fetchOne(db, key: id), record.written.markdown == known.markdown, record.written != text else { return try T.fetchOne(db, key: id) }
            record.written = text; record.updatedAt = .now
            try record.update(db)
            return record
        }
    }

    /// Every text that may name a photo.
    public func texts() throws -> [String] {
        func texts(_ record: some WrittenRecord) -> [String] { [record.written, record.replaced?.text].compactMap(\.self).flatMap { [$0.markdown, $0.document ?? ""] } }
        return try all(Project.self).flatMap(texts) + all(Note.self).flatMap(texts)
    }
}

public extension Array where Element: AppRecord {
    /// Records that hold every word, those with it in the name first. All of them for an empty query.
    func matching(_ query: String) -> [Element] {
        let words = query.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return self }
        let hits = filter { record in words.allSatisfy { record.searchText.localizedStandardContains($0) } }
        let named = hits.filter { record in words.allSatisfy { record.name.localizedStandardContains($0) } }
        let ids = Set(named.map(\.id))
        return named + hits.filter { !ids.contains($0.id) }
    }
}
