import AppKit
import ShellCore
import WebKit

/// Plays a video of a web site in a small window that stays above the note, so the person can write while watching.
/// The editor page itself has no network. Nothing is asked from the site before the person presses Play, and nothing it stores is kept.
final class VideoWindow: NSObject {
    static let shared = VideoWindow()
    /// The players of the sites that the page knows, in `webVideo` of addresses.ts.
    nonisolated static let hosts: Set = ["www.youtube-nocookie.com", "player.vimeo.com", "www.loom.com"]
    private var window: NSPanel?
    // Tests stand in for this.
    var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }

    nonisolated static func mayPlay(_ url: URL) -> Bool {
        url.scheme == "https" && url.host().map(hosts.contains) == true && url.user() == nil && url.port == nil
    }

    func play(_ url: URL, name: String, near parent: NSWindow?) throws {
        guard Self.mayPlay(url) else { throw ShellError(.invalid, String(localized: "This video cannot be played here.")) }
        let panel = window ?? makeWindow(near: parent)
        window = panel
        panel.title = name
        // A new view for each video, so the last one stops and leaves nothing behind.
        let view = makeView()
        panel.contentView = view
        view.loadHTMLString(Self.page(url), baseURL: Self.home)
        panel.orderFront(nil)
    }

    /// The sites want to know which app shows their video. YouTube refuses to play without it, and names this form: https:// and the app's identifier.
    static var home: URL? { URL(string: "https://\((Bundle.main.bundleIdentifier ?? "app").lowercased())/") }

    static func page(_ url: URL) -> String {
        let address = url.absoluteString.replacing("&", with: "&amp;").replacing("\"", with: "&quot;").replacing("<", with: "&lt;")
        return """
            <!doctype html><meta charset="utf-8"><meta name="referrer" content="strict-origin-when-cross-origin">
            <style>html, body { margin: 0; height: 100%; background: #000; overflow: hidden } iframe { width: 100%; height: 100%; border: 0 }</style>
            <iframe src="\(address)" allow="autoplay; fullscreen; encrypted-media; picture-in-picture" allowfullscreen></iframe>
            """
    }

    private func makeWindow(near parent: NSWindow?) -> NSPanel {
        let size = CGSize(width: 480, height: 270), screen = (parent?.screen ?? .main)?.visibleFrame ?? CGRect(origin: .zero, size: size)
        let panel = NSPanel(contentRect: CGRect(x: screen.maxX - size.width - 24, y: screen.minY + 24, width: size.width, height: size.height),
                            styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.contentAspectRatio = size
        panel.contentMinSize = CGSize(width: 320, height: 180)
        panel.collectionBehavior = [.fullScreenAuxiliary]
        panel.delegate = self
        panel.setFrameAutosaveName("Video")
        return panel
    }

    private func makeView() -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.isElementFullscreenEnabled = true
        // The person has just pressed Play in the note.
        configuration.mediaTypesRequiringUserActionForPlayback = []
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self; view.uiDelegate = self
        view.underPageBackgroundColor = .black
        return view
    }
}

extension VideoWindow: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        window?.contentView = nil
        window = nil
    }
}

extension VideoWindow: WKNavigationDelegate, WKUIDelegate {
    /// The player's own frames go where they like. The window stays on the player, and a link opens in the browser.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        guard let frame = action.targetFrame else { return .allow }
        if !frame.isMainFrame || url == Self.home || url.scheme == "about" { return .allow }
        if action.navigationType == .linkActivated { outside(url) }
        return .cancel
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url { outside(url) }
        return nil
    }

    private func outside(_ url: URL) { if ["https", "http"].contains(url.scheme) { openURL(url) } }
}
