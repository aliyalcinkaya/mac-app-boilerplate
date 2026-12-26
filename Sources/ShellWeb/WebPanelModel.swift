import AppKit
import ShellCore
import WebKit

/// A bundled web page and the messages between it and the app. One per place on screen; it keeps the page alive while the view is away.
///
/// In the page:
///
///     const saved = await shell.send("save", { id: 2 })   // the app's answer; rejects when the app throws
///     const off = shell.on("changed", value => …)          // messages from the app
///     shell.theme                                          // { dark, accent, contrast, reduceMotion }, also sent as "theme"
///
/// CSS gets `--shell-accent`. Files come from the folder through a private address, never `file://`. The page reaches the network only
/// at `allowedHosts`, over https. `media` is a folder of the app's own pictures, films and sounds, which the page finds at `files/<name>`. Nothing the page stores in the browser survives a restart, so keep data in the app.
@Observable public final class WebPanelModel {
    public enum State: Equatable { case loading, ready, failed(String) }
    public private(set) var state: State = .loading

    @ObservationIgnored private let entry: URL
    @ObservationIgnored private let files: FolderSchemeHandler
    @ObservationIgnored private let isEditor: Bool
    @ObservationIgnored private let bridge = Bridge()
    @ObservationIgnored private var handlers: [String: @MainActor (JSONValue) async throws -> JSONValue] = [:]
    /// Messages sent before the page was ready.
    @ObservationIgnored private var waiting: [(name: String, value: JSONValue)] = []
    @ObservationIgnored private var theme: WebTheme?
    @ObservationIgnored private var crashes: [ContinuousClock.Instant] = []

    @ObservationIgnored private(set) lazy var webView: PanelWebView = makeWebView()
    // Tests stand in for these.
    @ObservationIgnored var openURL: (URL) -> Void = { NSWorkspace.shared.open($0) }
    @ObservationIgnored lazy var mayOpen: (URL) async -> Bool = { [weak self] in await self?.askToOpen($0) ?? false }
    @ObservationIgnored private var isAsking = false
    /// Menu items the page answers itself while it has the keyboard, such as Undo. macOS and the window answer all others.
    @ObservationIgnored public var menuActions: [WebMenuItem: WebMenuAction] = [:]
    /// The undo steps of WebKit itself, for a page that answers Undo. They count only in a plain field of the page: what a script
    /// changes is not in them. Without an own action for Undo they are the window's, as everywhere.
    public let fieldUndo = UndoManager()
    /// The page starts again, after a crash or `reload`, and knows nothing of what it was sent.
    @ObservationIgnored public var onRestart: () -> Void = {}
    /// The page is in a window now. It leaves the old place first when SwiftUI shows it in a new one.
    @ObservationIgnored public var onWindow: () -> Void = {}

    /// `isEditor` is for a page in which the person writes prose: Writing Tools then rewrite the text in place, and the page must accept
    /// changes it did not make itself.
    public init(folder: URL, entry: String = "index.html", media: URL? = nil, allowedHosts: Set<String> = [], isEditor: Bool = false) {
        self.isEditor = isEditor
        self.entry = URL(string: "\(FolderSchemeHandler.scheme)://local/")!.appending(path: entry)
        files = FolderSchemeHandler(folder: folder, media: media, allowedHosts: allowedHosts)
        bridge.model = self
    }

    /// Answers `shell.send(name, value)` in the page.
    public func on<Value: Decodable, Reply: Encodable>(_ name: String, _ type: Value.Type = Value.self,
                                                       handler: @escaping @MainActor (Value) async throws -> Reply) {
        handlers[name] = { try Self.json(try await handler(try JSONDecoder().decode(Value.self, from: JSONEncoder().encode($0)))) }
    }

    /// Calls every `shell.on(name, …)` in the page. Kept until the page has loaded.
    public func send(_ name: String, _ value: some Encodable) throws {
        let value = try Self.json(value)
        if state == .ready { post(name, value) } else { waiting.append((name, value)) }
    }

    /// Loads the page from its folder again, also after a failure.
    public func reload() {
        crashes = []
        restart()
    }

    private func restart() {
        state = .loading; waiting = []
        fieldUndo.removeAllActions()
        onRestart()
        webView.load(URLRequest(url: entry))
    }

    /// Puts the keyboard into the page. Where in the page is for the page to say. Does nothing while the page is not in a window.
    public func focus() { webView.window?.makeFirstResponder(webView) }
    public var hasFocus: Bool { (webView.window?.firstResponder as? NSView)?.isDescendant(of: webView) == true }
    /// The window that shows the page, for a panel that belongs to it.
    public var window: NSWindow? { webView.window }

    /// Opens a link that the page asked for in a message, with the same care as one that the person clicked: only web and mail
    /// addresses, and without a press of the mouse or a key just before it, the person is asked.
    public func open(_ url: URL) { openOutside(url) }

    /// Writes the page to a file as it would be printed, in pages. The page has to be in a window.
    public func writePDF(to file: URL) async throws {
        let failed = ShellError(.failed, String(localized: "The PDF could not be made."), recovery: String(localized: "Try again while the page is open."))
        guard state == .ready, let window else { throw failed }
        let info = NSPrintInfo(dictionary: [.jobDisposition: NSPrintInfo.JobDisposition.save, .jobSavingURL: file])
        info.topMargin = 48; info.bottomMargin = 48; info.leftMargin = 48; info.rightMargin = 48
        info.isHorizontallyCentered = false; info.isVerticallyCentered = false
        let job = webView.printOperation(with: info)
        job.showsPrintPanel = false; job.showsProgressPanel = false
        // WebKit lays the pages out in this view, which starts without a size.
        job.view?.frame = CGRect(origin: .zero, size: info.paperSize)
        let worked = await withCheckedContinuation { next in
            job.runModal(for: window, delegate: PrintJob.waiting(next), didRun: #selector(PrintJob.finished(_:success:context:)), contextInfo: nil)
        }
        guard worked, FileManager.default.fileExists(atPath: file.path) else { throw failed }
    }

    // MARK: Inside the module

    func apply(_ theme: WebTheme) {
        guard theme != self.theme else { return }
        self.theme = theme
        // Set up before the page's own scripts run, so it never flashes in the wrong colors.
        let scripts = webView.configuration.userContentController
        scripts.removeAllUserScripts()
        for source in [Self.pageScript, themeCall(theme)] {
            scripts.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        if state == .ready { webView.evaluateJavaScript(themeCall(theme)) } else if webView.url == nil { webView.load(URLRequest(url: entry)) }
    }

    private func themeCall(_ theme: WebTheme) -> String { "shell.setTheme(\((try? Self.json(theme).canonicalText) ?? "{}"))" }

    private func post(_ name: String, _ value: JSONValue) {
        webView.callAsyncJavaScript("shell.receive(name, JSON.parse(value))", arguments: ["name": name, "value": value.canonicalText],
                                    in: nil, in: .page) { result in
            if case .failure(let error) = result {
                ShellLog.logger("web").error("The page failed on \(name, privacy: .public): \(error.localizedDescription)")
            }
        }
    }

    private static func json(_ value: some Encodable) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(value))
    }

    fileprivate func answer(_ body: Any) async -> (Any?, String?) {
        guard let body = body as? [String: String], let name = body["name"], let handler = handlers[name] else {
            return (nil, "The app has no handler for this message.")
        }
        do { return (try await handler(try JSONValue(parsing: body["value"] ?? "null")).canonicalText, nil) }
        catch { return (nil, ShellError.wrap(error).message) }
    }

    fileprivate func loaded() {
        state = .ready
        let messages = waiting; waiting = []
        messages.forEach { post($0.name, $0.value) }
    }

    fileprivate func failed(_ error: any Error) {
        // A newer load replaced this one.
        guard (error as? URLError)?.code != .cancelled, (error as NSError).code != 102 else { return }
        state = .failed(ShellError.wrap(error).message)
    }

    /// The page's process ended, often for lack of memory. Load it again, unless it keeps happening.
    fileprivate func crashed() {
        let now = ContinuousClock.now
        crashes = crashes.filter { now - $0 < .seconds(60) } + [now]
        ShellLog.logger("web").error("The page’s process ended")
        guard crashes.count <= 3 else { state = .failed(String(localized: "The page keeps closing.")); return }
        restart()
    }

    /// For a link the page followed. WebKit reports a script's click like a person's, so without a press of the mouse or a key just
    /// before it, the person is asked first. That is also how a click through VoiceOver arrives.
    /// This limits what a page can send out in a link, and does not rule it out: a script can still use the person's next press.
    fileprivate func openOutside(_ url: URL) {
        guard ["https", "http", "mailto"].contains(url.scheme) else { return }
        if webView.takePress() { return openURL(url) }
        guard !isAsking else { return }
        isAsking = true
        Task {
            if await mayOpen(url) { openURL(url) }
            isAsking = false
        }
    }

    private func askToOpen(_ url: URL) async -> Bool {
        // Nobody can judge an address too long to read, and no window means nobody is looking.
        guard let window = webView.window, url.absoluteString.count <= 1_000 else { return false }
        let alert = NSAlert()
        alert.messageText = String(localized: "Open this link outside the app?")
        alert.informativeText = url.absoluteString
        alert.addButton(withTitle: String(localized: "Open Link"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
    }

    private func makeWebView() -> PanelWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        if isEditor { configuration.writingToolsBehavior = .complete }
        configuration.setURLSchemeHandler(files, forURLScheme: FolderSchemeHandler.scheme)
        configuration.userContentController.addScriptMessageHandler(bridge, contentWorld: .page, name: "shell")
        let view = PanelWebView(frame: .zero, configuration: configuration)
        view.panel = self
        view.navigationDelegate = bridge; view.uiDelegate = bridge
        #if DEBUG
        view.isInspectable = true
        #endif
        return view
    }

    private static let pageScript = """
    window.shell = (() => {
      const listeners = {};
      return {
        theme: {},
        async send(name, value = null) {
          return JSON.parse(await window.webkit.messageHandlers.shell.postMessage({ name, value: JSON.stringify(value) ?? "null" }));
        },
        on(name, listener) {
          (listeners[name] ??= new Set()).add(listener);
          return () => listeners[name].delete(listener);
        },
        receive(name, value) { for (const listener of listeners[name] ?? []) listener(value); },
        setTheme(theme) {
          this.theme = theme;
          document.documentElement?.style.setProperty("--shell-accent", theme.accent);
          this.receive("theme", theme);
        }
      };
    })();
    """
}

/// The items of the Edit menu that a page can answer itself.
public enum WebMenuItem: CaseIterable, Sendable {
    case undo, redo, bold, italic, underline, find, findNext, findPrevious, useSelectionForFind

    fileprivate init?(_ selector: Selector, tag: Int) {
        switch selector {
        case #selector(PanelWebView.undo(_:)): self = .undo
        case #selector(PanelWebView.redo(_:)): self = .redo
        case #selector(PanelWebView.toggleBoldface(_:)): self = .bold
        case #selector(PanelWebView.toggleItalics(_:)): self = .italic
        case #selector(NSText.underline(_:)): self = .underline
        case #selector(NSResponder.performTextFinderAction(_:)):
            switch NSTextFinder.Action(rawValue: tag) {
            case .showFindInterface: self = .find
            case .nextMatch: self = .findNext
            case .previousMatch: self = .findPrevious
            case .setSearchString: self = .useSelectionForFind
            default: return nil
            }
        default: return nil
        }
    }
}

/// What a page does for a menu item.
public struct WebMenuAction {
    var isEnabled, isOn: () -> Bool
    var run: () -> Void
    public init(isEnabled: @escaping () -> Bool = { true }, isOn: @escaping () -> Bool = { false }, run: @escaping () -> Void) {
        self.isEnabled = isEnabled; self.isOn = isOn; self.run = run
    }
}

/// Remembers when the person last pressed something in the page, which a page's own scripts cannot do, and passes on the menu items that
/// the page answers.
final class PanelWebView: WKWebView {
    fileprivate(set) weak var panel: WebPanelModel?
    private var pressed: ContinuousClock.Instant?

    private func action(_ selector: Selector, tag: Int = 0) -> WebMenuAction? { WebMenuItem(selector, tag: tag).flatMap { panel?.menuActions[$0] } }
    nonisolated private static let own = [#selector(undo(_:)), #selector(redo(_:)), #selector(toggleBoldface(_:)), #selector(toggleItalics(_:)), #selector(performTextFinderAction(_:))]

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { panel?.onWindow() }
    }

    /// An item without an action goes on to the window.
    nonisolated override func responds(to selector: Selector!) -> Bool {
        guard let selector, Thread.isMainThread, Self.own.contains(selector) else { return super.responds(to: selector) }
        return MainActor.assumeIsolated { action(selector, tag: NSTextFinder.Action.showFindInterface.rawValue) != nil }
    }

    private func run(_ selector: Selector, _ sender: Any?) {
        if let action = action(selector, tag: (sender as? any NSValidatedUserInterfaceItem)?.tag ?? 0), action.isEnabled() { action.run() }
    }
    @objc func undo(_ sender: Any?) { run(#selector(undo(_:)), sender) }
    @objc func redo(_ sender: Any?) { run(#selector(redo(_:)), sender) }
    @objc func toggleBoldface(_ sender: Any?) { run(#selector(toggleBoldface(_:)), sender) }
    @objc func toggleItalics(_ sender: Any?) { run(#selector(toggleItalics(_:)), sender) }
    @objc override func performTextFinderAction(_ sender: Any?) { run(#selector(performTextFinderAction(_:)), sender) }
    @objc func underline(_ sender: Any?) { run(#selector(NSText.underline(_:)), sender) }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        guard let selector = item.action, let action = action(selector, tag: item.tag) else {
            return item.action.map { !Self.own.contains($0) } != false && super.validateUserInterfaceItem(item)
        }
        (item as? NSMenuItem)?.state = action.isOn() ? .on : .off
        return action.isEnabled()
    }

    override var undoManager: UndoManager? { panel?.menuActions[.undo] == nil ? super.undoManager : panel?.fieldUndo }

    /// Reload would throw away what the page shows.
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        menu.items.removeAll { $0.identifier?.rawValue == "WKMenuItemIdentifierReload" }
    }

    override func mouseUp(with event: NSEvent) { pressed = .now; super.mouseUp(with: event) }
    override func keyDown(with event: NSEvent) {
        if ["\r", "\u{3}", " "].contains(event.charactersIgnoringModifiers) { pressed = .now }
        super.keyDown(with: event)
    }

    /// True once for each press, within a second of it.
    func takePress() -> Bool {
        defer { pressed = nil }
        return pressed.map { .now - $0 < .seconds(1) } ?? false
    }
}

/// WebKit keeps its handlers alive, so this stands between it and the model.
private final class Bridge: NSObject, WKScriptMessageHandlerWithReply, WKNavigationDelegate, WKUIDelegate {
    weak var model: WebPanelModel?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard message.frameInfo.isMainFrame, message.frameInfo.securityOrigin.protocol == FolderSchemeHandler.scheme, let model else {
            return (nil, "Not available here.")
        }
        return await model.answer(message.body)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { model?.loaded() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { model?.failed(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) { model?.failed(error) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { model?.crashed() }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if url.scheme == FolderSchemeHandler.scheme { return .allow }
        // Frames follow the page's security policy; the panel itself never leaves its folder.
        if let frame = action.targetFrame, !frame.isMainFrame { return .allow }
        openOutside(url, action)
        return .cancel
    }

    /// `target="_blank"` and `window.open`.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
                 windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url { openOutside(url, action) }
        return nil
    }

    /// Only for a link, never for a page that moves itself or opens a window.
    private func openOutside(_ url: URL, _ action: WKNavigationAction) {
        if action.navigationType == .linkActivated { model?.openOutside(url) }
    }
}

/// AppKit says that a print is done on a thread of its own, and does not keep the one it tells.
private nonisolated final class PrintJob: NSObject {
    private let next: CheckedContinuation<Bool, Never>
    private init(_ next: CheckedContinuation<Bool, Never>) { self.next = next }
    static func waiting(_ next: CheckedContinuation<Bool, Never>) -> PrintJob { Unmanaged.passRetained(PrintJob(next)).takeUnretainedValue() }
    @objc func finished(_ job: NSPrintOperation, success: Bool, context: UnsafeMutableRawPointer?) {
        next.resume(returning: success)
        Unmanaged.passUnretained(self).release()
    }
}
