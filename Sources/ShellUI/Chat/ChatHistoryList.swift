import ShellCore
import SwiftUI

/// Every chat, newest first, with search, rename and delete. Used by the page and the pane.
struct ChatHistoryList: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowModel.self) private var window
    var onOpen: () -> Void = {}
    @State private var query = ""
    @State private var matches: Set<String>?
    @State private var renaming: ChatThread?
    @State private var newTitle = ""

    var body: some View {
        let chats = model.chat.threads.filter { matches?.contains($0.id) ?? true }
        VStack(spacing: 0) {
            TextField("Search chats", text: $query, prompt: Text("Search chats"))
                .textFieldStyle(.roundedBorder).labelsHidden()
                .padding(.horizontal, 12).padding(.vertical, 8)
            List(selection: selection) {
                ForEach(chats) { chat in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: chat.title).lineLimit(1)
                        HStack(spacing: 4) {
                            if model.chat.running.contains(chat.id) { Text("Working…") }
                            else { Text(chat.updatedAt, format: .relative(presentation: .named)) }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                    .tag(chat.id)
                    .contextMenu {
                        Button("Rename…") { newTitle = chat.title; renaming = chat }
                        Button("Delete", role: .destructive) { model.chat.delete(chat.id, in: window) }
                    }
                    .accessibilityAction(named: "Delete") { model.chat.delete(chat.id, in: window) }
                }
            }
            .scrollContentBackground(.hidden)
            .onDeleteCommand { if let id = window.threadID { model.chat.delete(id, in: window) } }
            .overlay {
                if chats.isEmpty {
                    if matches == nil { ContentUnavailableView("No chats yet", systemImage: "bubble.left.and.bubble.right") }
                    else { ContentUnavailableView.search(text: query) }
                }
            }
        }
        .task(id: query) {
            let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { matches = nil; return }
            guard (try? await Task.sleep(for: .milliseconds(150))) != nil else { return }
            let found = await model.chat.search(text)
            if !Task.isCancelled { matches = found }
        }
        .alert("Rename Chat", isPresented: Binding { renaming != nil } set: { if !$0 { renaming = nil } }, presenting: renaming) { chat in
            TextField("Title", text: $newTitle)
            Button("Rename") { model.chat.rename(chat.id, to: newTitle) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var selection: Binding<String?> {
        Binding { window.threadID } set: { id in
            guard let id else { return }
            window.threadID = id
            onOpen()
        }
    }
}
