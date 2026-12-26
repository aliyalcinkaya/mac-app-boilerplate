import ShellCore
import SwiftUI

/// One number with its name and a line of context.
public struct StatTile: View {
    private let title: LocalizedStringResource
    private let value: String
    private let detail: String?
    public init(_ title: LocalizedStringResource, value: String, detail: String? = nil) { self.title = title; self.value = value; self.detail = detail }

    public var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).foregroundStyle(.secondary)
                Text(verbatim: value).font(.title.weight(.semibold)).contentTransition(.numericText()).lineLimit(1).minimumScaleFactor(0.6)
                // An empty line keeps tiles in a row the same height.
                Text(verbatim: detail ?? " ").font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A small hint, shown until the person closes it once.
public struct TipCard: View {
    @Environment(AppModel.self) private var model
    private let id: String
    private let text: LocalizedStringResource
    /// `id` stays the same between versions, so a closed tip stays closed. The text may hold Markdown.
    public init(_ id: String, _ text: LocalizedStringResource) { self.id = id; self.text = text }

    public var body: some View {
        if !model.settings.dismissedTips.contains(id) {
            GroupBox {
                HStack {
                    Label { Text(text) } icon: { Image(systemName: "lightbulb").foregroundStyle(.tint) }
                    Spacer()
                    Button("Dismiss tip", systemImage: "xmark") { model.settings.dismissedTips.insert(id) }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).help("Dismiss tip")
                }
                .padding(4)
            }
        }
    }
}

/// The app's setup tasks. Each ticks itself when it is done, or by a click; the card goes away when the person closes it.
public struct FirstStepsList: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowModel.self) private var window
    static let tipID = "first-steps"
    public init() {}

    public var body: some View {
        let steps = model.configuration.firstSteps
        if !steps.isEmpty, !model.settings.dismissedTips.contains(Self.tipID) {
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("First steps").font(.headline).accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button("Hide first steps", systemImage: "xmark") { model.settings.dismissedTips.insert(Self.tipID) }
                            .labelStyle(.iconOnly).buttonStyle(.borderless).help("Hide first steps")
                    }
                    ForEach(steps) { row($0) }
                    if steps.allSatisfy(isDone) { Text("All done.").foregroundStyle(.secondary) }
                }
                .padding(8)
            }
        }
    }

    private func isDone(_ step: FirstStep) -> Bool { model.settings.finishedSteps.contains(step.id) || step.isDone(model) }

    private func row(_ step: FirstStep) -> some View {
        let isDone = isDone(step)
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Toggle(isOn: Binding(get: { isDone }, set: { on in
                if on { model.settings.finishedSteps.insert(step.id) } else { model.settings.finishedSteps.remove(step.id) }
            })) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(step.title).strikethrough(isDone).foregroundStyle(isDone ? .secondary : .primary)
                    if !isDone { Text(step.detail).font(.callout).foregroundStyle(.secondary) }
                }
            }
            .toggleStyle(.checkbox)
            // What the app sees as done can't be unticked.
            .disabled(step.isDone(model))
            Spacer(minLength: 8)
            if !isDone { Button("Start") { step.action(model, window) }.controlSize(.small).accessibilityLabel(Text("Start: \(step.title)")) }
        }
    }
}
