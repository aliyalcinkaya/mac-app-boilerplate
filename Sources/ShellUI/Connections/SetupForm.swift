import ShellCore
import SwiftUI

/// The questions of a connector, each with the standard control for its kind.
struct SetupForm: View {
    let fields: [ConnectorField]
    @Binding var answers: [String: String]
    /// False when a saved secret may stay as it is.
    let isNew: Bool

    var body: some View {
        // Scrolls only when the questions don't fit.
        ViewThatFits(in: .vertical) {
            form
            ScrollView { form.padding(.trailing, 12) }
        }
        .frame(maxHeight: 400)
    }

    private var form: some View {
        Form {
            ForEach(fields) { field in
                FieldControl(field: field, answer: answer(field), isNew: isNew)
                if !field.help.isEmpty {
                    Text(verbatim: field.help).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        .padding(.bottom, 6)
                }
            }
        }
    }

    private func answer(_ field: ConnectorField) -> Binding<String> {
        Binding { answers[field.key] ?? field.defaultValue ?? "" } set: { answers[field.key] = $0 }
    }
}

private struct FieldControl: View {
    let field: ConnectorField
    @Binding var answer: String
    let isNew: Bool
    @State private var typesOther = false

    private var label: Text { field.isRequired || field.kind == .toggle || field.defaultValue?.isEmpty == false ? Text(verbatim: field.label) : Text("\(field.label) (optional)") }

    var body: some View {
        switch field.kind {
        case .text: TextField(text: $answer, prompt: prompt) { label }
        case .secret: SecureField(text: $answer, prompt: isNew ? prompt : Text("Leave empty to keep it")) { label }
        case .toggle: Toggle(isOn: Binding { answer == "true" } set: { answer = $0 ? "true" : "false" }) { label }
        case .date: date
        case .choice: choice
        case .timeZone:
            Picker(selection: $answer) {
                if answer.isEmpty { Text("Choose…").tag("") }
                ForEach(Self.zones(with: answer), id: \.self) { Text(verbatim: $0.replacing("_", with: " ")).tag($0) }
            } label: { label }
        case .list:
            if field.options.isEmpty { TextField(text: $answer, prompt: prompt ?? Text("With commas between")) { label } } else { list }
        }
    }

    private var prompt: Text? { field.placeholder.isEmpty ? nil : Text(verbatim: field.placeholder) }

    @ViewBuilder private var date: some View {
        if let day = Day.date(answer) {
            LabeledContent {
                HStack {
                    DatePicker("Date", selection: Binding { day } set: { answer = Day.text($0) }, displayedComponents: .date).labelsHidden().accessibilityLabel(label)
                    if field.defaultValue == nil && !field.isRequired { Button("Clear") { answer = "" } }
                }
            } label: { label }
        } else {
            LabeledContent { Button("Choose a Date") { answer = Day.text(.now) } } label: { label }
        }
    }

    @ViewBuilder private var choice: some View {
        let isListed = field.options.contains { $0.value == answer }, other = "\u{0}other"
        let asksOther = field.allowsOther && (typesOther || (!answer.isEmpty && !isListed))
        Picker(selection: Binding { asksOther ? other : answer } set: { typesOther = $0 == other; answer = typesOther ? "" : $0 }) {
            if !asksOther && !isListed || !field.isRequired && field.defaultValue == nil { Text(field.isRequired ? "Choose…" : "None").tag("") }
            ForEach(field.options, id: \.value) { Text(verbatim: $0.label).tag($0.value) }
            if field.allowsOther { Text("Other…").tag(other) }
        } label: { label }
        if asksOther { TextField(text: $answer, prompt: prompt) { Text("Other answer") } }
    }

    private var list: some View {
        let chosen = Set(answer.split(separator: ",").map(String.init))
        return DisclosureGroup {
            VStack(alignment: .leading, spacing: 4) {
                Button("Choose All") { answer = field.options.map(\.value).joined(separator: ",") }.buttonStyle(.link).disabled(chosen.count == field.options.count)
                ForEach(field.options, id: \.value) { option in
                    Toggle(isOn: Binding { chosen.contains(option.value) } set: { isOn in
                        answer = field.options.map(\.value).filter { $0 == option.value ? isOn : chosen.contains($0) }.joined(separator: ",")
                    }) { Text(verbatim: option.label) }
                    // Nothing chosen would mean the standard choice again.
                    .disabled(chosen == [option.value])
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: { Text("\(field.label): \(chosen.count) of \(field.options.count)") }
    }

    private static func zones(with answer: String) -> [String] {
        let known = TimeZone.knownTimeZoneIdentifiers
        return answer.isEmpty || known.contains(answer) ? known : [answer] + known
    }
}

/// A day as `YYYY-MM-DD`, in the person's own calendar day.
enum Day {
    private static var calendar: Calendar { Calendar(identifier: .gregorian) }
    static func date(_ text: String) -> Date? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
    static func text(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
