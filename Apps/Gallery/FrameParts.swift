import ShellCore
import ShellSidebar
import ShellUI
import SwiftUI

struct FrameParts: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window

    var body: some View {
        SidebarEntry()
        Entry(.palette, "Finds every page, command and record. Your pages and commands are in it as soon as you register them.") {
            Button("Open Palette") { window.paletteOpen = true }
        }
        Entry(.capture, "A small panel that takes a note from any app and hands the text to your code. Here it comes back in a message at the bottom. In this gallery the shortcut works only while the gallery is in front.") {
            Button("Open Quick Capture") { delegate.run(commandID: ShellCommandID.capture) }
        }
        Entry(.jobs, "Long work shows above Settings in the sidebar. One that fails stays there until you dismiss it. A real app also sends a macOS notification when it ends; the gallery does not.") {
            Button("Start a Job") { start(fails: false) }
            Button("Start One That Fails") { start(fails: true) }
        }
        Entry(.waiting, "While a change waits for approval, a row above Settings says so and opens every request. It is gone with the last answer.") {
            Button("Ask for Approval") { try? Demo.store.save(Approval(tool: "sync_connection", summary: "Sync Example CRM now", arguments: ["connection": "crm"], requestedBy: "Outside tool")) }
            Button("Show the Requests") { delegate.run(commandID: ShellCommandID.approvals) }.disabled(app.pendingApprovals.isEmpty)
        }
    }

    private func start(fails: Bool) {
        app.jobs.run(fails ? "Import that fails" : "Sample import") { progress in
            for step in 1...20 {
                try await Task.sleep(for: .milliseconds(300))
                if fails, step == 8 { throw ShellError(.failed, "The sample file ended early.") }
                progress(Double(step) / 20, "\(step * 50) of 1,000 rows")
            }
            return "1,000 made-up rows added."
        }
    }
}

private struct SidebarEntry: View {
    /// A class, because the sidebar reads the saved choice through closures.
    @Observable final class Choice { var compact = false }
    @Environment(AppModel.self) private var app
    @State private var choice: Choice
    @State private var sidebar: SidebarState
    @State private var width = ShellSettings.defaultSidebarWidth
    @State private var page: String? = "Home"
    private let pages: [(String, String, Int?)] = [("Home", "house", nil), ("Projects", "folder", 4), ("Reports", "chart.bar", nil)]

    init() {
        let choice = Choice()
        _choice = State(initialValue: choice)
        _sidebar = State(initialValue: SidebarState(saved: { choice.compact }, save: { choice.compact = $0 }))
    }

    var body: some View {
        Entry(.sidebar, "Labels or icons only. Drag its edge to resize it, or far to the left to close it to icons and back to open it. Double-click the edge to reset. Point at an icon to see its name.") {
            Picker("Size", selection: $choice.compact) { Text("Expanded").tag(false); Text("Compact").tag(true) }.pickerStyle(.segmented)
            Slider(value: $width, in: ShellSettings.sidebarWidths) { Text("Width") }.frame(width: 200).disabled(choice.compact)
        } live: {
            SidebarLayout(sidebar, width: $width, widths: ShellSettings.sidebarWidths, transparency: { app.settings.sidebarTransparency }, settingsSelected: page == nil, settings: { page = nil }) {
                List(selection: $page) {
                    ForEach(pages, id: \.0) { SidebarRow($0.0, symbol: $0.1, count: $0.2, compact: sidebar.compact).tag($0.0) }
                }
            } status: { EmptyView() } detail: {
                Text(verbatim: page ?? "Settings").font(.title2).foregroundStyle(.secondary)
            }
            .framed(height: 260)
        }
    }
}
