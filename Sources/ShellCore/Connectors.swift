import Foundation

// MARK: - What the interface shows about a connector

/// How far a connector has been tried.
public enum ConnectorStatus: String, Codable, Sendable {
    /// Read end to end against recorded answers, not with a real account.
    case recorded
    /// Not tested with a real account, nor with recorded answers.
    case untested

    public var title: String {
        switch self {
        case .recorded: String(localized: "Tested with samples")
        case .untested: String(localized: "Not tested yet")
        }
    }
}

/// What kind of service a connector reads.
public enum ConnectorCategory: String, Codable, Sendable, CaseIterable, Identifiable {
    case advertising, analytics, crm, data, messaging, payment, platforms

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .advertising: String(localized: "Advertising")
        case .analytics: String(localized: "Analytics")
        case .crm: String(localized: "Customers and sales")
        case .data: String(localized: "Data")
        case .messaging: String(localized: "Messages and email")
        case .payment: String(localized: "Payments and accounting")
        case .platforms: String(localized: "Work tools and shops")
        }
    }
    public var symbol: String {
        switch self {
        case .advertising: "megaphone"
        case .analytics: "chart.bar"
        case .crm: "person.2"
        case .data: "tablecells"
        case .messaging: "envelope"
        case .payment: "creditcard"
        case .platforms: "square.grid.2x2"
        }
    }
}

public extension Connector {
    var category: ConnectorCategory { .data }
    var status: ConnectorStatus? { nil }
}

// MARK: - Setup forms

/// One question in a connector's setup form.
public struct ConnectorField: Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case text, secret, date, choice, toggle, list
        case timeZone = "time_zone"
    }
    public struct Option: Sendable, Hashable {
        public var value: String, label: String
        public init(value: String, label: String) { self.value = value; self.label = label }
    }

    public var key: String
    public var label: String
    public var help: String
    public var placeholder: String
    public var kind: Kind
    /// Without an answer or a `defaultValue` the connection can't be made.
    public var isRequired: Bool
    /// A date is `YYYY-MM-DD`, a toggle `true` or `false`, a list texts with commas between.
    public var defaultValue: String?
    public var options: [Option]
    /// A choice that also takes an answer not in `options`.
    public var allowsOther: Bool
    public var id: String { key }

    public init(key: String, label: String, help: String = "", placeholder: String = "", kind: Kind = .text, isRequired: Bool = true,
                defaultValue: String? = nil, options: [Option] = [], allowsOther: Bool = false) {
        self.key = key; self.label = label; self.help = help; self.placeholder = placeholder; self.kind = kind; self.isRequired = isRequired
        self.defaultValue = defaultValue; self.options = options; self.allowsOther = allowsOther
    }
}

/// A connector whose setup asks for more than one key. Its answers go to `ConnectionManaging.connect(connectorID:answers:)`.
public protocol FormConnector: Connector {
    var fields: [ConnectorField] { get }
    /// Where to read about keys and access.
    var helpURL: URL? { get }
    /// Checks the answers without asking the service.
    func check(_ answers: [String: String]) throws
}
