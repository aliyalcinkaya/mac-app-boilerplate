import AppKit
import ShellCore
import SwiftUI

/// Summarizes a text and shows the result before anything is changed. Not there without a text assistant that works on this Mac.
public struct SummaryButton: View {
    @Environment(AppModel.self) private var model
    private let text: String
    private let insert: (NoteSummary) -> Void
    @State private var isReady = false
    @State private var isOpen = false

    /// `insert` puts a summary the person accepted into their text.
    public init(_ text: String, insert: @escaping (NoteSummary) -> Void) { self.text = text; self.insert = insert }

    public var body: some View {
        Group {
            if let assistant = model.textAssistant, isReady {
                Button { isOpen = true } label: { Label { Text("Summarize…") } icon: { Image(systemName: "text.line.3.summary").frame(width: 16, height: 16) } }
                    .help("Summarize…")
                    .disabled(text.allSatisfy(\.isWhitespace))
                    .sheet(isPresented: $isOpen) { SummarySheet(assistant: assistant, text: text, insert: insert) }
            } else {
                // Something must stay on screen, or `onAppActive` never runs.
                Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            }
        }
        .onAppActive { isReady = await model.services.textAssistant?.isAvailable() ?? false }
    }
}

struct SummarySheet: View {
    private enum Phase { case working, done(NoteSummary), failed(ShellError) }
    @Environment(\.dismiss) private var dismiss
    let assistant: any TextAssistant
    let text: String
    let insert: (NoteSummary) -> Void
    @State private var phase = Phase.working
    @State private var attempt = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Summary").font(.headline).accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    switch phase {
                    case .working:
                        HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading the text…").foregroundStyle(.secondary) }.accessibilityElement(children: .combine)
                    case .done(let summary):
                        Text(verbatim: summary.gist)
                        ForEach(Array(summary.points.enumerated()), id: \.offset) { _, point in
                            HStack(alignment: .firstTextBaseline, spacing: 8) { Text(verbatim: "•").accessibilityHidden(true); Text(verbatim: point) }
                        }
                    case .failed(let error):
                        Label { Text(verbatim: ShellError.text(error)) } icon: { Image(systemName: "exclamationmark.triangle").foregroundStyle(.red) }
                    }
                }
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 220)
            Text("Written by \(assistant.name). Check it before you rely on it.").font(.callout).foregroundStyle(.secondary)
            HStack {
                if case .done(let summary) = phase {
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(summary.markdown, forType: .string)
                    }
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                switch phase {
                case .working: Button("Insert") {}.disabled(true)
                case .done(let summary): Button("Insert") { insert(summary); dismiss() }.keyboardShortcut(.defaultAction)
                // The same text would be refused again.
                case .failed(let error) where error.kind == .invalid: EmptyView()
                case .failed: Button("Try Again") { attempt += 1 }.keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 440)
        // Closing the sheet cancels it.
        .task(id: attempt) {
            phase = .working
            do {
                phase = .done(try await assistant.summary(of: text))
                AccessibilityNotification.Announcement(String(localized: "The summary is ready.")).post()
            } catch { if !Task.isCancelled { phase = .failed(.wrap(error)) } }
        }
    }
}
