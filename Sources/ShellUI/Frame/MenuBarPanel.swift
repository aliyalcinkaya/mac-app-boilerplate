import AppKit
import ShellCore
import SwiftUI

/// One line of the app's own in the menu bar panel, such as when it last synced. With a `route`, a click opens that page.
public struct MenuBarRow: Identifiable {
    public var id: String
    public var title: String
    public var detail: String
    public var symbol: String
    public var route: Route?
    public init(_ id: String, title: String, detail: String = "", symbol: String, route: Route? = nil) {
        self.id = id; self.title = title; self.detail = detail; self.symbol = symbol; self.route = route
    }
}

/// What a click on the menu bar icon shows when the app has rows for it: work, waiting changes, the app's rows and what the menu has.
struct MenuBarPanel: View {
    @Environment(AppModel.self) private var model
    let open: (Route?) -> Void
    let run: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(model.jobs.running) { job in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: job.title).lineLimit(1)
                        ProgressView(value: job.progress).progressViewStyle(.linear).controlSize(.small)
                        if let detail = job.detail { Text(verbatim: detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                    Button("Stop \(job.title)", systemImage: "stop.circle") { model.jobs.cancel(job.id) }.labelStyle(.iconOnly).buttonStyle(.borderless).help("Stop")
                }
                .accessibilityElement(children: .contain)
            }
            ForEach(model.pendingApprovals.prefix(3)) { approval in
                HStack(spacing: 8) {
                    Image(systemName: "hand.raised").foregroundStyle(.orange).frame(width: 18).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: approval.summary).lineLimit(2)
                        Text("\(approval.requestedBy) asks for your approval").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    // The answer is given beside the exact request, never here.
                    Button("Review") {
                        // One from an outside AI tool belongs to no chat.
                        // So does one in an app that has no Chat page.
                        if let thread = approval.threadID, model.canOpen(Route(ShellPageID.chat, item: thread)) { open(Route(ShellPageID.chat, item: thread)) } else { run(ShellCommandID.approvals) }
                    }
                    .controlSize(.small)
                }
                .accessibilityElement(children: .contain)
            }
            if model.pendingApprovals.count > 3 { Text("And \(model.pendingApprovals.count - 3) more").font(.caption).foregroundStyle(.secondary) }
            if !model.jobs.running.isEmpty || !model.pendingApprovals.isEmpty { Divider() }
            ForEach(model.configuration.menuBarRows(model)) { row in
                if let route = row.route { Button { open(route) } label: { line(row) }.buttonStyle(.plain) } else { line(row) }
            }
            Divider()
            HStack {
                Button("Open \(model.identity.name)") { open(nil) }
                Spacer(minLength: 8)
                if let capture = model.commands.first(where: { $0.id == ShellCommandID.capture }), model.canRun(capture, in: nil) {
                    Button { run(capture.id) } label: { Text(capture.title) }
                }
            }
        }
        .padding(14)
        .frame(width: 300)
    }

    private func line(_ row: MenuBarRow) -> some View {
        HStack(spacing: 8) {
            Image(systemName: row.symbol).foregroundStyle(.secondary).frame(width: 18).accessibilityHidden(true)
            Text(verbatim: row.title).lineLimit(1)
            Spacer(minLength: 8)
            Text(verbatim: row.detail).foregroundStyle(.secondary).lineLimit(1)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}
