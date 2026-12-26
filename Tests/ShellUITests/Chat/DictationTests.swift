import ShellCore
import ShellTesting
import SwiftUI
import Testing
@testable import ShellUI

@MainActor @Suite struct DictationTests {
    final class Draft { var text = ""; var problem: ShellError? }
    let draft = Draft(), session = DictationSession()

    private func start(_ service: FakeDictation) {
        session.start(service, into: Binding { [draft] in draft.text } set: { [draft] in draft.text = $0 }) { [draft] in draft.problem = $0 }
    }

    @Test func wordsFollowWhatIsThere() async {
        let service = FakeDictation(words: [" Buy", "milk"])
        draft.text = "Note:"
        start(service)
        #expect(await eventually { draft.text == "Note: Buy milk" })
        #expect(session.phase == .listening)
        session.stop(service)
        #expect(await eventually { session.phase == .off } && !service.isOn)
        #expect(draft.text == "Note: Buy milk" && draft.problem == nil)
    }

    @Test func typingOrSendingEndsItAndKeepsTheText() async throws {
        let service = FakeDictation(words: ["One", "two", "three", "four"], pause: .milliseconds(100))
        start(service)
        // On a busy Mac the second word can be there before this looks.
        #expect(await eventually { draft.text.hasPrefix("One") })
        draft.text = ""
        session.textChanged("")
        #expect(await eventually { session.phase == .off && !service.isOn })
        try await Task.sleep(for: .milliseconds(400))
        #expect(draft.text.isEmpty)
    }

    @Test func aProblemIsShown() async {
        let problem = ShellError(.notAllowed, "The app may not use the microphone.")
        start(FakeDictation(problem: problem))
        #expect(await eventually { draft.problem == problem })
        #expect(session.phase == .off && draft.text.isEmpty)
    }
}
