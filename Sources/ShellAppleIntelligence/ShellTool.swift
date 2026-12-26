import Foundation
import FoundationModels
import ShellCore

/// One of the app's tools in the shape Apple's model calls. The tool's own JSON Schema is used as it is.
struct ShellTool: Tool {
    let name: String
    let description: String
    let parameters: GenerationSchema
    let schemaText: String
    let run: @Sendable (JSONValue) async throws -> String

    init(_ tool: AgentTool, run: @escaping @Sendable (JSONValue) async throws -> String) throws {
        name = tool.name; description = tool.description; schemaText = tool.inputSchema.canonicalText; self.run = run
        parameters = try JSONDecoder().decode(GenerationSchema.self, from: Data(schemaText.utf8))
    }

    func call(arguments: GeneratedContent) async throws -> String {
        // The model writes null for a field it leaves out.
        let fields = try JSONValue(parsing: arguments.jsonString).objectValue ?? [:]
        return try await run(.object(fields.filter { $0.value != .null }))
    }
}
