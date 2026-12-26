import AppKit

/// Lets the app clean up before it quits, whoever asked it to.
///
/// macOS waits for the answer inside its own event loop. When the quit came from a task or from the main queue, no other task runs in that
/// loop, so the cleanup cannot start. It then takes the quit back, cleans up, and asks to quit again.
final class QuitSequence {
    private enum State { case open, cleaning(isAsked: Bool), done }
    private var state = State.open
    private var timers: [Timer] = []
    private let answer: (Bool) -> Void
    private let quitAgain: () -> Void

    init(answer: @escaping (Bool) -> Void = { NSApp.reply(toApplicationShouldTerminate: $0) }, quitAgain: @escaping () -> Void = { NSApp.terminate(nil) }) {
        self.answer = answer; self.quitAgain = quitAgain
    }

    var hasBegun: Bool { if case .open = state { false } else { true } }

    /// The reply for `applicationShouldTerminate`. Runs `cleanup` once, and gives up on it after `limit`.
    func begin(limit: TimeInterval = 4, cleanup: @escaping () async -> Void) -> NSApplication.TerminateReply {
        switch state {
        case .done: return .terminateNow
        case .cleaning: state = .cleaning(isAsked: true); return .terminateLater
        case .open: break
        }
        state = .cleaning(isAsked: true)
        var hasStarted = false
        Task { hasStarted = true; await cleanup(); finish() }
        after(0.2) { [weak self] in
            guard let self, !hasStarted, case .cleaning = state else { return }
            state = .cleaning(isAsked: false)
            answer(false)
        }
        // A slow server never keeps the app open.
        after(limit) { [weak self] in self?.finish() }
        return .terminateLater
    }

    private func finish() {
        guard case .cleaning(let isAsked) = state else { return }
        state = .done
        timers.forEach { $0.invalidate() }
        if isAsked { answer(true) } else { quitAgain() }
    }

    /// A timer, because it also runs in the loop where tasks do not.
    private func after(_ time: TimeInterval, _ action: @escaping @MainActor () -> Void) {
        let timer = Timer(timeInterval: time, repeats: false) { _ in MainActor.assumeIsolated(action) }
        for mode in [RunLoop.Mode.common, .modalPanel] { RunLoop.main.add(timer, forMode: mode) }
        timers.append(timer)
    }
}
