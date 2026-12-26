import AppKit
import ShellCore
import SwiftUI

/// A small box over any app. The app in front stays in front.
final class QuickCapturePanel: NSPanel, NSWindowDelegate {
    private let app: AppModel

    init(app: AppModel) {
        self.app = app
        super.init(contentRect: CGRect(x: 0, y: 0, width: 480, height: 120),
                   styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: true)
        title = String(localized: "Quick Capture")
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        delegate = self
    }

    override var canBecomeKey: Bool { true }

    func toggle() {
        if isVisible { close(); return }
        // A new view each time, so the last note is gone.
        let content = NSHostingView(rootView: QuickCaptureView(save: { [weak self] text in
            guard let self, app.configuration.capture?(app, text) == true else { return false }
            close()
            return true
        }, cancel: { [weak self] in self?.close() }).tint(app.accentColor))
        // There is no title bar to keep clear of.
        content.safeAreaRegions = []
        contentView = content
        setContentSize(content.fittingSize)
        let screen = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame ?? .zero
        setFrameOrigin(CGPoint(x: screen.midX - frame.width / 2, y: screen.minY + screen.height * 0.68))
        makeKeyAndOrderFront(nil)
    }

    override func cancelOperation(_ sender: Any?) { close() }
}

struct QuickCaptureView: View {
    /// False when the note could not be saved. The box then stays open.
    let save: (String) -> Bool
    let cancel: () -> Void
    @State private var text = ""
    @State private var failed = false
    @FocusState private var focused: Bool

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(alignment: .trailing, spacing: 12) {
            TextField("Quick capture", text: $text, prompt: Text("Write it down"), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.title3)
                .lineLimit(2...6)
                .focused($focused)
                .onSubmit(submit)
            if failed {
                ProblemText(String(localized: "The note could not be saved. Your text is still here, so you can copy it or try again."))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Save", action: submit).keyboardShortcut(.defaultAction).disabled(trimmed.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 480)
        .onAppear { focused = true }
    }

    private func submit() { if !trimmed.isEmpty { failed = !save(trimmed) } }
}
