import Foundation
import ShellCore
@testable import ShellAgent

/// A folder with a stand-in for `claude` or `codex`: a shell script that notes how it was called.
final class FakeTool {
    let root = FileManager.default.temporaryDirectory.appending(path: "shell-agent-\(UUID().uuidString)", directoryHint: .isDirectory)
    var shell: ShellEnvironment { ShellEnvironment(["PATH": "\(root.path)/none:\(root.path)/bin:/usr/bin:/bin", "HOME": root.path, "FAKE": root.path]) }
    var work: URL { root.appending(path: "work", directoryHint: .isDirectory) }

    /// `script` runs for each call; `$n` is the number of the call.
    init(_ name: String, _ script: String) throws {
        let bin = root.appending(path: "bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let file = bin.appending(path: name)
        try """
            #!/bin/sh
            n=$(( $(cat "$FAKE/calls" 2>/dev/null || echo 0) + 1 )); echo $n > "$FAKE/calls"
            for a in "$@"; do printf '%s\\n' "$a"; done > "$FAKE/args$n"
            cat > "$FAKE/input$n"
            \(script)
            """.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }
    deinit { try? FileManager.default.removeItem(at: root) }

    func write(_ name: String, _ text: String) throws { try text.write(to: root.appending(path: name), atomically: true, encoding: .utf8) }
    func read(_ name: String) -> String { (try? String(contentsOf: root.appending(path: name), encoding: .utf8)) ?? "" }
    func arguments(_ call: Int = 1) -> [String] { read("args\(call)").split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init) }
}

let testServer = MCPServerInfo(name: "starter", command: "/Applications/Star ter.app/helper", arguments: ["--mcp"])

func collect(_ stream: AsyncThrowingStream<AgentEvent, any Error>) async throws -> [AgentEvent] {
    var events: [AgentEvent] = []
    for try await event in stream { events.append(event) }
    return events
}

extension [AgentEvent] {
    var text: String { compactMap { if case .text(let text) = $0 { text } else { nil } }.joined() }
}
