import ShellCore
import SwiftUI

/// One tool the agent used.
struct ChatStep: View {
    let message: ChatMessage
    let isRunning: Bool

    var body: some View {
        let title = ToolLine(message.text).title
        HStack(spacing: 6) {
            if isRunning { ProgressView().controlSize(.mini) }
            else { Image(systemName: message.failed ? "exclamationmark.triangle" : "checkmark").accessibilityHidden(true) }
            if message.failed { Text("\(title) did not work") } else { Text(verbatim: title) }
        }
        .font(.callout).foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }
}

/// Tools used one after another, folded into one line that opens.
struct ChatSteps: View {
    let steps: [ChatMessage]
    let running: Set<String>
    @State private var isOpen = false

    var body: some View {
        DisclosureGroup(isExpanded: $isOpen) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(steps) { ChatStep(message: $0, isRunning: running.contains($0.id)) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 6)
        } label: {
            HStack(spacing: 6) {
                if steps.contains(where: { running.contains($0.id) }) { ProgressView().controlSize(.mini) }
                else if steps.contains(where: \.failed) { Image(systemName: "exclamationmark.triangle").accessibilityHidden(true) }
                Text(verbatim: Self.summary(steps, running: running)).lineLimit(1).truncationMode(.tail)
            }
            .accessibilityElement(children: .combine)
        }
        .font(.callout).foregroundStyle(.secondary)
    }

    /// While one runs, its name. Afterwards how many there were and what they did, each name once.
    static func summary(_ steps: [ChatMessage], running: Set<String>) -> String {
        if let now = steps.last(where: { running.contains($0.id) }) { return ToolLine(now.text).title }
        var names: [String] = []
        for step in steps { let title = ToolLine(step.text).title; if !names.contains(title) { names.append(title) } }
        let failed = steps.count(where: \.failed), list = names.formatted(.list(type: .and, width: .narrow))
        return failed == 0 ? String(localized: "\(steps.count) steps: \(list)") : String(localized: "\(steps.count) steps, \(failed) did not work: \(list)")
    }
}
