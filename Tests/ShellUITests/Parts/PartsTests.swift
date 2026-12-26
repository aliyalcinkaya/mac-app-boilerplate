import AppKit
import ShellCharts
import ShellCore
import ShellTesting
import SwiftUI
import Synchronization
import Testing
@testable import ShellUI

@MainActor private func partsApp(steps: [FirstStep] = [], offline: Bool = false) -> AppModel {
    frameApp(steps: steps) { $0.network = FakeNetwork(isOnline: !offline) }
}

@MainActor @Suite struct PartsTests {
    @Test func errorsOfferOneFixOnlyWhenItHelps() {
        #expect(ErrorState.fixTitle(.signInExpired).map { String(localized: $0) } == "Reconnect")
        #expect(ErrorState.fixTitle(.offline).map { String(localized: $0) } == "Retry")
        #expect(ErrorState.fixTitle(.invalid) == nil)
    }

    @Test func toastsWaitForPeopleWhoNeedLonger() {
        let plain = Toast("Copied"), undo = Toast("Deleted", actionTitle: "Undo") {}
        #expect(plain.lifetime(isHovered: false, voiceOver: true) == .seconds(4))
        #expect(undo.lifetime(isHovered: false, voiceOver: false) == .seconds(9))
        #expect(undo.lifetime(isHovered: false, voiceOver: true) == nil && plain.lifetime(isHovered: true, voiceOver: false) == nil)
        #expect(undo.announcement == "Deleted. Undo")
    }

    @Test func aToastClosesOnceAlsoWhenAnotherReplacesIt() {
        let window = WindowModel()
        var closed = 0
        window.toast = Toast("Gone", onClose: { closed += 1 })
        window.toast = Toast("Next")
        window.toast = nil
        #expect(closed == 1)
    }

    /// Lays the parts out in a window that is never shown. With `SHELL_SNAPSHOTS=<folder>` it also writes pictures there.
    private func render(_ name: String, _ size: CGSize, _ model: AppModel, _ window: WindowModel = WindowModel(), dark: Bool = false,
                        ready: () -> Bool = { true }, @ViewBuilder _ view: () -> some View) async throws {
        let host = NSHostingView(rootView: view().frame(width: size.width, height: size.height).background(.background).environment(model).environment(window))
        let panel = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false; panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua); panel.contentView = host
        host.layoutSubtreeIfNeeded()
        #expect(await eventually(ready))
        try await Task.sleep(for: .milliseconds(400))
        host.layoutSubtreeIfNeeded()
        let picture = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: picture)
        if let folder = ProcessInfo.processInfo.environment["SHELL_SNAPSHOTS"] {
            try picture.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: "parts-\(name).png"))
        }
    }

    @Test func home() async throws {
        let steps = [FirstStep("ai", title: "Connect an AI tool", detail: "Claude Code or Codex", isDone: { _ in true }, action: { _, _ in }),
                     FirstStep("project", title: "Create a project", detail: "Or choose File > New Project", isDone: { _ in false }, action: { _, _ in })]
        for dark in [false, true] {
            let model = partsApp(steps: steps, offline: true), window = WindowModel()
            window.toast = Toast("Example CRM disconnected", actionTitle: "Undo") {}
            let week = ChartSeries("Rows", ["W47": 12, "W48": 18, "W49": 15, "W50": 22, "W51": 19, "W52": 27])
            try await render(dark ? "home-dark" : "home", CGSize(width: 900, height: 760), model, window, dark: dark) {
                VStack(alignment: .leading, spacing: 14) {
                    OfflineBanner()
                    TipCard("palette", "**Tip.** Press ⌘K to search pages, commands and records.")
                    HStack { StatTile("Open projects", value: "3", detail: "1 waiting on you"); StatTile("Rows synced", value: "1.6M", detail: "+4% this week"); StatTile("Connections", value: "2 of 4") }
                    HStack(alignment: .top) { ChartCard(BarChart("Weekly total", series: [week])).frame(height: 240); FirstStepsList() }
                    ExportMenu("Reports", parts: [BarChart("Weekly total", series: [week]).part])
                    Spacer()
                }
                .padding().shellToasts()
            }
        }
        try await render("states", CGSize(width: 900, height: 760), partsApp()) {
            HStack {
                LoadingState()
                VStack {
                    ErrorState(ShellError(.signInExpired, "The sign-in for Example CRM has expired.", recovery: "Sign in again to go on.")) {}
                    ErrorState(ShellError(.offline, "You’re offline.")) {}
                    EmptyState("No projects yet", symbol: "folder", message: "Make one to start.", actionTitle: "New Project") {}
                }
            }
        }
    }

    @Test func theListLeavesRoomForTheItem() {
        #expect(ListDetailPage<SearchResult, EmptyView, EmptyView, EmptyView>.widths(in: 1000) == 160...420)
        #expect(ListDetailPage<SearchResult, EmptyView, EmptyView, EmptyView>.widths(in: 520) == 160...220)
        #expect(ListDetailPage<SearchResult, EmptyView, EmptyView, EmptyView>.widths(in: 300) == 160...160)
    }

    @Test func closedCardsStayClosed() {
        let model = partsApp()
        model.settings.dismissedTips.insert("palette")
        #expect(ShellSettings(store: model.services.store).dismissedTips == ["palette"])
    }
}
