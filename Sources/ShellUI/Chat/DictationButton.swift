import ShellCore
import SwiftUI

/// Writes speech into a text while it is on. What the person types meanwhile wins: dictation then stops and changes nothing more.
@Observable final class DictationSession {
    enum Phase: Equatable { case off, preparing(Double?), listening, ending }
    private(set) var phase = Phase.off
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var written: String?

    /// `text` is where the words go, after what is there already.
    func start(_ service: any Dictation, into text: Binding<String>, failed: @escaping (ShellError) -> Void) {
        guard phase == .off else { return }
        let before = text.wrappedValue
        let start = before.isEmpty || before.last?.isWhitespace == true ? before : before + " "
        phase = .preparing(nil); written = before
        task = Task {
            do {
                for try await event in service.start() {
                    switch event {
                    case .preparing(let done): phase = .preparing(done)
                    case .listening: phase = .listening
                    case .text(let heard):
                        guard !Task.isCancelled, text.wrappedValue == written else { break }
                        written = heard.isEmpty ? before : start + heard.trimmingPrefix(while: \.isWhitespace)
                        text.wrappedValue = written ?? before
                    }
                }
            } catch { if !Task.isCancelled { failed(.wrap(error)) } }
            phase = .off; written = nil
        }
    }

    /// The last words still come.
    func stop(_ service: any Dictation) {
        if phase == .listening { phase = .ending }
        service.stop()
    }

    /// Without the last words: the text is sent, changed by hand or gone from the screen.
    func cancel() { task?.cancel() }
    func textChanged(_ text: String) { if let written, text != written { cancel() } }
}

/// The microphone button beside a text field. Show it only when the app has a `Dictation` service.
struct DictationButton: View {
    @Environment(WindowModel.self) private var window
    let service: any Dictation
    @Binding var text: String
    @State private var session = DictationSession()

    var body: some View {
        Button {
            if session.phase == .off {
                session.start(service, into: $text) { window.toast = Toast(ShellError.text($0)) }
            } else { session.stop(service) }
        } label: {
            Group {
                switch session.phase {
                case .preparing(let done?): ProgressView(value: done).progressViewStyle(.circular).controlSize(.small)
                case .preparing, .ending: ProgressView().controlSize(.small)
                case .off, .listening:
                    Image(systemName: session.phase == .off ? "mic" : "mic.fill")
                        .foregroundStyle(session.phase == .off ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                        .symbolEffect(.pulse, isActive: session.phase == .listening)
                }
            }
            .frame(width: 20, height: 20)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(session.phase == .ending)
        .accessibilityLabel(session.phase == .off ? Text("Dictate") : Text("Stop Dictation"))
        .accessibilityValue(isPreparing ? Text("Getting ready") : Text(verbatim: ""))
        .help(session.phase == .off ? "Dictate" : isPreparing ? "Getting dictation ready. Click to stop." : "Stop Dictation")
        .onChange(of: text) { _, now in session.textChanged(now) }
        .onDisappear { session.cancel() }
    }

    private var isPreparing: Bool { if case .preparing = session.phase { true } else { false } }
}
