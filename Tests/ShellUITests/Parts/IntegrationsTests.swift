import ShellCore
import ShellTesting
import SwiftUI
import Testing
@testable import ShellUI

@MainActor @Suite struct IntegrationsTests {
    private let connectors: [any Connector] = [FakeConnector(id: "b", name: "Beta", summary: "Orders"), FakeConnector(id: "a", name: "Alpha", summary: "Boards"),
                                               FakeFormConnector(id: "shop", name: "Zulu"), FakeFormConnector(id: "store", name: "Écho")]

    private func ids(_ connections: [Connection] = [], _ search: String = "", _ category: ConnectorCategory? = nil) -> [[String]] {
        ConnectionsPage.sections(connectors, connections, search: search, category: category).map { [$0.id] + $0.items.map(\.id) }
    }

    @Test func connectedOnesComeFirstAndOnce() {
        #expect(ids() == [["data", "a", "b"], ["platforms", "store", "shop"]])
        let connections = [Connection(id: "1", connectorID: "shop", label: "Main shop"), Connection(id: "2", connectorID: "gone", label: "Old")]
        #expect(ids(connections) == [["connected", "1", "2"], ["data", "a", "b"], ["platforms", "store"]])
        #expect(ids(connections, "main") == [["connected", "1"]])
        #expect(ids(connections, "", .platforms) == [["connected", "1"], ["platforms", "store"]])
    }

    @Test func searchLooksAtNamesAndWhatTheyBring() {
        #expect(ids([], "echo") == [["platforms", "store"]])
        #expect(ids([], " ORDERS  beta ") == [["data", "b"]])
        #expect(ids([], "stock", .data).isEmpty && ids([], "nothing like it").isEmpty)
    }

    @Test func aLinkToAConnectedServiceOpensItsConnection() {
        let connections = [Connection(id: "1", connectorID: "shop", label: "Main")]
        #expect(["shop", "1", "store"].map { ConnectionsPage.find($0, in: connections) } == ["1", "1", "store"])
    }

    /// Every key press in the search field does this.
    @Test func aLongListStaysQuick() {
        let many: [any Connector] = (0..<500).map { FakeFormConnector(id: "c\($0)", name: "Service \($0)") }
        let time = ContinuousClock().measure { for _ in 0..<10 { _ = ConnectionsPage.sections(many, [], search: "service 4", category: nil) } }
        #expect(time < .seconds(5), "a busy Mac is slow, so this only catches a search that grew out of hand")
    }

    @Test func aSavedKeyIsShownWithoutTheRest() {
        #expect(ConnectionDetail.shown("plain", nil) == "plain")
        #expect(ConnectionDetail.shown(#"{"accessToken":"t","refreshToken":"r"}"#, FakeConnector()) == "t")
        #expect(ConnectionDetail.shown(#"{"accessToken":"","answers":{"key":"k","shop":"s"}}"#, FakeFormConnector()) == "k")
    }

    @Test func daysAreWrittenTheSameEverywhere() {
        #expect(Day.date("2026-02-28").map(Day.text) == "2026-02-28" && Day.date("") == nil && Day.date("30 days ago") == nil)
    }

    @Test func aFormConnectsAndChanges() async throws {
        let store = InMemoryStore(), connections = FakeConnections(connectors: [FakeFormConnector()], store: store)
        await #expect(throws: ShellError.self) { try await connections.connect(connectorID: "warehouse", answers: ["shop": "one"]) }
        let connection = try await connections.connect(connectorID: "warehouse", answers: ["shop": "one", "key": "k"])
        #expect(connection.label == "one")
        let changed = try await connections.change(connection, answers: ["shop": "two"])
        #expect(try changed.label == "two" && connections.answers(of: changed) == ["shop": "two"])
    }
}
