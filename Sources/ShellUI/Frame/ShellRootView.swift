import AppKit
import ShellCore
import ShellSidebar
import SwiftUI

/// One window: the toolbar, the sidebar, and the page with the chat beside it.
struct ShellRootView: View {
    @Bindable var frame: WindowFrame
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window
    @State private var windowWidth = WindowFrame.standard.width
    @State private var draggedChat: Double?

    var body: some View {
        SidebarLayout(
            frame.sidebar,
            width: $frame.sidebarWidth,
            widths: frame.sidebarWidths,
            transparency: { [settings = app.settings] in settings.sidebarTransparency },
            settingsSelected: window.route.page == ShellPageID.settings,
            settings: { open(ShellPageID.settings) }
        ) {
            SidebarPages(compact: frame.sidebar.compact, open: open)
        } status: {
            WaitingApprovals(compact: frame.sidebar.compact)
            FailedJobs(compact: frame.sidebar.compact)
            RunningJobs(compact: frame.sidebar.compact)
        } detail: {
            HStack(spacing: 0) {
                page
                if showsChat {
                    Divider()
                    ChatPane()
                        .frame(width: WindowFrame.chatWidth(wanted: draggedChat ?? frame.chatWidth, window: windowWidth, sidebar: sidebarWidth))
                        .frame(maxHeight: .infinity, alignment: .top)
                        .overlay(alignment: .leading) {
                            ResizeHandle("Chat width", width: $frame.chatWidth, dragged: $draggedChat, in: WindowFrame.chatWidths,
                                         standard: WindowFrame.standardChatWidth, pane: .trailing)
                        }
                }
            }
        }
        .overlay { if window.paletteOpen { CommandPalette() } }
        .shellSheets()
        .shellToasts()
        .toolbar { toolbar }
        // The sidebar's surface goes on behind it.
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .tint(app.accentColor)
        .environment(\.openURL, OpenURLAction { url in
            // The app's own links stay in this copy of the app.
            ShellAppDelegate.current?.open(url) == true ? .handled : .systemAction
        })
        .onGeometryChange(for: Double.self) { $0.size.width } action: { windowWidth = $0; checkRoom() }
        .onChange(of: showsChat) { checkRoom() }
        .onChange(of: sidebarWidth, initial: true) { (window.window as? ShellTabWindow)?.tabsStart = SidebarStyle.tabsStart(sidebarWidth: sidebarWidth) }
        .onChange(of: frame.chatWidth) { checkRoom() }
    }

    private var showsChat: Bool { app.hasChat && app.settings.chatVisible && window.route.page != ShellPageID.chat }
    private var sidebarWidth: Double { frame.sidebar.compact ? SidebarStyle.narrow : frame.sidebarWidth }

    private func checkRoom() { frame.makeRoom(window: windowWidth, chat: showsChat ? frame.chatWidth : 0) }

    /// Command-click opens a tab, as in a browser.
    private func open(_ page: String) {
        let click = NSApp.currentEvent.flatMap { [.leftMouseDown, .leftMouseUp].contains($0.type) ? $0.modifierFlags : nil } ?? []
        if click.contains(.command) { app.openRoute?(Route(page), true) } else { window.go(Route(page)) }
    }

    @ViewBuilder private var page: some View {
        VStack(spacing: 0) {
            OfflineBanner()
            if window.route.page == app.homePage { UpdateBanner().padding([.top, .horizontal], 16) }
            Group {
                if let page = app.page(window.route.page) {
                    page.content(window.route)
                } else if window.route.page == ShellPageID.settings {
                    SettingsPage()
                } else {
                    ContentUnavailableView("This page is not here", systemImage: "questionmark.folder",
                                           description: Text("The link may be from another version of \(app.identity.name)."))
                }
            }
            // A different page starts fresh; another item on the same page keeps its place.
            .id(window.route.page)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            HStack(spacing: 0) {
                SidebarToggle(compact: frame.sidebar.compact) { frame.sidebar.toggle() }
                Button { window.back() } label: { arrow("Back", "chevron.left") }
                    .disabled(window.backStack.isEmpty)
                    .help(app.help("Back", ShellCommandID.back))
                Button { window.forward() } label: { arrow("Forward", "chevron.right") }
                    .disabled(window.forwardStack.isEmpty)
                    .help(app.help("Forward", ShellCommandID.forward))
                // Lines the title up with the page.
                Color.clear.frame(width: SidebarStyle.contentTitleOffset(sidebarWidth: sidebarWidth), height: 1).accessibilityHidden(true)
            }
            .buttonStyle(.plain)
            // The toolbar keeps an item's first width, so a new width needs a new item.
            .id(sidebarWidth)
        }
        // Plain icons, no round glass button behind them.
        .sharedBackgroundVisibility(.hidden)
    }

    private func arrow(_ title: LocalizedStringKey, _ symbol: String) -> some View {
        Label(title, systemImage: symbol).labelStyle(.iconOnly).foregroundStyle(.secondary)
            .frame(width: 28, height: 26).contentShape(Rectangle())
    }
}

private extension AppModel {
    /// What a button does, and its shortcut.
    func help(_ text: LocalizedStringResource, _ id: String) -> String {
        [String(localized: text), activeShortcuts[id].map { "(\($0.display))" }].compactMap(\.self).joined(separator: " ")
    }
}

/// Search and Chat, at the end of the toolbar's row, after the tabs.
struct WindowButtons: View {
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window

    var body: some View {
        HStack(spacing: 7) {
            Button("Search", systemImage: "magnifyingglass") { window.paletteOpen.toggle() }
                .help(app.help("Search pages, commands and records", ShellCommandID.palette))
                .frame(width: 29, height: 24)
            if app.hasChat, window.route.page != ShellPageID.chat {
                let shown = app.settings.chatVisible
                Toggle("Chat", systemImage: "sparkle", isOn: Bindable(app.settings).chatVisible)
                    .toggleStyle(.button)
                    .foregroundStyle(shown ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                    .help(app.help(shown ? "Hide chat" : "Show chat", ShellCommandID.chat))
                    .frame(width: 24, height: 20)
                    .background(shown ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear), in: Capsule())
                    .frame(width: 29, height: 24)
            }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.primary)
        .padding(.horizontal, 7)
        // As wide on the Chat page, where only Search is left, so that the tabs do not move.
        .frame(width: 79, height: SidebarStyle.height, alignment: .trailing)
        .tint(app.accentColor)
    }
}

private struct SidebarPages: View {
    let compact: Bool
    let open: (String) -> Void
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window

    private var pages: [ShellPage] { app.configuration.pages.filter(\.inSidebar) }

    var body: some View {
        List(selection: Binding(get: { window.route.page as String? }, set: { picked in
            if let picked { open(picked) }
            // Command-click on the selected row clears the selection; it means that row.
            else if NSEvent.modifierFlags.contains(.command) { app.openRoute?(Route(window.route.page), true) }
        })) {
            ForEach(pages) { page in
                SidebarRow(String(localized: page.title), symbol: page.symbol, count: page.count(app).flatMap { $0 > 0 ? $0 : nil }, compact: compact)
                    .tag(page.id)
                    .contextMenu { Button("Open in New Tab") { app.openRoute?(Route(page.id), true) } }
            }
        }
        // The arrow keys also reach Settings, which sits outside the list.
        .onKeyPress(.downArrow) {
            guard window.route.page == pages.last?.id else { return .ignored }
            window.go(Route(ShellPageID.settings))
            return .handled
        }
        .onKeyPress(.upArrow) {
            guard window.route.page == ShellPageID.settings, let last = pages.last else { return .ignored }
            window.go(Route(last.id))
            return .handled
        }
    }
}

/// Only there while a change waits for approval, so that nobody misses one with notifications off.
private struct WaitingApprovals: View {
    let compact: Bool
    @Environment(AppModel.self) private var app
    @Environment(WindowModel.self) private var window

    var body: some View {
        let count = app.pendingApprovals.count
        if count > 0 {
            Button { app.showApprovals(in: window) } label: {
                SidebarButtonLabel(String(localized: "Waiting for you"), selected: false, count: count, compact: compact) {
                    if compact {
                        HStack(spacing: 2) { Image(systemName: "hand.raised"); Text(count.formatted()).font(.callout.monospacedDigit()) }
                    } else { Image(systemName: "hand.raised") }
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 10)
            .accessibilityLabel(Text(verbatim: MenuBarIcon.waiting(count)))
            .accessibilityHint("Shows what asked for approval")
        }
    }
}

/// What failed stays above Settings until it is dismissed.
private struct FailedJobs: View {
    let compact: Bool
    @Environment(AppModel.self) private var app
    private static let most = 3

    var body: some View {
        ForEach(app.failedJobs.prefix(Self.most)) { job in
            if compact {
                Menu { actions(job) } label: {
                    SidebarRow(String(localized: "\(job.title) failed"), symbol: "exclamationmark.triangle", compact: true)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .padding(.horizontal, 10)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Label { Text("\(job.title) failed").lineLimit(2) } icon: { Image(systemName: "exclamationmark.triangle").foregroundStyle(.red) }
                    if let detail = job.detail, !detail.isEmpty { Text(verbatim: detail).foregroundStyle(.secondary).lineLimit(3) }
                    HStack(spacing: 12) { actions(job) }.buttonStyle(.link)
                }
                .help(Text(verbatim: job.detail ?? job.title))
                .accessibilityElement(children: .contain)
                .font(.callout)
                .padding(.horizontal, 18)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder private func actions(_ job: Job) -> some View {
        if let route = job.route, app.canOpen(route) { Button("Show") { app.openRoute?(route, false) }.accessibilityLabel("Show \(job.title)") }
        Button("Dismiss") { app.dismissFailure(job.id) }.accessibilityLabel("Dismiss \(job.title)")
    }
}

/// Long work, above Settings. It goes on when the window closes.
private struct RunningJobs: View {
    let compact: Bool
    @Environment(AppModel.self) private var app
    private static let most = 3

    var body: some View {
        let running = app.jobs.running
        if compact, let first = running.first {
            SidebarRow(running.count == 1 ? first.title : String(localized: "\(running.count) jobs running"), compact: true) {
                ProgressView(value: running.count == 1 ? first.progress : nil).progressViewStyle(.circular).controlSize(.small)
            }
            .padding(.horizontal, 10)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(running.prefix(Self.most)) { job in
                    HStack(alignment: .top, spacing: 6) {
                        ProgressView(value: job.progress) { Text(verbatim: job.title).lineLimit(1) }
                            .progressViewStyle(.linear)
                            .controlSize(.small)
                            .help(Text(verbatim: job.detail ?? job.title))
                        Button("Cancel \(job.title)", systemImage: "xmark.circle.fill") { app.jobs.cancel(job.id) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .help("Cancel")
                    }
                }
                if running.count > Self.most { Text("\(running.count - Self.most) more").foregroundStyle(.secondary) }
            }
            .font(.callout)
            .padding(.horizontal, 18)
            .padding(.vertical, running.isEmpty ? 0 : 6)
        }
    }
}
