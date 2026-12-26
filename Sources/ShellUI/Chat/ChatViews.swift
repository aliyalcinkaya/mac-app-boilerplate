import AppKit
import ShellChatUI
import ShellCore
import SwiftUI

/// Chat in the right-hand pane. The clock button swaps the conversation for the list of chats.
public struct ChatPane: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowModel.self) private var window
    @State private var showsHistory = false
    @State private var focusRequest = 0
    public init() {}

    public var body: some View {
        VStack(spacing: 0) {
            ChatPaneHeader(title: showsHistory ? String(localized: "Chats") : model.chat.thread(window.threadID)?.title ?? String(localized: "Chat")) {
                Button(showsHistory ? "Back to Chat" : "Chat History", systemImage: showsHistory ? "xmark" : "clock.arrow.circlepath") {
                    showsHistory.toggle()
                }
                .help(showsHistory ? "Back to Chat" : "Chat History")
                NewChatButton { showsHistory = false; focusRequest += 1 }
            }
            .labelStyle(.iconOnly)
            Divider()
            if showsHistory { ChatHistoryList { showsHistory = false } } else { ChatConversation(focusRequest: focusRequest) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Chat")
    }
}

/// The same chats at full width, with the list beside them. `chat/<thread id>` opens that chat.
public struct ChatPage: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowModel.self) private var window
    @State private var focusRequest = 1
    public init() {}

    public var body: some View {
        HStack(spacing: 0) {
            ChatHistoryList().frame(width: 230)
            Divider()
            VStack(spacing: 0) {
                ChatPaneHeader(title: model.chat.thread(window.threadID)?.title ?? String(localized: "New Chat")) {
                    NewChatButton { focusRequest += 1 }
                }
                .labelStyle(.iconOnly)
                Divider()
                ChatConversation(focusRequest: focusRequest)
            }
        }
        // The visits, not the route: a link to the chat that was opened before must open it again.
        .onChange(of: window.visits, initial: true) {
            let route = window.route
            if route.page == "chat", let id = route.item, model.chat.thread(id) != nil { window.threadID = id }
        }
    }
}

private struct NewChatButton: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowModel.self) private var window
    let done: () -> Void
    var body: some View {
        Button("New Chat", systemImage: "square.and.pencil") { model.chat.newChat(in: window); done() }.help("New Chat")
    }
}

/// The transcript and the composer of the window's chat.
private struct ChatConversation: View {
    @Environment(AppModel.self) private var model
    @Environment(WindowModel.self) private var window
    @Environment(\.openURL) private var openURL
    /// Goes up when the composer should take the keyboard.
    let focusRequest: Int
    @FocusState private var typing: Bool
    @State private var isTargeted = false

    private var chat: ChatController { model.chat }

    var body: some View {
        Group {
            if chat.runtimes.isEmpty {
                ContentUnavailableView("No agent in this app", systemImage: "sparkles",
                                       description: Text("\(model.identity.name) was built without a chat agent."))
            } else if let id = window.threadID {
                conversation(id)
            } else {
                Color.clear
            }
        }
        .onChange(of: window.threadID, initial: true) { chat.open(in: window) }
        .onChange(of: focusRequest, initial: true) { if focusRequest > 0 { typing = true } }
        .task { await chat.refreshStatuses() }
        // The person may have installed or signed in to an agent in the meantime.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await chat.refreshStatuses() }
        }
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme?.lowercased() == model.identity.urlScheme.lowercased() else { return .systemAction }
            model.open(url)
            return .handled
        })
    }

    @ViewBuilder private func conversation(_ id: String) -> some View {
        let items = ChatItem.merge(chat.messages(in: id), chat.approvals(for: id))
        VStack(spacing: 0) {
            if items.isEmpty { welcome(id) } else { transcript(id, items) }
            VStack(alignment: .leading, spacing: 8) {
                runtimeNotice(id)
                if let problem = chat.problem {
                    Label { Text(verbatim: problem) } icon: { Image(systemName: "exclamationmark.triangle") }
                        .font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
                composer(id)
            }
            .padding(12)
            .frame(maxWidth: 752)
        }
        .frame(maxWidth: .infinity)
        .dropDestination(for: ChatDropItem.self) { items, _ in
            // Files together, so that what went wrong is said in one message.
            let files = items.flatMap { if case .files(let urls) = $0.drop { urls } else { [URL]() } }
            if !files.isEmpty { add(.files(files), to: id) }
            for item in items { if case .picture = item.drop { add(item.drop, to: id) } }
        }
        .dropConfiguration { _ in DropConfiguration(operation: .copy) }
        .onDropSessionUpdated { isTargeted = [.entering, .active].contains($0.phase) }
        .overlay { if isTargeted { RoundedRectangle(cornerRadius: 12).stroke(.tint, lineWidth: 3).padding(4).allowsHitTesting(false) } }
    }

    private func add(_ drop: ChatDrop, to id: String) {
        Task {
            let problems = await chat.add(drop, to: id)
            if !problems.isEmpty { window.toast = Toast(problems.joined(separator: "\n")) }
            typing = true
        }
    }

    // MARK: Transcript

    private func welcome(_ id: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Image(systemName: "sparkles").font(.title).foregroundStyle(.tint).accessibilityHidden(true)
                Text("Ask about anything in \(model.identity.name).").font(.title3.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                ForEach(model.configuration.chatSuggestions.map { String(localized: $0) }, id: \.self) { question in
                    // Stays in the composer when the agent is not ready.
                    Button { chat.setDraft(question, for: id); chat.sendDraft(in: id); typing = true } label: { Text(verbatim: question).multilineTextAlignment(.leading) }
                        .buttonStyle(.link)
                }
            }
            .padding(28)
            .frame(maxWidth: 752, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment)
    }

    private func transcript(_ id: String, _ items: [ChatItem]) -> some View {
        let running = chat.running.contains(id)
        let last = chat.messages(in: id).last
        return ChatTranscriptScrollView(threadID: id) {
            ForEach(items) { item in
                switch item {
                case .approval(let approval): ApprovalCard(approval: approval)
                case .message(let message): row(message, isLast: message.id == last?.id && !running)
                case .steps(let steps): ChatSteps(steps: steps, running: chat.runningTools)
                }
            }
            if running, last?.role != .assistant {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Thinking…").foregroundStyle(.secondary) }
                    .accessibilityElement(children: .combine)
            } else if !running, last?.role == .user || last?.role == .tool {
                HStack(spacing: 8) {
                    Text("Stopped before a reply.").foregroundStyle(.secondary)
                    Button("Try Again") { chat.retry(id) }
                }
            }
        }
        .onChange(of: running) { _, now in
            if !now { AccessibilityNotification.Announcement(String(localized: "The reply is finished.")).post() }
        }
    }

    @ViewBuilder private func row(_ message: ChatMessage, isLast: Bool) -> some View {
        switch message.role {
        case .user:
            VStack(alignment: .trailing, spacing: 6) {
                // Three in a row fit the narrowest pane.
                ForEach(Array(stride(from: 0, to: message.attachments.count, by: 3)), id: \.self) { i in
                    ChatAttachmentRow(attachments: Array(message.attachments[i..<min(i + 3, message.attachments.count)]), contents: chat.contents)
                }
                if !message.text.isEmpty { ChatUserBubble(text: message.text) }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        case .assistant:
            VStack(alignment: .leading, spacing: 9) {
                ChatMarkdownView(text: message.text, linkSchemes: ["http", "https", "mailto", model.identity.urlScheme.lowercased()]).equatable()
                HStack(spacing: 10) {
                    Button("Copy Reply", systemImage: "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(message.text, forType: .string)
                        window.toast = Toast(String(localized: "Copied"))
                    }
                    .help("Copy Reply")
                    if isLast {
                        Button("Try Again", systemImage: "arrow.clockwise") { chat.retry(message.threadID) }.help("Ask again and replace this reply")
                    }
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary)
            }
        case .tool:
            ChatStep(message: message, isRunning: chat.runningTools.contains(message.id))
        case .error:
            ChatDecisionCard(pending: false) {
                Label { Text(verbatim: message.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                    icon: { Image(systemName: "exclamationmark.triangle").foregroundStyle(.red) }
                if isLast {
                    switch message.errorKind {
                    case .signInExpired, .unavailable: aiSettingsButton
                    default: Button("Try Again") { chat.retry(message.threadID) }
                    }
                }
            }
        }
    }

    private var aiSettingsButton: some View {
        Button("Open AI Settings") { window.go(Route("settings", item: "ai")) }
    }

    // MARK: Composer

    @ViewBuilder private func runtimeNotice(_ id: String) -> some View {
        if let runtime = chat.runtime(for: id) {
            switch chat.statuses[runtime.id] {
            case .notInstalled: notice(Text("\(runtime.name) is not installed on this Mac."))
            case .needsSetup(let what): notice(Text(verbatim: "\(runtime.name): \(what)"))
            case .unavailable(let reason, let settings): notice(Text(verbatim: reason), settings: settings)
            case .ready, nil:
                if chat.cannotSeePictures(id) {
                    Label("\(runtime.name) cannot look at pictures. Remove them or choose another agent.", systemImage: "info.circle")
                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func notice(_ text: Text, settings: URL? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Label { text.fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "info.circle") }
            Spacer(minLength: 8)
            if let settings { SystemSettingsButton(url: settings) } else { aiSettingsButton }
        }
        .font(.callout)
    }

    private func composer(_ id: String) -> some View {
        let running = chat.running.contains(id), files = chat.files(for: id)
        return ChatComposerContainer {
            if !files.isEmpty {
                ScrollView(.horizontal) {
                    ChatAttachmentRow(attachments: files.map(\.attachment), contents: { file in files.first { $0.id == file.id }?.data }) { chat.removeFile($0.id, from: id) }
                        .padding([.top, .trailing], 6)
                }
                .scrollIndicators(.never)
            }
            TextField("Message", text: Binding { chat.draft(for: id) } set: { chat.setDraft($0, for: id) },
                      prompt: Text("Ask anything"), axis: .vertical)
                .labelsHidden().textFieldStyle(.plain).lineLimit(1...8).focused($typing)
                .onSubmit { chat.sendDraft(in: id); typing = true }
                .onKeyPress(.escape) {
                    guard running else { return .ignored }
                    chat.stop(id)
                    return .handled
                }
                .onPasteFiles(isEnabled: typing) { add($0, to: id) }
        } controls: {
            HStack(spacing: 8) {
                AddFilesMenu { add($0, to: id) }
                Picker("Agent", selection: Binding { chat.runtime(for: id)?.id ?? "" } set: { chat.choose($0, for: id) }) {
                    ForEach(chat.runtimes, id: \.id) { runtime in Text(pickerTitle(runtime)).tag(runtime.id) }
                }
                .labelsHidden().pickerStyle(.menu).buttonStyle(.borderless).controlSize(.small).fixedSize()
                .disabled(running)
                .help("The agent that answers")
                if let runtime = chat.runtime(for: id), let models = chat.models[runtime.id], !models.isEmpty {
                    Picker("Model", selection: Binding { chat.model(for: runtime.id) } set: { chat.chooseModel($0, for: runtime.id) }) {
                        Text("Default model").tag(String?.none)
                        ForEach(models) { Text(verbatim: $0.name).tag(String?.some($0.id)) }
                    }
                    .labelsHidden().pickerStyle(.menu).buttonStyle(.borderless).controlSize(.small)
                    .disabled(running)
                    .help("The model \(runtime.name) answers with")
                }
                Spacer(minLength: 0)
                if let dictation = model.services.dictation {
                    // Another chat has another text, so dictation ends there.
                    DictationButton(service: dictation, text: Binding { chat.draft(for: id) } set: { chat.setDraft($0, for: id) }).id(id)
                }
                Button { if running { chat.stop(id) } else { chat.sendDraft(in: id) } } label: {
                    ChatComposerActionGlyph(running: running, enabled: chat.canSend(id))
                }
                .buttonStyle(.plain)
                .disabled(!running && !chat.canSend(id))
                .accessibilityLabel(running ? Text("Stop") : Text("Send"))
                .help(running ? "Stop" : "Send")
            }
        }
    }

    private func pickerTitle(_ runtime: any AgentRuntime) -> String {
        switch chat.statuses[runtime.id] {
        case .notInstalled: String(localized: "\(runtime.name) (not installed)")
        case .needsSetup: String(localized: "\(runtime.name) (needs setup)")
        case .unavailable: String(localized: "\(runtime.name) (not available)")
        case .ready, nil: runtime.name
        }
    }
}

/// Messages and approval cards in the order they came. Tools used one after another are one item.
enum ChatItem: Identifiable, Equatable {
    case message(ChatMessage), approval(Approval), steps([ChatMessage])
    var id: String { switch self { case .message(let m): m.id; case .approval(let a): a.id; case .steps(let all): all[0].id } }
    private var date: Date { switch self { case .message(let m): m.createdAt; case .approval(let a): a.createdAt; case .steps(let all): all[0].createdAt } }

    static func merge(_ messages: [ChatMessage], _ approvals: [Approval]) -> [ChatItem] {
        var items = messages.map(ChatItem.message)
        for approval in approvals {
            let item = ChatItem.approval(approval)
            items.insert(item, at: (items.lastIndex { $0.date <= item.date } ?? -1) + 1)
        }
        return items.reduce(into: []) { folded, item in
            if case .message(let step) = item, step.role == .tool {
                switch folded.last {
                case .message(let before) where before.role == .tool: folded[folded.count - 1] = .steps([before, step]); return
                case .steps(let before): folded[folded.count - 1] = .steps(before + [step]); return
                default: break
                }
            }
            folded.append(item)
        }
    }
}
