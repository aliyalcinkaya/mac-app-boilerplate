import CoreSpotlight
import ShellCore
import UniformTypeIdentifiers

/// Puts the app's records in the Mac's own search.
public struct SystemSpotlight: SpotlightIndexing {
    private let scheme: String
    private let connect: (@Sendable (CSSearchableItem, SearchResult) -> Void)?

    /// Nil where records must not reach the Mac's search: a preview or test build, or outside an app bundle.
    /// `connect` ties a result to the app's own `AppEntity`, so that Siri and Shortcuts know it is the same thing.
    @MainActor public init?(identity: AppIdentity, paths: AppPaths, connect: (@Sendable (CSSearchableItem, SearchResult) -> Void)? = nil) {
        guard runsInAppBundle, !paths.isIsolated, CSSearchableIndex.isIndexingAvailable() else { return nil }
        scheme = identity.urlScheme; self.connect = connect
    }

    public func index(_ items: [SearchResult]) async throws {
        for start in stride(from: 0, to: items.count, by: 500) {
            let batch = items[start..<min(start + 500, items.count)]
            // An item whose route changed would otherwise stay twice.
            try await remove(ids: batch.map(\.id))
            try await CSSearchableIndex.default().indexSearchableItems(batch.compactMap { result in
                let item = Self.item(for: result, scheme: scheme)
                if let item { connect?(item, result) }
                return item
            })
        }
    }

    public func remove(ids: [String]) async throws {
        try await CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: ids.map(Self.domain))
    }

    public func removeAll() async throws { try await CSSearchableIndex.default().deleteAllSearchableItems() }

    /// The page for a result the person opened, from `application(_:continue:restorationHandler:)` or `.onContinueUserActivity`.
    public static func route(from activity: NSUserActivity, scheme: String) -> Route? {
        guard activity.activityType == CSSearchableItemActionType,
              let link = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String, let url = URL(string: link) else { return nil }
        return Route(url: url, scheme: scheme)
    }

    /// macOS hands back only the unique identifier of an opened result, so that holds the link.
    /// The record's id goes in the domain, so it can still be removed by id.
    static func item(for result: SearchResult, scheme: String) -> CSSearchableItem? {
        guard let link = result.route.url(scheme: scheme) else { return nil }
        let attributes = CSSearchableItemAttributeSet(contentType: .content)
        attributes.title = result.title; attributes.contentDescription = result.subtitle
        // Two records may share a page; the fragment keeps them apart and Route ignores it.
        return CSSearchableItem(uniqueIdentifier: "\(link.absoluteString)#\(domain(result.id))", domainIdentifier: domain(result.id), attributeSet: attributes)
    }

    /// Hex, because a dot in a domain means a parent and child.
    static func domain(_ id: String) -> String { id.utf8.map { String(format: "%02x", $0) }.joined() }
}
