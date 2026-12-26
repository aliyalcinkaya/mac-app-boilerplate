import SwiftUI

/// The bar above a chat: a title and icon buttons.
public struct ChatPaneHeader<Actions: View>: View {
    private let title: String
    private let actions: Actions
    public init(title: String, @ViewBuilder actions: () -> Actions) { self.title = title; self.actions = actions() }

    public var body: some View {
        HStack(spacing: 10) {
            Text(verbatim: title).font(.headline).lineLimit(1).truncationMode(.tail).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            actions.buttonStyle(.borderless)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

/// The rounded card a message is typed in: the input above, controls below.
public struct ChatComposerContainer<Input: View, Controls: View>: View {
    private let input: Input
    private let controls: Controls
    public init(@ViewBuilder input: () -> Input, @ViewBuilder controls: () -> Controls) { self.input = input(); self.controls = controls() }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16)
        VStack(alignment: .leading, spacing: 10) { input; controls }
            .padding(13)
            .background(.background, in: shape)
            .overlay { shape.stroke(.quaternary) }
    }
}

/// The round Send or Stop symbol, used inside a button.
public struct ChatComposerActionGlyph: View {
    private let running: Bool
    private let enabled: Bool
    public init(running: Bool, enabled: Bool) { self.running = running; self.enabled = enabled }

    public var body: some View {
        let active = running || enabled
        Image(systemName: running ? "stop.fill" : "arrow.up")
            .font(.body.bold())
            .foregroundStyle(active ? Color.white : Color.secondary)
            .frame(width: 26, height: 26)
            .background(active ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary), in: Circle())
    }
}

/// What the person wrote, on the trailing edge.
public struct ChatUserBubble: View {
    private let text: String
    public init(text: String) { self.text = text }

    public var body: some View {
        Text(verbatim: text)
            .textSelection(.enabled)
            .padding(.horizontal, 13)
            .padding(.vertical, 9)
            .background(.tint.opacity(0.11), in: RoundedRectangle(cornerRadius: 15))
            .padding(.leading, 24)
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// The card around a request that needs a decision; outlined in orange while it waits.
public struct ChatDecisionCard<Content: View>: View {
    private let pending: Bool
    private let content: Content
    public init(pending: Bool, @ViewBuilder content: () -> Content) { self.pending = pending; self.content = content() }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        VStack(alignment: .leading, spacing: 9) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(.background, in: shape)
            .overlay { shape.strokeBorder(pending ? AnyShapeStyle(.orange.opacity(0.55)) : AnyShapeStyle(.quaternary)) }
    }
}
