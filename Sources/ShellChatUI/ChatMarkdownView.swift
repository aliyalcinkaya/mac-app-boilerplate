import Foundation
import SwiftUI

/// A reply's Markdown as native text. Only links with an allowed scheme can be clicked, because a model wrote them.
public struct ChatMarkdownView: View, Equatable {
    private let text: String
    private let linkSchemes: Set<String>

    public init(text: String, linkSchemes: Set<String>) { self.text = text; self.linkSchemes = linkSchemes }

    public nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.text == rhs.text && lhs.linkSchemes == rhs.linkSchemes }

    public static func inline(_ text: String, linkSchemes: Set<String>) -> AttributedString {
        var string = (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
        for run in string.runs {
            if let url = run.link, !linkSchemes.contains(url.scheme?.lowercased() ?? "") { string[run.range].link = nil }
            if run.inlinePresentationIntent?.contains(.code) == true { string[run.range].font = .callout.monospaced() }
        }
        return string
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            let blocks = ChatMarkdownBlock.cachedParse(text)
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                view(block)
                    .padding(.top, index == 0 ? 0 : block.spaceAbove)
            }
        }
        .lineSpacing(3)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func view(_ block: ChatMarkdownBlock) -> some View {
        switch block {
        case .heading(let level, let text):
            Text(inline(text)).font(level <= 2 ? .headline : .subheadline.bold())
        case .paragraph(let text):
            Text(inline(text)).fixedSize(horizontal: false, vertical: true)
        case .list(let items):
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(item.marker).foregroundStyle(.secondary).monospacedDigit()
                            .frame(minWidth: 12, alignment: .trailing)
                        Text(inline(item.text)).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.leading, CGFloat(item.depth) * 16)
                }
            }
        case .code(let text):
            ScrollView(.horizontal, showsIndicators: false) {
                Text(text).font(.callout.monospaced()).fixedSize()
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        case .quote(let text):
            Text(inline(text))
                .foregroundStyle(.secondary)
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Rectangle().fill(.quaternary).frame(width: 3) }
        case .table(let header, let rows):
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                    GridRow {
                        ForEach(Array(header.enumerated()), id: \.offset) { _, title in
                            cell(title).foregroundStyle(.secondary)
                        }
                    }
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                        GridRow {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, value in cell(value) }
                        }
                    }
                }
                .font(.callout.monospacedDigit())
            }
        case .rule:
            Divider().padding(.vertical, 4)
        }
    }

    private func cell(_ text: String) -> some View {
        Text(inline(text))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .overlay(alignment: .bottom) { Divider() }
    }

    private func inline(_ text: String) -> AttributedString {
        Self.inline(text, linkSchemes: linkSchemes)
    }
}
