import SwiftUI

/// Decides whether a transcript keeps following its end. Pure, so it can be tested.
public struct ChatScrollPosition: Equatable, Sendable {
    public var contentHeight: CGFloat
    public var containerHeight: CGFloat
    public var offset: CGFloat
    public init(contentHeight: CGFloat, containerHeight: CGFloat, offset: CGFloat) {
        self.contentHeight = contentHeight; self.containerHeight = containerHeight; self.offset = offset
    }

    var isNearEnd: Bool { offset >= contentHeight - containerHeight - 48 }

    /// Only moving up stops the following; a reply that grows leaves the offset where it was.
    public func follows(after old: ChatScrollPosition, wasFollowing: Bool) -> Bool {
        isNearEnd || (wasFollowing && offset >= old.offset)
    }
}

/// A transcript that stays at its end while a reply is written, unless the person scrolls up. A new `threadID` starts at the end.
public struct ChatTranscriptScrollView<Content: View>: View {
    private let threadID: String
    private let content: Content
    @State private var following = true
    private static var end: String { "transcript-end" }

    public init(threadID: String, @ViewBuilder content: () -> Content) { self.threadID = threadID; self.content = content() }

    public var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    content
                    Color.clear.frame(height: 1).id(Self.end).accessibilityHidden(true)
                }
                .padding(16)
                .frame(maxWidth: 752)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .onScrollGeometryChange(for: ChatScrollPosition.self) { geometry in
                ChatScrollPosition(contentHeight: geometry.contentSize.height, containerHeight: geometry.containerSize.height,
                                   offset: geometry.contentOffset.y)
            } action: { old, new in
                following = new.follows(after: old, wasFollowing: following)
                if following, new.offset < new.contentHeight - new.containerHeight - 1, new.contentHeight != old.contentHeight || new.containerHeight != old.containerHeight {
                    proxy.scrollTo(Self.end, anchor: .bottom)
                }
            }
        }
        .id(threadID)
    }
}
