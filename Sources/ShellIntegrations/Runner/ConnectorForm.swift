import Foundation
import ShellCore

/// The answers of a setup form as one text, so they are kept in the Keychain like any other key.
public enum ConnectorForm {
    /// `accessToken` is the browser sign-in's, for a connector that has one.
    public static func token(_ answers: [String: String], accessToken: String? = nil) -> String {
        var fields: [String: Value] = ["answers": .object(answers.mapValues(Value.string))]
        if let accessToken { fields["access_token"] = .string(accessToken) }
        return Value.object(fields).json
    }

    static func read(_ token: String) -> (answers: [String: String], accessToken: String?)? {
        guard let value = Value(json: Data(token.utf8)), let answers = value["answers"].fields else { return nil }
        return (answers.compactMapValues(\.text), value["access_token"].text)
    }
}

/// The answers a sync runs with, and what must never be shown.
struct Settings: Sendable {
    static let tables = "tables_to_read"
    var config: [String: Value] = [:], secrets: [String: Value] = [:]
    var tables: Set<String>?
    /// The answers, with a default as the file writes it: “30 days ago” is another day tomorrow, but still the same answer.
    var given: [String: Value] { config.merging(defaults) { $1 } }
    private var defaults: [String: Value] = [:]
    var accessToken: String?

    /// Everything `Redactor` hides.
    var hidden: [String] { secrets.values.compactMap(\.text) + [accessToken].compactMap(\.self) }

    init(_ file: ConnectorFile, token: String, now: Date, templates: Templates) throws {
        var answers: [String: String]
        if let form = ConnectorForm.read(token) { answers = form.answers; accessToken = form.accessToken }
        else if file.auth.type == .oauth { answers = [:]; accessToken = token }
        else if let only = file.fields.singleQuestion { answers = [only.key: token] }
        else { answers = [:] }
        for field in file.fields {
            var answer = answers[field.key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if answer.isEmpty, let standard = field.default { defaults[field.key] = field.kind == .secret ? nil : .string(standard); answer = try templates.render(standard, ["now": .string(Moment.rfc3339(now))]) }
            guard !answer.isEmpty else {
                if field.required != false { throw ShellError(.invalid, String(localized: "Fill in “\(field.shownLabel)”.")) }
                if field.kind != .secret { config[field.key] = field.kind == .toggle ? .bool(false) : field.kind == .list ? .array([]) : .string("") }
                continue
            }
            try field.check(answer)
            switch field.kind {
            case .secret: secrets[field.key] = .string(answer)
            case .toggle: config[field.key] = .bool(answer == "true")
            case .list: config[field.key] = .array(Self.list(answer).map(Value.string))
            default: config[field.key] = .string(answer)
            }
        }
        if let chosen = answers[Self.tables].map(Self.list), !chosen.isEmpty { tables = Set(chosen) }
        if file.auth.type == .oauth, accessToken?.isEmpty ?? true { throw ShellError(.signInExpired, String(localized: "Sign in to \(file.name) first.")) }
    }

    static func list(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.split(whereSeparator: { $0 == "," || $0 == "\n" }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}

extension [ConnectorFile.Field] {
    /// The one question that needs an answer, when there is only one.
    var singleQuestion: ConnectorFile.Field? { let needed = filter { $0.required != false }; return needed.count == 1 ? needed[0] : nil }
}

extension ConnectorFile.Field {
    var shownLabel: String { translated(label) }

    func check(_ answer: String) throws {
        let isValid = switch kind {
        case .date: Moment.parse(answer) != nil && answer.count == 10
        case .timeZone: TimeZone(identifier: answer) != nil
        case .toggle: ["true", "false"].contains(answer)
        case .choice: allowCustom == true || (options ?? []).contains { $0.value == answer }
        default: true
        }
        guard isValid, answer.utf8.count <= 20_000, !answer.contains(where: { $0.isNewline && kind != .secret && kind != .list }) else {
            throw ShellError(.invalid, String(localized: "“\(shownLabel)” has an answer that does not fit."))
        }
        if let rule, (rule.digits == true && !answer.allSatisfy { $0.isASCII && $0.isNumber }) || rule.length.map({ answer.count != $0 }) ?? false {
            throw ShellError(.invalid, translated(rule.message))
        }
    }
}

/// Texts in connector files are looked up in the app's translations like any other.
func translated(_ text: String) -> String { String(localized: String.LocalizationValue(stringLiteral: text)) }
