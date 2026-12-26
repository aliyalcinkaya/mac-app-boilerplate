import Foundation

/// Where the person's command-line tools are. An app opened from Finder gets a PATH without Homebrew, npm or ~/.local/bin,
/// so this asks their login shell once.
public struct ShellEnvironment: Sendable {
    public static let user = ShellEnvironment { await loginShell.value }

    private let load: @Sendable () async -> [String: String]
    private init(load: @escaping @Sendable () async -> [String: String]) { self.load = load }
    /// Exactly these variables, for tests and previews.
    public init(_ variables: [String: String]) { load = { variables } }

    func variables() async -> [String: String] { await load() }

    func find(_ tool: String) async -> URL? {
        for folder in (await load()["PATH"] ?? "").split(separator: ":") {
            let url = URL(filePath: String(folder), directoryHint: .isDirectory).appending(path: tool)
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue,
               FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        return nil
    }

    private static let loginShell = Task<[String: String], Never> {
        var variables = ProcessInfo.processInfo.environment
        // Set when the app was started from inside a Claude Code session; a chat is not part of that session.
        variables["CLAUDECODE"] = nil; variables["CLAUDE_CODE_ENTRYPOINT"] = nil
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let usual = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.npm-global/bin", "\(home)/.bun/bin",
                     "/usr/bin", "/bin", "/usr/sbin", "/sbin", "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin"]
        let shell = URL(filePath: variables["SHELL"] ?? "/bin/zsh")
        // Interactive, because many tools add themselves to .zshrc. The marks skip whatever else the startup files print.
        let answer = try? await ChildProcess.output(of: shell, ["-ilc", "printf '\\n@@%s@@\\n' \"$PATH\""],
                                                    environment: variables, timeout: .seconds(5))
        let path = answer?.text.split(separator: "\n").last { $0.hasPrefix("@@") && $0.hasSuffix("@@") && $0.count > 4 }
        variables["PATH"] = ([path.map { String($0.dropFirst(2).dropLast(2)) } ?? variables["PATH"] ?? ""] + usual)
            .filter { !$0.isEmpty }.joined(separator: ":")
        return variables
    }
}
