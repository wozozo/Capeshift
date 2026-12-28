import SwiftUI

/// The content of the chat window: the chats at the side, and the selected one.
public struct ChatView: View {
    @ObservedObject private var library: ChatLibrary
    @ObservedObject private var assistant: Assistant
    private let actions: Actions
    @State private var deleting: Conversation?

    struct Actions {
        /// Applies the Markdown of an answer. A partial one is still arriving.
        let render: (_ text: String, _ partial: Bool) -> NSAttributedString
        let copy: (String) -> Void
        let settings: () -> Void
    }

    public init(
        _ library: ChatLibrary, _ assistant: Assistant,
        render: @escaping (_ text: String, _ partial: Bool) -> NSAttributedString, copy: @escaping (String) -> Void,
        settings: @escaping () -> Void
    ) {
        self.library = library
        self.assistant = assistant
        actions = Actions(render: render, copy: copy, settings: settings)
    }

    public var body: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 180, ideal: 220, max: 320)
        } detail: {
            detail
                .navigationTitle(library.conversation(library.selected)?.title ?? "New Chat")
                .toolbar {
                    ToolbarItem(placement: .navigation) {
                        Button("New Chat", systemImage: "square.and.pencil", action: library.newChat)
                            .keyboardShortcut("n").help("New Chat (⌘N)")
                    }
                    ToolbarItem(placement: .primaryAction) { modelMenu }
                }
        }
        .frame(minWidth: 640, minHeight: 420)
        .task { await assistant.refreshModels() }
        .confirmationDialog(
            "Delete this chat?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { chat in
            Button("Delete", role: .destructive) { library.delete(chat.id) }
        } message: { _ in Text("This can’t be undone.") }
    }

    private var sidebar: some View {
        List(selection: $library.selected) {
            ForEach(library.conversations) { chat in
                HStack {
                    Text(chat.title).lineLimit(1)
                    Spacer()
                    if library.running.contains(chat.id) { ProgressView().controlSize(.small) }
                }
                .tag(Optional(chat.id))
                .contextMenu { Button("Delete Chat…", role: .destructive) { deleting = chat } }
            }
        }
        .onDeleteCommand { deleting = library.conversation(library.selected) }
        .overlay {
            if library.conversations.isEmpty { Text("No Chats").foregroundStyle(.secondary) }
        }
    }

    private var modelMenu: some View {
        let choice = model
        return Menu {
            ModelOptions(choice: choice, standard: nil, models: assistant.catalog).pickerStyle(.inline)
        } label: {
            Text(choice.wrappedValue?.summary ?? "Model")
        }
        .help("Model and reasoning for the next message")
    }

    private var model: Binding<ModelChoice?> {
        Binding(
            get: { library.model(for: library.selected) },
            set: { if let choice = $0 { library.choose(choice, for: library.selected) } })
    }

    private var detail: some View {
        Group {
            if let chat = library.conversation(library.selected) {
                transcript(chat).id(chat.id)
            } else {
                ContentUnavailableView {
                    Label("New Chat", systemImage: "bubble.left.and.bubble.right")
                } description: {
                    Text(
                        "Messages go to \(library.model(for: nil).name) through OpenCode Go. Each message sends the whole chat."
                    )
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) { composer }
    }

    private func transcript(_ chat: Conversation) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    ForEach(chat.turns) { turn in
                        let last = turn.id == chat.turns.last?.id
                        TurnView(
                            turn: turn, retries: last && turn.state != .running && turn.state != .done, actions: actions
                        ) { library.retry(chat.id) }
                        .equatable()
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .frame(maxWidth: 720).frame(maxWidth: .infinity)
                .padding(.horizontal, 24).padding(.top, 20)
            }
            .modifier(KeepsEnd())
            // The user may have scrolled up before asking.
            .onChange(of: chat.turns.count) { proxy.scrollTo("end", anchor: .bottom) }
        }
    }

    private var composer: some View {
        let running = library.selected.map(library.running.contains) ?? false
        let draft = Binding(
            get: { library.drafts[library.selected] ?? "" }, set: { library.drafts[library.selected] = $0 })
        return VStack(alignment: .leading, spacing: 8) {
            if let issue = library.issue {
                HStack {
                    Label(issue, systemImage: "exclamationmark.triangle").textSelection(.enabled)
                    if (try? assistant.hasKey()) != true { Button("Open Settings", action: actions.settings) }
                }.font(.callout)
            }
            HStack(alignment: .bottom, spacing: 8) {
                Composer(text: draft, focus: library.focus, send: library.send)
                    .overlay(alignment: .topLeading) {
                        if draft.wrappedValue.isEmpty {
                            Text("Message").foregroundStyle(.tertiary).padding(.leading, 9).padding(.top, 7)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                    .background(.background, in: .rect(cornerRadius: 8))
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.separator) }
                if running, let id = library.selected {
                    Button("Stop", systemImage: "stop.circle.fill") { library.stop(id) }
                        .keyboardShortcut(".").help("Stop (⌘.)").modifier(ComposerButton())
                } else {
                    Button("Send", systemImage: "arrow.up.circle.fill", action: library.send)
                        .disabled(draft.wrappedValue.allSatisfy(\.isWhitespace))
                        .help("Send (↩)").modifier(ComposerButton())
                }
            }
            if let note = retentionNote(assistant.catalog?.first { $0.id == model.wrappedValue?.id }) {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: 720).frame(maxWidth: .infinity)
        .padding(.horizontal, 24).padding(.vertical, 12)
        .background(.bar)
    }
}

private struct ComposerButton: ViewModifier {
    func body(content: Content) -> some View {
        content.labelStyle(.iconOnly).buttonStyle(.borderless).font(.system(size: 22)).frame(height: 30)
    }
}

/// Follows an answer that is arriving while the end is visible.
private struct KeepsEnd: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.defaultScrollAnchor(.bottom).defaultScrollAnchor(.top, for: .alignment)
        } else {
            content.defaultScrollAnchor(.bottom)
        }
    }
}

/// Equal turns look the same, so that only the answer that is arriving is laid out again.
private struct TurnView: View, Equatable {
    let turn: ChatTurn
    let retries: Bool
    let actions: ChatView.Actions
    let retry: () -> Void

    nonisolated static func == (old: TurnView, new: TurnView) -> Bool {
        old.turn == new.turn && old.retries == new.retries
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let command = turn.command {
                VStack(alignment: .leading, spacing: 6) {
                    Text(command).font(.headline)
                    if let source = turn.source {
                        DisclosureGroup("Original Text") { SourceText(text: source).frame(height: 220) }
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Text(turn.text).textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.quaternary, in: .rect(cornerRadius: 12))
                    .padding(.leading, 60).frame(maxWidth: .infinity, alignment: .trailing)
            }
            if !turn.answer.isEmpty { MessageText(text: actions.render(turn.answer, turn.state != .done)) }
            switch turn.state {
            case .running: if turn.answer.isEmpty { ProgressView().controlSize(.small) }
            case .done:
                Button("Copy", systemImage: "doc.on.doc") { actions.copy(turn.answer) }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
            case .failed, .stopped:
                HStack {
                    Label(turn.problem ?? "No answer.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary).textSelection(.enabled)
                    if retries { Button("Try Again", action: retry) }
                }
            }
        }
    }
}
