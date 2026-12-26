import Foundation
import Observation
import ShellCore
import ShellEditor
import ShellStore
import ShellUI
import StarterCore

/// The app's records on screen, in step with the store, also when the MCP helper writes to it. Every change goes through here.
@Observable final class Library {
    /// Newest first.
    private(set) var projects: [Project] = []
    private(set) var notes: [Note] = []
    private(set) var tables: [TableInfo] = []
    private(set) var isLoaded = false
    /// Why the records could not be read. Nil again once they can.
    private(set) var loadError: ShellError?
    let warehouse: any Warehouse
    /// The photos in notes.
    let photos: PhotoFolder
    @ObservationIgnored private let records: Records
    @ObservationIgnored private let spotlight: (any SpotlightIndexing)?
    @ObservationIgnored private var indexed: [String: SearchResult]?
    /// Counts this app's writes, so a read that began before one never replaces it.
    @ObservationIgnored private var writes = 0
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    /// Marks the newest undo step, so that the Undo of a message knows whether its step is still the next one.
    @ObservationIgnored private var lastStep = UUID()

    init(records: Records, warehouse: any Warehouse, photos: PhotoFolder, spotlight: (any SpotlightIndexing)?) {
        self.records = records; self.warehouse = warehouse; self.photos = photos; self.spotlight = spotlight
    }

    func start(_ store: SQLiteStore, jobs: JobCenter) {
        tasks = [
            Task { for await _ in store.changes([.records]) { await reload() } },
            // An import or a sync changes the tables.
            Task { for await _ in Observations({ jobs.running.count }) { await refreshTables() } },
            // At the start, because later an Undo may bring back a note with its photos.
            Task { [records, photos] in if let texts = try? records.texts() { await photos.removeUnused(in: texts) } },
        ]
        if spotlight != nil { tasks.append(Task { while !Task.isCancelled { await updateSpotlight(); try? await Task.sleep(for: .seconds(2)) } }) }
    }

    func reload() async {
        while true {
            let before = writes
            do {
                let now = try await records.everything()
                guard before == writes else { continue }
                if projects != now.projects { projects = now.projects }
                if notes != now.notes { notes = now.notes }
                isLoaded = true; loadError = nil
            } catch {
                loadError = .wrap(error)
                ShellLog.logger("library").error("Could not read the records: \(error.localizedDescription, privacy: .public)")
            }
            return
        }
    }

    func refreshTables() async {
        if let now = try? await warehouse.tables(), now != tables { tables = now }
    }

    /// The record as it is now, or nil when it is gone.
    func current<T: AppRecord>(_ record: T) -> T? { list(T.self).first { $0.id == record.id } }

    // MARK: Changes

    /// Saves and removes records as one step that Edit > Undo takes back. False when it could not be saved.
    @discardableResult
    func change<T: AppRecord>(saving: [T] = [], removing: [T] = [], _ name: LocalizedStringResource, in window: WindowModel?) -> Bool {
        let ids = Set((saving + removing).map(\.id)), before = list(T.self).filter { ids.contains($0.id) }
        guard write(saving: saving, removing: removing, in: window) else { return false }
        register(before, saving, name, in: window)
        return true
    }

    /// Deletes records and gives the Undo for the message about it. Nil when they could not be deleted.
    func delete<T: AppRecord>(_ gone: [T], in window: WindowModel?) -> (@MainActor () -> Void)? {
        guard change(removing: gone, "Delete", in: window) else { return nil }
        let step = lastStep
        return { [self] in
            if let undo = window?.undoManager, undo.canUndo, undo.undoActionUserInfoValue(forKey: .step) as? UUID == step { undo.undo(); return }
            // Something else came after it, or it is undone already: only what is still missing comes back.
            write(saving: gone.filter { record in !list(T.self).contains { $0.id == record.id } }, removing: [], in: window)
        }
    }

    /// One keystroke: saved at once, without an undo step, because the text field has its own.
    func type<T: AppRecord>(_ record: T, in window: WindowModel?) {
        var record = record
        record.updatedAt = .now
        write(saving: [record], removing: [], in: window)
    }

    /// What the editor reports of one record's text. It has undo steps of its own. False when it could not be saved.
    func type<T: WrittenRecord>(_ text: EditorText, in id: String, _ type: T.Type, _ window: WindowModel?) -> Bool {
        guard let known = list(type).first(where: { $0.id == id }), known.written != text else { return true }
        do {
            // Gives back a newer text when an AI tool saved one meanwhile. The list then shows it, and the typed one is one Undo away.
            let now = try records.write(text, over: known.written, in: id, type)
            show(saving: now.map { [$0] } ?? [], removing: now == nil ? [known] : [])
            return true
        } catch {
            window?.toast = Toast(ShellError.wrap(error).message)
            return false
        }
    }

    /// Makes one undo step of what was typed into one field since `before`.
    func finishTyping<T: AppRecord>(_ field: WritableKeyPath<T, String>, since before: T, _ name: LocalizedStringResource, in window: WindowModel?) {
        guard let now = list(T.self).first(where: { $0.id == before.id }), now[keyPath: field] != before[keyPath: field] else { return }
        var after = before
        after[keyPath: field] = now[keyPath: field]
        register([before], [after], name, in: window)
    }

    /// One step from `before` to `after` that Edit > Undo takes back.
    private func register<T: AppRecord>(_ before: [T], _ after: [T], _ name: LocalizedStringResource, in window: WindowModel?) {
        guard let undo = window?.undoManager else { return }
        lastStep = UUID()
        undo.registerUndo(withTarget: self) { library in MainActor.assumeIsolated { library.takeBack(before, after, name, in: window) } }
        undo.setActionName(String(localized: name))
        undo.setActionUserInfoValue(lastStep, forKey: .step)
    }

    /// Only the fields that the step changed go back, because an AI tool or typing may have changed others since.
    private func takeBack<T: AppRecord>(_ before: [T], _ after: [T], _ name: LocalizedStringResource, in window: WindowModel?) {
        let now = list(T.self)
        let old = before.compactMap { record -> T? in
            let current = now.first { $0.id == record.id }
            guard let changed = after.first(where: { $0.id == record.id }) else { return current == nil ? record : nil }
            return current?.changed(from: changed, to: record)
        }
        let added = after.filter { record in !before.contains { $0.id == record.id } && now.contains { $0.id == record.id } }
        if !old.isEmpty || !added.isEmpty { change(saving: old, removing: added, name, in: window) }
    }

    @discardableResult private func write<T: AppRecord>(saving: [T], removing: [T], in window: WindowModel?) -> Bool {
        let known = list(T.self)
        do {
            // Only the fields that change here, because an AI tool may have saved others since the list was read.
            let saved = try records.replace(removing, with: saving) { now, new in
                known.first { $0.id == new.id }.map { now.changed(from: $0, to: new) } ?? new
            }
            show(saving: saved, removing: removing)
            return true
        } catch {
            window?.toast = Toast(ShellError.wrap(error).message)
            return false
        }
    }

    private func show<T: AppRecord>(saving: [T], removing: [T]) {
        writes += 1
        var now = list(T.self)
        for record in saving { if let i = now.firstIndex(where: { $0.id == record.id }) { now[i] = record } else { now.append(record) } }
        let gone = Set(removing.map(\.id)).subtracting(saving.map(\.id))
        now.removeAll { gone.contains($0.id) }
        now.sort { ($1.createdAt, $0.id) < ($0.createdAt, $1.id) }
        if T.self == Project.self { projects = now as! [Project] } else { notes = now as! [Note] }
    }

    /// By type, not by casting: an empty list casts to a list of anything.
    private func list<T: AppRecord>(_ type: T.Type) -> [T] { type == Project.self ? projects as! [T] : notes as! [T] }

    // MARK: Search

    func search(_ query: String) async -> [SearchResult] {
        let records = [projects.matching(query).prefix(20).map(\.searchResult), notes.matching(query).prefix(20).map(\.searchResult)].joined()
        return Array(records)
    }

    /// What typing `[[` in a note offers: other notes, then projects.
    func linkTargets(_ query: String, besides id: String, scheme: String) -> [NotesEditorModel.Links.Target] {
        func found<T: AppRecord>(_ records: [T], _ limit: Int) -> [NotesEditorModel.Links.Target] {
            records.matching(query).lazy.filter { $0.id != id }.prefix(limit).compactMap { record in
                record.route.url(scheme: scheme).map { NotesEditorModel.Links.Target(url: $0, title: record.name, detail: record.kind) }
            }
        }
        return found(notes, 5) + found(projects, 3)
    }

    /// Only what changed since the last time. The first time starts clean, because the helper may have deleted records while the app was closed.
    private func updateSpotlight() async {
        guard let spotlight, isLoaded else { return }
        let now = Dictionary((projects.map(\.searchResult) + notes.map(\.searchResult)).map { ($0.id, $0) }) { $1 }
        guard now != indexed else { return }
        do {
            if let indexed { try await spotlight.remove(ids: indexed.keys.filter { now[$0] == nil }) } else { try await spotlight.removeAll() }
            try await spotlight.index(now.values.filter { indexed?[$0.id] != $0 })
            indexed = now
        } catch { ShellLog.logger("library").error("Spotlight: \(error.localizedDescription, privacy: .public)") }
    }
}

extension UndoManager.UserInfoKey { fileprivate static let step = Self("step") }

extension AppRecord {
    /// This record, with every field that differs between `old` and `new` as it is in `new`.
    func changed(from old: Self, to new: Self) -> Self {
        func fields(_ record: Self) throws -> [String: JSONValue] { try JSONDecoder().decode([String: JSONValue].self, from: JSONEncoder().encode(record)) }
        guard var now = try? fields(self), let old = try? fields(old), let new = try? fields(new) else { return new }
        for key in Set(old.keys).union(new.keys) where old[key] != new[key] { now[key] = new[key] }
        guard var record = try? JSONDecoder().decode(Self.self, from: JSONEncoder().encode(now)) else { return self }
        record.updatedAt = .now
        return record
    }
}
