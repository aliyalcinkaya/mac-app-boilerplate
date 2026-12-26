/// A text from the editor. Markdown is what search, export and AI tools read and may change alone. The document, the editor's own JSON,
/// holds what Markdown cannot, such as the width of a column. It counts only as long as it still says the same as the Markdown.
public struct EditorText: Codable, Hashable, Sendable {
    public var markdown: String
    public var document: String?
    public init(_ markdown: String = "", document: String? = nil) { self.markdown = markdown; self.document = document }
}
