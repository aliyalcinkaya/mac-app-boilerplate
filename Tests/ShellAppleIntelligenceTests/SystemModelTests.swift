import Foundation
import ShellCore
import ShellTesting
import Testing
@testable import ShellAppleIntelligence

/// Apple's own model. It is free and stays on this Mac. Skipped where Apple Intelligence is not there. What it says differs from one
/// version of macOS to the next, so these check only that everything is connected.
@Suite(.enabled("needs Apple Intelligence") { SystemModel().problem == nil }, .serialized, .timeLimit(.minutes(5))) struct SystemModelTests {
    @Test func answersWithATool() async throws {
        let store = InMemoryStore()
        let tool = AgentTool(name: "list_projects", description: "Lists the person's projects with their status.", inputSchema: ["type": "object", "properties": [:]], changesData: false) { _, _ in
            [["title": "Tax return", "status": "waiting"], ["title": "Garden shed", "status": "done"]]
        }
        let runtime = OnDeviceRuntime(tools: ToolRunner(tools: [tool], store: store), store: store)
        #expect(await runtime.status() == .ready(detail: "On this Mac"))
        var events: [AgentEvent] = []
        for try await event in runtime.send(AgentRequest(prompt: "Use list_projects. Which of my projects is waiting?", systemPrompt: "Help the person with their projects.")) { events.append(event) }
        #expect(events.contains(.toolStarted(name: "list_projects")) && events.contains(.toolFinished(name: "list_projects", failed: false)))
        #expect(events.contains { if case .text = $0 { true } else { false } } && events.last == .finished)
    }

    @Test func writesATitleAndASummary() async throws {
        let assistant = OnDeviceAssistant()
        #expect(await assistant.title(for: "Which of my projects are waiting?\n\nThe tax return is waiting.") != nil)
        #expect(try await !assistant.summary(of: "We chose oak doors. They arrive on 12 March and cost 4,200 euros. The old fridge goes to the neighbors.").gist.isEmpty)
    }
}
