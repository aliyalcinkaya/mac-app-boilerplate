import Foundation
import ShellCore
import Testing
@testable import ShellAppleIntelligence

struct OnDeviceAssistantTests {
    private func assistant(_ model: FakeModel) -> OnDeviceAssistant { OnDeviceAssistant(model: model) }

    @Test func aTitleIsCleanedUp() async {
        for (written, wanted) in [("“Plan the trip.”", "Plan the trip"), ("# Trip\n", "Trip"), ("", nil), ("  ", nil), (String(repeating: "long ", count: 20), nil), ("Two\nlines", nil)] as [(String, String?)] {
            let model = FakeModel(write: { _ in OnDeviceAssistant.Title(title: written) })
            #expect(await assistant(model).title(for: "We talked about a trip") == wanted)
        }
    }

    @Test func aTitleNeverFailsLoudly() async {
        #expect(await assistant(FakeModel()).title(for: "Text") == nil)
        #expect(await assistant(FakeModel(problem: .turnedOff)).title(for: "Text") == nil)
        #expect(await assistant(FakeModel(problem: .turnedOff)).isAvailable() == false)
        let model = FakeModel(write: { _ in OnDeviceAssistant.Title(title: "A") })
        #expect(await assistant(model).title(for: " \n") == nil && model.texts.isEmpty)
    }

    @Test func aTitleReadsOnlyTheStartOfALongText() async {
        let model = FakeModel(write: { _ in OnDeviceAssistant.Title(title: "Long") })
        _ = await assistant(model).title(for: String(repeating: "word ", count: 20_000))
        #expect(model.texts[0].count <= 2400)
    }

    @Test func aTextWithoutSpacesKeepsItsStart() async {
        let text = "会議のメモ\n" + String(repeating: "今日は計画について話しました。", count: 500)
        let start = await ContextBudget.start(of: text, room: 600, model: FakeModel())
        #expect(start.count > 2000 && start.count <= 2400 && start.hasSuffix("…"))
        let words = await ContextBudget.start(of: String(repeating: "word ", count: 2000), room: 100, model: FakeModel())
        #expect(words.hasSuffix("word…"))
    }

    @Test func aSummaryIsTidied() async throws {
        let model = FakeModel(write: { _ in OnDeviceAssistant.Summary(gist: " It rains. ", points: ["Take a coat", "", "Take a coat", "It rains.", "Two\nlines"]) })
        let summary = try await assistant(model).summary(of: "Weather")
        #expect(summary == NoteSummary(gist: "It rains.", points: ["Take a coat", "Two lines"]))
        #expect(summary.markdown == "It rains.\n\n- Take a coat\n- Two lines")
        #expect(NoteSummary(gist: "Only this.").markdown == "Only this.")
    }

    @Test func aLongTextIsReadInParts() async throws {
        let model = FakeModel(write: { text in OnDeviceAssistant.Summary(gist: "Part of \(text.count).", points: []) })
        let paragraphs = (0..<300).map { "\($0) " + String(repeating: "word ", count: 30) }
        let text = paragraphs.joined(separator: "\n\n")
        _ = try await assistant(model).summary(of: text)
        #expect(model.texts.count > 2)
        #expect(model.texts.dropLast().joined() == text)
        #expect(model.texts.allSatisfy { $0.count / 4 <= 4096 - ContextBudget.answer - 300 })
        #expect(model.texts.dropLast(2).allSatisfy { $0.hasSuffix("\n\n") })
        #expect(model.texts.last?.hasPrefix("Part of ") == true)
    }

    @Test func saysWhyThereIsNoSummary() async {
        await #expect(throws: ShellError(.invalid, "There is no text to summarize.")) { try await assistant(FakeModel()).summary(of: " ") }
        await #expect(throws: ShellError(.invalid, "This text is too long to summarize.", recovery: "Split it into shorter notes.")) {
            try await assistant(FakeModel()).summary(of: String(repeating: "word ", count: 200_000))
        }
        await #expect(throws: ShellError(.notAllowed, "Apple Intelligence declined to summarize this.")) {
            try await assistant(FakeModel(write: { _ in throw ModelFailure.declined })).summary(of: "Text")
        }
        await #expect(throws: CancellationError.self) { try await assistant(FakeModel(write: { _ in throw CancellationError() })).summary(of: "Text") }
    }
}
