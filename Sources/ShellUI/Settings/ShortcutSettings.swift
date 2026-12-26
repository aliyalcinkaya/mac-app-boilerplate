import AppKit
import ShellCore
import SwiftUI

struct ShortcutSettings: View {
    @Environment(AppModel.self) private var model
    @State private var recording: String?
    @State private var monitor: Any?
    /// Why the last keys pressed were not taken, and for which command.
    @State private var refusal: (commandID: String, reason: ShortcutRefusal)?

    var body: some View {
        Section {
            ForEach(model.commands) { command in
                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent {
                        controls(command)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(command.title)
                            if command.isGlobal { Text("Works from any app.").font(.callout).foregroundStyle(.secondary) }
                        }
                    }
                    if let refusal, refusal.commandID == command.id { explain(refusal.reason, command) }
                }
            }
        } header: {
            HStack {
                Text("Click a shortcut, then press the new keys. Esc cancels, Delete clears.")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Reset All") { stop(); refusal = nil; model.settings.shortcuts = [:] }
                    .disabled(model.settings.shortcuts.isEmpty)
            }
        }
        .onDisappear(perform: stop)
        // Never keep listening once the person looks elsewhere.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
    }

    private func controls(_ command: ShellCommand) -> some View {
        let shortcut = model.activeShortcuts[command.id]
        let title = String(localized: command.title)
        return HStack(spacing: 6) {
            if model.settings.shortcuts[command.id] != nil {
                Button("Reset \(title)", systemImage: "arrow.counterclockwise") { reset(command) }
                    .help("Back to \(command.shortcut?.display ?? String(localized: "no shortcut"))")
            }
            if shortcut != nil {
                Button("Clear \(title)", systemImage: "xmark.circle.fill") { assign(nil, to: command) }.help("Remove this shortcut")
            }
            Button { recording == command.id ? stop() : record(command) } label: {
                Text(recording == command.id ? String(localized: "Press keys…") : shortcut?.display ?? String(localized: "None"))
                    .frame(minWidth: 80)
            }
            .buttonStyle(.bordered)
            .tint(recording == command.id ? .accentColor : nil)
            .accessibilityLabel("Shortcut for \(title)")
            .accessibilityValue(recording == command.id ? String(localized: "Press keys…") : shortcut?.display ?? String(localized: "None"))
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
    }

    @ViewBuilder private func explain(_ reason: ShortcutRefusal, _ command: ShellCommand) -> some View {
        HStack {
            switch reason {
            case .noModifier: ProblemText(String(localized: "Include ⌘, ⌥ or ⌃."))
            case .menuItem(let shortcut, let title): ProblemText(String(localized: "\(shortcut.display) is already used by “\(title)” in the menu bar."))
            case .command(let shortcut, let other):
                ProblemText(String(localized: "\(shortcut.display) is already used by “\(String(localized: other.title))”."))
                Spacer()
                Button("Use It Here") { model.setShortcut(nil, for: other); assign(shortcut, to: command) }
                    .controlSize(.small)
                    .help("Removes it from “\(String(localized: other.title))”")
            }
        }
    }

    private func reset(_ command: ShellCommand) {
        stop(); refusal = nil
        // The default may have been given to another command since.
        if let shortcut = command.shortcut, let reason = model.refusal(of: shortcut, for: command) {
            refusal = (command.id, reason)
        } else { model.settings.shortcuts[command.id] = nil }
    }

    private func assign(_ shortcut: KeyShortcut?, to command: ShellCommand) {
        stop(); refusal = nil
        model.setShortcut(shortcut, for: command)
    }

    private func record(_ command: ShellCommand) {
        stop(); refusal = nil; recording = command.id
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags
            guard let pressed = KeyShortcut(keyCode: event.keyCode, characters: event.characters(byApplyingModifiers: []) ?? "", flags: flags) else { return nil }
            if flags.isDisjoint(with: [.command, .option, .control, .shift]) {
                if pressed.key == "escape" { stop(); return nil }
                if pressed.key == "delete" { assign(nil, to: command); return nil }
            }
            if pressed == model.activeShortcuts[command.id] { stop(); return nil }
            if let reason = model.refusal(of: pressed, for: command) { stop(); refusal = (command.id, reason) }
            else { assign(pressed, to: command) }
            return nil
        }
    }

    private func stop() {
        recording = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

enum ShortcutRefusal {
    case noModifier
    case command(KeyShortcut, ShellCommand)
    /// A standard item, such as Quit or Copy, that is not one of the app's commands.
    case menuItem(KeyShortcut, title: String)
}

extension AppModel {
    /// Saves a person's choice. Nil means "no shortcut"; the command's own default needs no entry.
    func setShortcut(_ shortcut: KeyShortcut?, for command: ShellCommand) {
        if shortcut == command.shortcut { settings.shortcuts[command.id] = nil }
        else { settings.shortcuts.updateValue(shortcut, forKey: command.id) }
    }

    /// Why a command cannot have these keys; nil when it can.
    func refusal(of shortcut: KeyShortcut, for command: ShellCommand) -> ShortcutRefusal? {
        guard shortcut.command || shortcut.option || shortcut.control else { return .noModifier }
        if let item = StandardItem.all.first(where: { $0.shortcut == shortcut }) {
            return .menuItem(shortcut, title: item.title.trimmingCharacters(in: .whitespaces))
        }
        let active = activeShortcuts
        return commands.first { $0.id != command.id && active[$0.id] == shortcut }.map { .command(shortcut, $0) }
    }
}

extension KeyShortcut {
    /// Nil for keys that have no name here, such as function keys and dead keys.
    init?(keyCode: UInt16, characters: String, flags: NSEvent.ModifierFlags) {
        let named: [UInt16: String] = [49: "space", 36: "return", 76: "return", 51: "delete", 53: "escape", 48: "tab",
                                       126: "up", 125: "down", 123: "left", 124: "right"]
        let key: String
        if let name = named[keyCode] { key = name }
        else if let scalar = characters.unicodeScalars.first, characters.count == 1,
                !CharacterSet.controlCharacters.contains(scalar), !(0xF700...0xF8FF).contains(scalar.value) { key = characters }
        else { return nil }
        self.init(key, command: flags.contains(.command), option: flags.contains(.option), control: flags.contains(.control), shift: flags.contains(.shift))
    }
}
