import ShellChatUI
import ShellCore
import SwiftUI

/// One change an agent asked for: what it will do, exactly how, who asked, and the two answers.
/// Return never approves, on purpose.
public struct ApprovalCard: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowModel.self) private var window
    private let approval: Approval
    @State private var showsRequest: Bool
    /// Starts with the exact request open when the summary may leave something out.
    public init(approval: Approval) { self.approval = approval; _showsRequest = State(initialValue: !approval.fitsBanner) }

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 20)) { _ in
            let state = approval.state == .pending && approval.isPastLifetime ? .expired : approval.state
            ChatDecisionCard(pending: state == .pending) {
                HStack {
                    Text(title(state)).font(.headline)
                    Spacer(minLength: 8)
                    Text(verbatim: approval.requestedBy).font(.callout).foregroundStyle(.secondary)
                        .accessibilityLabel(Text("Asked by \(approval.requestedBy)"))
                }
                Text(verbatim: approval.summary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                DisclosureGroup("Exact request", isExpanded: $showsRequest) {
                    ScrollView(.horizontal) {
                        Text(verbatim: approval.tool + " " + approval.arguments.prettyText)
                            .font(.callout.monospaced()).textSelection(.enabled).fixedSize()
                    }
                    .padding(.top, 4)
                }
                .font(.callout)
                if state == .pending {
                    HStack {
                        Button("Approve Once") { decide(true) }.buttonStyle(.borderedProminent)
                        Button("Reject") { decide(false) }
                        Spacer(minLength: 8)
                        Text("Expires \(approval.expiresAt.formatted(.relative(presentation: .numeric)))")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .accessibilityElement(children: .contain)
        }
    }

    private func title(_ state: Approval.State) -> LocalizedStringKey {
        switch state {
        case .pending: "Approval needed"
        case .approved: "Approved"
        case .used: "Approved and used"
        case .rejected: "Rejected"
        case .expired: approval.wasWithdrawn ? "Withdrawn" : "Expired"
        }
    }

    private func decide(_ approve: Bool) {
        if !model.decide(approval.id, approve: approve) {
            window.toast = Toast(String(localized: "This request can no longer be answered. It expired or was already decided."))
        } else if approve {
            window.toast = Toast(String(localized: "Approved once, for this exact request."))
        }
    }
}

/// Every change that waits for an answer, also those that outside AI tools asked for. It closes with the last answer.
struct ApprovalsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            SheetTitle("Waiting for you", detail: "AI tools asked for these changes. Nothing happens until you approve.", icon: false)
            ScrollView {
                VStack(spacing: 12) { ForEach(model.pendingApprovals) { ApprovalCard(approval: $0) } }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 420)
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .padding(24)
        .frame(width: 520)
        .onChange(of: model.pendingApprovals.isEmpty) { _, isEmpty in if isEmpty { dismiss() } }
    }
}
