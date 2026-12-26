import Foundation
import ShellCore

/// Which connection fills which table, so two accounts of one service, or a table the person made, never overwrite each other.
struct TableClaims: Codable {
    struct Claim: Codable {
        var connectionID: String; var connectorID: String; var source: String; var name: String
        /// The table holds rows of a connection that was removed while its agent access was off.
        var isHidden: Bool?
    }
    static let key = "integration.tables"
    /// By lowercased table name, as the warehouse ignores case.
    private var claims: [String: Claim] = [:]

    static func load(_ store: any KeyValueStore) throws -> TableClaims { try store.value(forKey: key) ?? TableClaims() }
    func save(_ store: any KeyValueStore) throws { try store.setValue(self, forKey: Self.key) }

    func names(connectionID: String) -> [String] { claims.values.filter { $0.connectionID == connectionID }.map(\.name).sorted() }

    var hiddenNames: [String] { claims.values.filter { $0.isHidden == true }.map(\.name) }

    mutating func hide(connectionID: String) {
        for (key, claim) in claims where claim.connectionID == connectionID { claims[key]?.isHidden = true }
    }
    /// Once a live connection's own rows are in the table.
    mutating func unhide(_ name: String, connectionID: String) {
        if claims[name.lowercased()]?.connectionID == connectionID { claims[name.lowercased()]?.isHidden = nil }
    }

    /// The table for `source`: the one it had before, else its own name, else `name_2` and so on.
    mutating func claim(_ source: String, for connection: Connection, existing: Set<String>, liveConnections: Set<String>) -> String {
        if let mine = claims.values.first(where: { $0.connectionID == connection.id && $0.source == source }) { return mine.name }
        let candidates = sequence(first: 1) { $0 + 1 }.lazy.map { $0 == 1 ? source : "\(source)_\($0)" }
        let name = candidates.first { name in
            guard let owner = claims[name.lowercased()] else { return !existing.contains(name.lowercased()) }
            // A disconnected account's table goes to the next account of the same service.
            return !liveConnections.contains(owner.connectionID) && owner.connectorID == connection.connectorID
        }!
        // Still hidden, because the old rows stay until the new ones are saved.
        claims[name.lowercased()] = Claim(connectionID: connection.id, connectorID: connection.connectorID, source: source, name: name,
                                          isHidden: claims[name.lowercased()]?.isHidden)
        return name
    }
}
