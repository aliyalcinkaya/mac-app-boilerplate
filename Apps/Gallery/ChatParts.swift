import ShellChatUI
import ShellCore
import ShellUI
import SwiftUI

struct ChatParts: View {
    var body: some View {
        ChatPaneEntry()
        ApprovalEntry()
        ChatPiecesEntry()
    }
}

private struct ChatPaneEntry: View {
    enum Talk: String, CaseIterable { case revenue, empty, contacts, noAgent = "no-agent", noKey = "no-key"
        var title: LocalizedStringKey {
            switch self { case .revenue: "Answer"; case .empty: "Empty"; case .contacts: "Error"; case .noAgent: "Agent not here"; case .noKey: "Agent without a key" }
        }
    }
    @State private var talk = Talk.revenue
    @State private var stage = WindowModel(threadID: Talk.revenue.rawValue)

    var body: some View {
        Entry(.chatPane, "The same chat as the right pane and the Chat page. Send anything for a made-up answer that streams in. Ask it to rename a project to try an approval.") {
            Picker("State", selection: $talk) { ForEach(Talk.allCases, id: \.self) { Text($0.title) } }
                .onChange(of: talk) { stage.threadID = talk == .empty ? UUID().uuidString : talk.rawValue }
        } live: {
            Stage(stage, height: 480) { ChatPane() }.frame(maxWidth: 460)
        }
    }
}

private struct ApprovalEntry: View {
    @Environment(AppModel.self) private var app
    @State private var state = Approval.State.pending
    @State private var approval: Approval?

    var body: some View {
        Entry(.approval, "Shown in the chat before a tool changes anything. Approve and Reject work here.") {
            Picker("State", selection: Binding(get: { state }, set: { make($0) })) {
                ForEach([Approval.State.pending, .approved, .rejected, .expired], id: \.self) { Text(verbatim: $0.rawValue.capitalized) }
            }
            .pickerStyle(.segmented)
        } live: {
            Group { if let approval { ApprovalCard(approval: approval) } }.frame(maxWidth: 420)
        }
        // The last card is used again, so coming back does not add another request.
        .onAppear { if let last = saved.first(where: { $0.threadID == "gallery" }) { show(last) } else { make(.pending) } }
        .onChange(of: app.pendingApprovals) { if let now = saved.first(where: { $0.id == approval?.id }) { show(now) } }
    }

    private func make(_ next: Approval.State) {
        if let approval, approval.state == .pending { try? Demo.store.withdraw(approvalID: approval.id) }
        var new = Approval(tool: "rename_project", summary: "Rename project Website to Website 2", arguments: ["id": "project-1", "title": "Website 2"],
                           requestedBy: "Sample agent", threadID: "gallery")
        new.state = next
        if next != .pending { new.decidedAt = .now }
        try? Demo.store.save(new)
        show(new)
    }

    private func show(_ now: Approval) { approval = now; state = now.state }

    private var saved: [Approval] { (try? Demo.store.approvals(state: nil)) ?? [] }
}

private struct ChatPiecesEntry: View {
    @State private var running = false
    @State private var text = "Compare this month with last month"

    var body: some View {
        Entry(.chatPieces, "What the pane is made of, for a chat of your own. The send button here only switches between the two looks.") {
            Toggle("Running", isOn: $running)
        } live: {
            VStack(spacing: 14) {
                ChatPaneHeader(title: "Revenue last month") { EmptyView() }
                ChatUserBubble(text: "How was revenue last month?")
                ChatMarkdownView(text: "Revenue was **$48,200**.\n\n1. Shop\n2. Services\n\n```\nselect sum(amount) from revenue\n```", linkSchemes: ["https"])
                ChatComposerContainer {
                    TextField("Message", text: $text, axis: .vertical).textFieldStyle(.plain)
                } controls: {
                    Button { running.toggle() } label: { ChatComposerActionGlyph(running: running, enabled: !text.isEmpty) }
                        .buttonStyle(.plain).disabled(text.isEmpty).accessibilityLabel(running ? "Stop" : "Send")
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .frame(maxWidth: 460)
        }
    }
}
