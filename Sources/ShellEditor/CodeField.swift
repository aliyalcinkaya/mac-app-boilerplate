import AppKit
import SwiftUI

/// Several lines of code, such as a query. A `TextEditor` can't turn off smart quotes and dashes, and those break code.
public struct CodeField: NSViewRepresentable {
    @Binding private var text: String
    private let label: LocalizedStringResource
    private let onSelect: (Range<Int>) -> Void

    /// `onSelect` hears the selection in UTF-16 units; an empty one is the cursor.
    public init(_ label: LocalizedStringResource, text: Binding<String>, onSelect: @escaping (Range<Int>) -> Void = { _ in }) {
        self.label = label; _text = text; self.onSelect = onSelect
    }

    public final class Coordinator: NSObject, NSTextViewDelegate {
        fileprivate var text: Binding<String>
        fileprivate var onSelect: (Range<Int>) -> Void = { _ in }
        private let undo = UndoManager()
        fileprivate init(_ text: Binding<String>) { self.text = text }
        public func textDidChange(_ notification: Notification) { if let view = notification.object as? NSTextView { text.wrappedValue = view.string } }
        public func textViewDidChangeSelection(_ notification: Notification) { if let range = (notification.object as? NSTextView).flatMap({ Range($0.selectedRange()) }) { onSelect(range) } }
        public func undoManager(for view: NSTextView) -> UndoManager? { undo }
        fileprivate func forget() { undo.removeAllActions() }
    }

    public func makeCoordinator() -> Coordinator { Coordinator($text) }

    public func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isRichText = false; view.allowsUndo = true; view.usesFindBar = true
        view.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        view.isAutomaticQuoteSubstitutionEnabled = false; view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false; view.isAutomaticSpellingCorrectionEnabled = false
        view.writingToolsBehavior = .none
        view.isContinuousSpellCheckingEnabled = false; view.isGrammarCheckingEnabled = false
        view.textContainerInset = CGSize(width: 4, height: 8)
        view.drawsBackground = false; scroll.drawsBackground = false
        view.delegate = context.coordinator
        view.setAccessibilityLabel(String(localized: label))
        return scroll
    }

    public func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.text = $text
        context.coordinator.onSelect = onSelect
        guard let view = scroll.documentView as? NSTextView, view.string != text else { return }
        view.string = text
        context.coordinator.forget()
    }
}
