import ShellCore
import SwiftUI
import WebKit

/// Shows a bundled web page. Theme and accent follow the app, and a click on an outside link opens the browser.
public struct WebPanel: View {
    private let model: WebPanelModel
    private let accent: Color
    @Environment(\.self) private var environment

    public init(_ model: WebPanelModel, accent: Color = .accentColor) { self.model = model; self.accent = accent }

    public var body: some View {
        WebViewHost(model: model, theme: WebTheme(accent: accent, in: environment))
            .opacity(model.state == .ready ? 1 : 0)
            .accessibilityHidden(model.state != .ready)
            .overlay {
                switch model.state {
                case .ready: EmptyView()
                case .loading: ProgressView().controlSize(.small).accessibilityLabel("Loading")
                case .failed(let message):
                    ContentUnavailableView {
                        Label("This page could not open", systemImage: "exclamationmark.triangle")
                    } description: { Text(message) } actions: {
                        Button("Try Again") { model.reload() }
                    }
                }
            }
    }
}

struct WebTheme: Codable, Equatable {
    var dark: Bool
    /// `#rrggbb`.
    var accent: String
    var contrast: Bool
    var reduceMotion: Bool

    init(accent: Color, in environment: EnvironmentValues) {
        dark = environment.colorScheme == .dark
        contrast = environment.colorSchemeContrast == .increased
        reduceMotion = environment.accessibilityReduceMotion
        let color = accent.resolve(in: environment)
        self.accent = "#" + [color.red, color.green, color.blue].map { String(format: "%02x", Int((min(max($0, 0), 1) * 255).rounded())) }.joined()
    }
}

private struct WebViewHost: NSViewRepresentable {
    let model: WebPanelModel
    let theme: WebTheme
    /// In a view of its own, because the model's one web view may move to a new panel before SwiftUI has removed the old one.
    func makeNSView(context: Context) -> NSView {
        let place = NSView(), view = model.webView
        view.frame = place.bounds; view.autoresizingMask = [.width, .height]
        place.addSubview(view)
        return place
    }
    func updateNSView(_ view: NSView, context: Context) { model.apply(theme) }
}
