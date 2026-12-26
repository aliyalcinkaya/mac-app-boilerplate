import ShellCore
import ShellUI
import ShellWeb
import SwiftUI

struct WebParts: View {
    @Environment(AppModel.self) private var app
    @State private var page = SamplePage()
    @State private var text = "Hello from the app"

    var body: some View {
        Entry(.webPanel, "A page from a folder in the app, with messages both ways. It follows the theme and accent, and cannot reach the network.") {
            TextField("Message", text: $text).frame(width: 220).onSubmit { page.send(text) }
            Button("Send to Page") { page.send(text) }
            Button("Reload") { page.panel.reload() }
        } live: {
            VStack(alignment: .leading, spacing: 8) {
                WebPanel(page.panel, accent: app.accentColor).framed(height: 260)
                Text(page.problem ?? page.received.map { "The page sent: \($0)" } ?? "Nothing from the page yet.").foregroundStyle(.secondary)
            }
        }
    }
}

@Observable private final class SamplePage {
    private(set) var received: String?
    private(set) var problem: String?
    @ObservationIgnored let panel: WebPanelModel

    init() {
        // An app would ship this folder in its resources. Here it is one file, written at launch so it can be read next to the code that uses it.
        let folder = Demo.app.paths.root.appending(path: "web", directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(Self.html.utf8).write(to: folder.appending(path: "index.html"))
        } catch { problem = ShellError.wrap(error).message }
        panel = WebPanelModel(folder: folder)
        panel.on("greet", String.self) { [weak self] text in
            guard !text.isEmpty else { throw ShellError(.invalid, "Type something first.") }
            self?.received = text
            return "The app got \(text.count) characters."
        }
    }

    func send(_ text: String) {
        do { try panel.send("message", text); problem = nil } catch { problem = ShellError.wrap(error).message }
    }

    private static let html = """
    <!doctype html>
    <html lang="en">
    <meta charset="utf-8">
    <title>Sample page</title>
    <style>
      :root { color-scheme: light dark; font: 13px -apple-system; }
      body { margin: 20px; }
      h1 { font-size: 17px; }
      button { font: inherit; padding: 4px 12px; border: 0; border-radius: 6px; background: var(--shell-accent); color: white; }
      input { font: inherit; padding: 4px 8px; }
      output { display: block; margin-top: 12px; }
    </style>
    <h1>This is a web page</h1>
    <p id="theme"></p>
    <form>
      <input id="text" aria-label="Message" value="Hello from the page">
      <button>Send to app</button>
    </form>
    <output id="answer">The app’s answer comes here.</output>
    <output id="message">Messages from the app come here.</output>
    <script>
      const byId = id => document.getElementById(id);
      const showTheme = theme => byId("theme").textContent = `Theme: ${theme.dark ? "dark" : "light"}. Accent: ${theme.accent}.`;
      showTheme(shell.theme);
      shell.on("theme", showTheme);
      shell.on("message", text => byId("message").textContent = `The app sent: ${text}`);
      document.querySelector("form").addEventListener("submit", async event => {
        event.preventDefault();
        try { byId("answer").textContent = await shell.send("greet", byId("text").value); }
        catch (error) { byId("answer").textContent = error.message ?? error; }
      });
    </script>
    </html>
    """
}
