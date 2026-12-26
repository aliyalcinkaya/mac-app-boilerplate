import AppKit
import SwiftUI

/// Describes the hovered item in a collapsed (`56 pt`) sidebar so the host can
/// float a crisp label pill beside the icon instead of waiting for a system tooltip.
public struct SidebarHoverTarget: Equatable, Sendable {
    public let title: String
    public let midY: CGFloat

    public nonisolated init(title: String, midY: CGFloat) {
        self.title = title
        self.midY = midY
    }

    public nonisolated static func hoverTitle(_ title: String, count: Int?) -> String {
        count.map { "\(title) (\($0))" } ?? title
    }
}

private struct SidebarHoverReporterKey: EnvironmentKey {
    static let defaultValue: (@MainActor (Bool, SidebarHoverTarget) -> Void)? = nil
}

private extension EnvironmentValues {
    var sidebarHoverReporter: (@MainActor (Bool, SidebarHoverTarget) -> Void)? {
        get { self[SidebarHoverReporterKey.self] }
        set { self[SidebarHoverReporterKey.self] = newValue }
    }
}

private enum SidebarCoordinateSpace {
    nonisolated static let layout = "ShellSidebarLayout"
}

/// The application supplies its own route, selection binding and actions.
public struct SidebarLabel<Icon: View>: View {
    private let title: String
    private let icon: Icon
    private let count: Int?

    public init(_ title: String, count: Int? = nil, @ViewBuilder icon: () -> Icon) {
        self.title = title
        self.icon = icon()
        self.count = count
    }

    public var body: some View {
        HStack(spacing: 8) {
            icon
                .foregroundStyle(Color.secondary)
                .frame(width: 20)
            Text(title)
                .font(.body)
                .lineLimit(1)
            if let count {
                Spacer(minLength: 4)
                Text(count.formatted())
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
    }
}

public extension SidebarLabel where Icon == Image {
    init(_ title: String, symbol: String, count: Int? = nil) {
        self.init(title, count: count) {
            Image(systemName: symbol)
        }
    }
}

/// Keep native List focus and selection in apps that use it. Button-based
/// workspaces can supply their own scrolling content.
public struct SidebarColumn<Pages: View, Footer: View>: View {
    private let pages: Pages
    private let footer: Footer

    public init(@ViewBuilder pages: () -> Pages, @ViewBuilder footer: () -> Footer) {
        self.pages = pages()
        self.footer = footer()
    }

    public var body: some View {
        VStack(spacing: 0) {
            pages.frame(maxHeight: .infinity, alignment: .top)
            footer
        }
    }
}

/// What a row in the sidebar looks like: icon, title and selection.
public struct SidebarButtonLabel<Icon: View>: View {
    private let title: String
    private let icon: Icon
    private let selected: Bool
    private let compact: Bool
    private let count: Int
    @State private var hovering = false
    @Environment(\.appearsActive) private var isActive

    public init(
        _ title: String,
        selected: Bool,
        count: Int,
        compact: Bool = false,
        @ViewBuilder icon: () -> Icon
    ) {
        self.compact = compact
        self.title = title
        self.icon = icon()
        self.selected = selected
        self.count = count
    }

    public var body: some View {
        SidebarRow(title, count: count > 0 ? count : nil, compact: compact) { icon }
            // As the rows of the list above it do, in a window that is not in front.
            .foregroundStyle(isActive ? .primary : .secondary)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .padding(.horizontal, compact ? 0 : 6)
            .background(
                Color.primary.opacity(selected ? 0.095 : hovering ? 0.045 : 0),
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

public extension SidebarButtonLabel where Icon == Image {
    init(_ title: String, symbol: String, selected: Bool, count: Int, compact: Bool = false) {
        self.init(title, selected: selected, count: count, compact: compact) {
            Image(systemName: symbol)
        }
    }
}

/// One per window. Icons only when the person chose it, or when the window is too narrow for labels.
@Observable public final class SidebarState {
    /// Currently hovered item in collapsed (`56 pt`) mode, displayed as a floating pill.
    public var hovered: SidebarHoverTarget?
    /// The person's own choice. A narrow window never changes it.
    @ObservationIgnored private let saved: () -> Bool
    @ObservationIgnored private let save: (Bool) -> Void
    private var narrow = false
    private var openWhileNarrow = false

    // Closures, because reading through a Binding hides the setting from observation.
    public init(saved: @escaping () -> Bool, save: @escaping (Bool) -> Void) { self.saved = saved; self.save = save }

    public var compact: Bool { narrow ? !openWhileNarrow : saved() }

    /// In a narrow window this only opens the labels for now.
    public func toggle() {
        setCompact(!compact)
    }

    /// As `toggle`, but does nothing when it already is so.
    public func setCompact(_ isCompact: Bool) {
        guard isCompact != compact else { return }
        if narrow { openWhileNarrow = !isCompact } else { save(isCompact) }
    }

    public func setNarrow(_ isNarrow: Bool) {
        guard isNarrow != narrow else { return }
        narrow = isNarrow
        openWhileNarrow = false
    }

    public func setHover(_ target: SidebarHoverTarget) {
        guard compact else { return }
        hovered = target
    }

    /// Clears the hover pill only if the exiting row is still the active target,
    /// preventing flicker when sliding directly between adjacent collapsed icons.
    public func clearHover(title: String) {
        if hovered?.title == title {
            hovered = nil
        }
    }
}

/// Where the sidebar's edge ends up: icons only, or labels at a width.
public nonisolated enum SidebarEdge: Equatable, Sendable {
    case icons, open(Double)

    /// The pointer has dragged the edge to `position`. It closes below `closes` and opens above `opens`; the gap between them keeps it from
    /// flickering at one spot. Just inside the smallest width the edge holds still, and near `standard` it snaps.
    public static func dragged(to position: Double, compact: Bool, in widths: ClosedRange<Double>, standard: Double) -> SidebarEdge {
        if position < (compact ? opens : closes) { return .icons }
        return .open(ResizeHandle.clamp(abs(position - standard) <= snap ? standard : position, to: widths))
    }

    /// One step with the keyboard, VoiceOver or a command. Narrower than the smallest width closes it; wider opens it as wide as it was.
    public static func moved(by amount: Double, from width: Double, compact: Bool, in widths: ClosedRange<Double>) -> SidebarEdge {
        if compact { return amount > 0 ? .open(width) : .icons }
        return amount < 0 && width <= widths.lowerBound ? .icons : .open(ResizeHandle.clamp(width + amount, to: widths))
    }

    private static let closes = 100.0, opens = 116.0, snap = 6.0
}

/// Sizes and colors the sidebar and the window header share.
public enum SidebarStyle {
    /// Compact header height.
    public static let height: CGFloat = 40
    /// Expanded labelled sidebar width.
    public static let expanded: CGFloat = 190
    /// Collapsed icons-only sidebar width.
    public static let narrow: CGFloat = 56
    /// Leading clearance for the three macOS traffic-light window controls.
    public static let trafficLightInset: CGFloat = 82

    /// How much of the sidebar's transparency the page has, so that both move with the slider and text on the page stays easy to read.
    public nonisolated static let pageShare = 0.3

    /// Space between the header's buttons and the page title: lines the title up with the page, or 0 when the buttons already reach past its edge.
    public nonisolated static func contentTitleOffset(sidebarWidth: CGFloat) -> CGFloat {
        max(0, sidebarWidth - 160)
    }

    /// Where the tabs start in the header: a little inside the page, or after the buttons when they reach past its edge.
    public nonisolated static func tabsStart(sidebarWidth: CGFloat) -> CGFloat { max(178, sidebarWidth + 14) }

    /// How solid the page is, from the slider's value.
    public nonisolated static func pageOpacity(transparency: Double) -> Double { 1 - pageShare * min(1, max(0, transparency)) }

    @MainActor public static func configure(_ window: NSWindow) {
        window.toolbarStyle = .unifiedCompact
        window.titlebarSeparatorStyle = .none
        window.titlebarAppearsTransparent = true
    }

    /// Behind the sidebar and the top bar when the person wants no see-through surfaces.
    static let solid = Color(nsColor: NSColor(name: nil) { appearance in
        NSColor(white: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? 0.155 : 0.965, alpha: 1)
    })
}

/// What the sidebar and the top bar lie on: a system material, which lets what is behind the window shine through, also while another
/// window is in front. Solid for people who reduce transparency or increase contrast.
struct SidebarBackdrop: View {
    /// From 0, solid, to 1, the material alone. Read here, so moving the slider draws nothing else again.
    let transparency: () -> Double
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let clear = reduceTransparency || contrast == .increased ? 0 : transparency()
        ZStack {
            if clear > 0 { Material() }
            if clear < 1 { SidebarStyle.solid.opacity(1 - clear) }
        }
    }

    /// Lies on the backdrop, under the page.
    struct Page: View {
        let transparency: () -> Double
        @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
        @Environment(\.colorSchemeContrast) private var contrast

        var body: some View {
            Color(nsColor: .windowBackgroundColor)
                .opacity(SidebarStyle.pageOpacity(transparency: reduceTransparency || contrast == .increased ? 0 : transparency()))
        }
    }

    struct Material: NSViewRepresentable {
        @Environment(\.colorScheme) private var colorScheme

        /// The clearest of the system's materials on which the names of the pages keep a contrast of 4.5 to 1 over any color. In light mode
        /// `.sidebar` lets through less than a third of what `.popover` does; `.hudWindow` and `.fullScreenUI` let through more, but names are
        /// hard to read on them over black. Dark mode has more to show with `.sidebar` already.
        static func kind(_ scheme: ColorScheme) -> NSVisualEffectView.Material { scheme == .dark ? .sidebar : .popover }

        func makeNSView(context: Context) -> NSVisualEffectView {
            let view = NSVisualEffectView()
            view.blendingMode = .behindWindow
            view.state = .active
            return view
        }
        func updateNSView(_ view: NSVisualEffectView, context: Context) { view.material = Self.kind(colorScheme) }
    }
}

/// The button that collapses the sidebar to icons.
public struct SidebarToggle: View {
    let compact: Bool
    let action: () -> Void

    public init(compact: Bool, action: @escaping () -> Void) {
        self.compact = compact
        self.action = action
    }

    public var body: some View {
        let title = compact ? String(localized: "Expand Sidebar") : String(localized: "Collapse Sidebar")
        Button(action: action) {
            Image(systemName: "sidebar.left")
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(title)
    }
}

private struct CompactHoverAnchor: ViewModifier {
    let label: String
    let compact: Bool
    @Environment(\.sidebarHoverReporter) private var reportHover
    @State private var isHovered = false
    @State private var midY: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.frame(in: .named(SidebarCoordinateSpace.layout)).midY
            } action: { newMidY in
                midY = newMidY
                if compact && isHovered {
                    reportHover?(true, SidebarHoverTarget(title: label, midY: newMidY))
                }
            }
            .onHover { inside in
                isHovered = inside
                guard compact else { return }
                reportHover?(inside, SidebarHoverTarget(title: label, midY: midY))
            }
            // A title that changes under the pointer, such as a count, would otherwise leave the old pill behind.
            .onChange(of: label) { old, new in
                guard compact && isHovered else { return }
                reportHover?(false, SidebarHoverTarget(title: old, midY: midY))
                reportHover?(true, SidebarHoverTarget(title: new, midY: midY))
            }
            .onDisappear { if isHovered { reportHover?(false, SidebarHoverTarget(title: label, midY: midY)) } }
    }
}

private struct SidebarCompactHoverHost: ViewModifier {
    let state: SidebarState

    func body(content: Content) -> some View {
        content
            .environment(\.sidebarHoverReporter) { inside, target in
                if inside {
                    state.setHover(target)
                } else {
                    state.clearHover(title: target.title)
                }
            }
            .coordinateSpace(name: SidebarCoordinateSpace.layout)
            .overlay(alignment: .topLeading) {
                if state.compact, let hovered = state.hovered {
                    Color.clear
                        .frame(width: 0, height: 0)
                        .overlay(alignment: .leading) {
                            Text(hovered.title)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(Color.primary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    .regularMaterial,
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(.primary.opacity(0.12), lineWidth: 0.5)
                                )
                                .shadow(color: .black.opacity(0.14), radius: 8, y: 2)
                                .fixedSize()
                        }
                        .position(x: SidebarStyle.narrow + 6, y: hovered.midY)
                        .allowsHitTesting(false)
                        .zIndex(50)
                }
            }
            .onChange(of: state.compact) { _, isCompact in
                if !isCompact { state.hovered = nil }
            }
    }
}

public extension View {
    /// Hosts the shared floating hover pill beside collapsed (`56 pt`) `SidebarRow`
    /// items. Attach to the container holding both the sidebar rail and detail pane.
    func sidebarCompactHoverHost(_ state: SidebarState) -> some View {
        modifier(SidebarCompactHoverHost(state: state))
    }
}

/// The sidebar beside the page, with a draggable edge.
public struct SidebarLayout<Pages: View, Status: View, Detail: View>: View {
    let state: SidebarState
    @Binding var width: Double
    let widths: ClosedRange<Double>
    let transparency: () -> Double
    let settingsSelected: Bool
    let settings: () -> Void
    let pages: Pages
    let status: Status
    let detail: Detail
    /// The width while the edge is being dragged; saved when the drag ends.
    @State private var dragged: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    /// `status` sits above the Settings row, such as running jobs. `transparency` is how much shows through the sidebar and the top bar, 0 to 1; the page gets `SidebarStyle.pageShare` of it.
    public init(
        _ state: SidebarState,
        width: Binding<Double>,
        widths: ClosedRange<Double>,
        transparency: @escaping () -> Double = { 1 },
        settingsSelected: Bool = false,
        settings: @escaping () -> Void,
        @ViewBuilder pages: () -> Pages,
        @ViewBuilder status: () -> Status,
        @ViewBuilder detail: () -> Detail
    ) {
        self.state = state
        _width = width
        self.widths = widths
        self.transparency = transparency
        self.settingsSelected = settingsSelected
        self.settings = settings
        self.pages = pages()
        self.status = status()
        self.detail = detail()
    }

    public var body: some View {
        HStack(spacing: 0) {
            SidebarColumn {
                pages
                    .listStyle(.sidebar)
                    .scrollContentBackground(.hidden)
                    .environment(\.defaultMinListRowHeight, 32)
            } footer: {
                status
                Button(action: settings) {
                    SidebarButtonLabel(
                        String(localized: "Settings"),
                        symbol: "gearshape",
                        selected: settingsSelected,
                        count: 0,
                        compact: state.compact
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Settings")
                .padding(.horizontal, 10)
                .padding(.top, 4)
                .padding(.bottom, 12)
            }
            .frame(width: state.compact ? SidebarStyle.narrow : dragged ?? width)
            // macOS dims the names behind another window, too much for what shines through there.
            .environment(\.appearsActive, true)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Sidebar")
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background { SidebarBackdrop.Page(transparency: transparency) }
                .clipShape(page)
                .overlay {
                    page.strokeBorder(contrast == .increased ? Color(nsColor: .separatorColor) : .primary.opacity(0.08),
                                      lineWidth: contrast == .increased ? 1 : 0.5)
                        .allowsHitTesting(false)
                }
                // Always the same view, so a drag goes on when it closes or opens the sidebar.
                .overlay(alignment: .leading) {
                    ResizeHandle("Sidebar width", width: $width, dragged: $dragged, in: widths, standard: SidebarStyle.expanded, pane: .leading,
                                 compact: Binding(get: { state.compact }, set: { state.setCompact($0) }))
                }
        }
        .sidebarCompactHoverHost(state)
        // One surface behind both, so there is no seam between the sidebar and the top bar.
        .background { SidebarBackdrop(transparency: transparency).ignoresSafeArea(edges: .top) }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: state.compact)
    }

    private var page: UnevenRoundedRectangle { UnevenRoundedRectangle(topLeadingRadius: 12) }
}

/// The edge of a side pane: drag it, double-click to reset, or use the arrow keys and VoiceOver. Lay it over the edge of the view beside the
/// pane; it reaches a little over both.
public struct ResizeHandle: View {
    private let label: LocalizedStringKey
    @Binding private var width: Double
    @Binding private var dragged: Double?
    private let widths: ClosedRange<Double>
    private let standard: Double
    private let pane: HorizontalEdge
    private let compact: Binding<Bool>?
    @State private var start: Double?
    @Environment(\.layoutDirection) private var layoutDirection
    private let step = 10.0, thickness = 10.0

    /// `pane` is the side of the handle the resized pane is on. `width` is written once, when a drag ends.
    /// With `compact`, dragging past the smallest width closes the pane to icons, and dragging back opens it.
    public init(_ label: LocalizedStringKey, width: Binding<Double>, dragged: Binding<Double?>, in widths: ClosedRange<Double>,
                standard: Double, pane: HorizontalEdge, compact: Binding<Bool>? = nil) {
        self.label = label
        _width = width
        _dragged = dragged
        self.widths = widths
        self.standard = standard
        self.pane = pane
        self.compact = compact
    }

    public nonisolated static func clamp(_ value: Double, to widths: ClosedRange<Double>) -> Double {
        min(widths.upperBound, max(widths.lowerBound, value.rounded()))
    }

    private var isCompact: Bool { compact?.wrappedValue == true }
    /// 1 when moving to the right makes the pane wider.
    private var direction: Double { (pane == .leading) == (layoutDirection == .leftToRight) ? 1 : -1 }

    private func nudge(_ amount: Double) {
        guard let compact else { width = Self.clamp(width + amount, to: widths); return }
        switch SidebarEdge.moved(by: amount, from: width, compact: isCompact, in: widths) {
        case .icons: compact.wrappedValue = true
        case .open(let new): compact.wrappedValue = false; if new != width { width = new }
        }
    }

    private func drag(by distance: Double) {
        let from = start ?? (isCompact ? SidebarStyle.narrow : width)
        start = from
        guard let compact else { dragged = Self.clamp(from + distance * direction, to: widths); return }
        switch SidebarEdge.dragged(to: from + distance * direction, compact: isCompact, in: widths, standard: standard) {
        case .icons: dragged = nil; compact.wrappedValue = true
        case .open(let new): dragged = new; compact.wrappedValue = false
        }
    }

    /// Which ways the edge can still go.
    private var directions: HorizontalDirection.Set {
        let wider: HorizontalDirection.Set = pane == .leading ? .trailing : .leading, narrower: HorizontalDirection.Set = pane == .leading ? .leading : .trailing
        let now = dragged ?? width
        if isCompact || (compact == nil && now <= widths.lowerBound) { return wider }
        return now >= widths.upperBound ? narrower : [.leading, .trailing]
    }

    public var body: some View {
        Color.clear
            .frame(width: thickness)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize(directions: directions))
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { drag(by: $0.translation.width) }
                    .onEnded { _ in
                        if let dragged { width = dragged }
                        dragged = nil
                        start = nil
                    }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded { width = standard; compact?.wrappedValue = false })
            .focusable(interactions: .activate)
            .onMoveCommand {
                switch $0 {
                case .left: nudge(-step * direction)
                case .right: nudge(step * direction)
                default: break
                }
            }
            .help("Drag to resize. Double-click to reset.")
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityValue(isCompact ? Text("Icons only") : Text("\(Int(dragged ?? width)) points"))
            .accessibilityAdjustableAction { nudge($0 == .increment ? step : -step) }
            // Half of it over the pane.
            .padding(.leading, -thickness / 2)
    }
}

/// One page in the sidebar. Collapsed, the title shows on hover.
public struct SidebarRow<Icon: View>: View {
    let title: String
    let icon: Icon
    let count: Int?
    let compact: Bool

    public init(_ title: String, count: Int? = nil, compact: Bool, @ViewBuilder icon: () -> Icon) {
        self.title = title
        self.icon = icon()
        self.count = count
        self.compact = compact
    }

    private var hoverTitle: String {
        SidebarHoverTarget.hoverTitle(title, count: count)
    }

    public var body: some View {
        Group {
            if compact {
                icon
                    .font(.system(size: 15))
                    .foregroundStyle(Color.secondary)
                    .frame(maxWidth: .infinity, minHeight: 28)
                    .contentShape(Rectangle())
                    .accessibilityLabel(hoverTitle)
                    .modifier(CompactHoverAnchor(label: hoverTitle, compact: true))
            } else {
                SidebarLabel(title, count: count) {
                    icon.font(.system(size: 15))
                }
                .help(hoverTitle)
            }
        }
    }
}

public extension SidebarRow where Icon == Image {
    init(_ title: String, symbol: String, count: Int? = nil, compact: Bool) {
        self.init(title, count: count, compact: compact) {
            Image(systemName: symbol)
        }
    }
}
