import AppKit
import ShellCore
import SwiftUI

/// Settings inside the main window: sections on the left, one grouped form on the right.
/// `settings/<section id>` opens a section directly.
public struct SettingsPage: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowModel.self) private var window

    public init() {}

    public var body: some View {
        let groups = SettingsSection.groups(for: model)
        let selected = SettingsSection.selected(in: groups, item: window.route.item)
        HStack(spacing: 0) {
            List(selection: Binding(get: { selected.id as String? }, set: { id in
                if let id, id != selected.id { window.go(Route("settings", item: id)) }
            })) {
                ForEach(groups, id: \.first?.id) { group in
                    Section {
                        ForEach(group) { section in
                            Label { Text(section.title) } icon: { Image(systemName: section.symbol) }.tag(section.id)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .frame(width: 190)
            .accessibilityLabel("Settings sections")
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                Text(selected.title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                    .padding([.top, .horizontal], 20)
                Form {
                    if let error = model.settings.saveError {
                        ProblemText(String(localized: "Your last change was not saved. \(error)"))
                    }
                    selected.content()
                }
                .formStyle(.grouped)
                .scrollContentBackground(.hidden)
            }
            // Each section starts at its top, with fresh state.
            .id(selected.id)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

extension SettingsSection {
    /// The shell's own sections, then the app's.
    static func groups(for model: AppModel) -> [[SettingsSection]] {
        var shell = [
            SettingsSection("general", title: "General", symbol: "gearshape") { GeneralSettings() },
            SettingsSection("shortcuts", title: "Shortcuts", symbol: "keyboard") { ShortcutSettings() },
            SettingsSection("ai", title: "AI", symbol: "sparkles") { AISettings() },
            SettingsSection("updates", title: "Updates", symbol: "arrow.triangle.2.circlepath") { UpdateSettings() },
            SettingsSection("permissions", title: "Permissions", symbol: "lock") { PermissionSettings() },
            SettingsSection("privacy", title: "Privacy", symbol: "hand.raised") { PrivacySettings() },
            SettingsSection("data", title: "Data", symbol: "internaldrive") { DataSettings() },
        ]
        if model.services.licence != nil {
            shell.append(SettingsSection("licence", title: "License", symbol: "checkmark.seal") { LicenceSettings() })
        }
        return [shell, model.configuration.settings].filter { !$0.isEmpty }
    }

    /// The section a route names; General when it names none or one that is not here, such as "appearance", which is part of General now.
    static func selected(in groups: [[SettingsSection]], item: String?) -> SettingsSection {
        groups.joined().first { $0.id == item } ?? groups[0][0]
    }
}

// MARK: - Shared small parts

/// What went wrong, next to the control that caused it.
struct ProblemText: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Label { Text(text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
            icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
            .font(.callout)
    }
}

/// A form row's title with a smaller line under it.
struct RowText: View {
    let title: Text
    let detail: Text?
    init(_ title: LocalizedStringKey, detail: LocalizedStringKey? = nil) {
        self.title = Text(title); self.detail = detail.map { Text($0) }
    }
    init(verbatim title: String, detail: String? = nil) {
        self.title = Text(verbatim: title); self.detail = detail.map { Text(verbatim: $0) }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            title
            if let detail { detail.font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

extension View {
    /// Runs when the view appears and each time the person comes back to the app, for facts that change outside it.
    func onAppActive(_ action: @escaping () async -> Void) -> some View {
        task { await action() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                Task { await action() }
            }
    }
}
