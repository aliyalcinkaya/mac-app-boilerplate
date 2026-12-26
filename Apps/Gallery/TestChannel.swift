#if DEBUG
import Foundation
import ShellCore
import ShellSystem
import ShellUI

/// What scripts/agent can do with a debug build of the gallery. Nil unless it was started for that.
func openTestChannel(_ delegate: ShellAppDelegate) -> AgentTestChannel? {
    let model = Demo.app
    let handlers = AgentTestHandlers(
        commands: {
            let undo = delegate.frontWindow?.undoManager
            return model.commands.map { AgentTestCommand(id: $0.id, title: String(localized: $0.title), isEnabled: delegate.canRun(commandID: $0.id)) }
                + [AgentTestCommand(id: "undo", title: undo?.undoMenuItemTitle ?? "Undo", isEnabled: undo?.canUndo == true),
                   AgentTestCommand(id: "redo", title: undo?.redoMenuItemTitle ?? "Redo", isEnabled: undo?.canRedo == true)]
        },
        run: { id in
            let undo = delegate.frontWindow?.undoManager
            if id == "undo", undo?.canUndo == true { undo?.undo(); return }
            if id == "redo", undo?.canRedo == true { undo?.redo(); return }
            guard delegate.run(commandID: id) else { throw ShellError(.unavailable, "“\(id)” is unknown or not available now.") }
        },
        open: { route in
            guard route.page == "settings" || model.page(route.page) != nil else { throw ShellError(.notFound, "There is no page “\(route.page)”.") }
            model.openRoute?(route, false)
        },
        state: {
            let window = delegate.frontWindow
            return [
                "page": window.map { .string($0.route.page) } ?? .null, "item": window?.route.item.map(JSONValue.string) ?? .null,
                "sheet": window?.sheet.map { .string("\($0)") } ?? .null, "toast": window?.toast.map { .string($0.text) } ?? .null,
                "canUndo": .bool(window?.undoManager?.canUndo == true), "canRedo": .bool(window?.undoManager?.canRedo == true),
                "connections": .number(Double(model.connections.count)), "approvals": .array(model.pendingApprovals.map { .string($0.summary) }),
                "jobs": .array(model.jobs.jobs.map { .string("\($0.title): \($0.state.rawValue)") }),
                "firstRunDone": .bool(model.settings.firstRunDone), "theme": .string(model.settings.theme.rawValue), "online": .bool(model.isOnline),
            ]
        })
    do { return try AgentTestChannel(identity: model.identity, paths: model.paths, handlers: handlers) } catch {
        ShellLog.logger("app").error("No test channel: \(error.localizedDescription, privacy: .public)")
        return nil
    }
}
#endif
