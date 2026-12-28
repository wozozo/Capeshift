import SwiftUI

/// The content of the chat window: the chats at the side, and the selected one.
public struct ChatView: View {
    @ObservedObject private var library: ChatLibrary
    @ObservedObject private var assistant: Assistant
    private let actions: Actions
    @State private var deleting: Conversation?
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var query = ""
    @State private var choosing = false

    struct Actions {
        /// Applies the Markdown of an answer. A partial one is still arriving.
        let render: (_ text: String, _ partial: Bool) -> NSAttributedString
        let copy: (String) -> Void
        let settings: () -> Void
        /// Whether a deletion reaches other Macs.
        let syncs: () -> Bool
    }

    public init(
        _ library: ChatLibrary, _ assistant: Assistant,
        render: @escaping (_ text: String, _ partial: Bool) -> NSAttributedString, copy: @escaping (String) -> Void,
        settings: @escaping () -> Void, syncs: @escaping () -> Bool
    ) {
        self.library = library
        self.assistant = assistant
        actions = Actions(render: render, copy: copy, settings: settings, syncs: syncs)
    }

    public var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            sidebar.navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 340)
                .toolbar { if columns != .detailOnly { ToolbarItem { newChat } } }
        } detail: {
            detail
                .navigationTitle(title)
                .toolbar {
                    if columns == .detailOnly { ToolbarItem(placement: .navigation) { newChat } }
                    heading
                    ToolbarItem(placement: .primaryAction) { reasoning }
                }
        }
        .frame(minWidth: 640, minHeight: 420)
        .task { await assistant.refreshModels() }
        .confirmationDialog(
            "Delete this chat?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            presenting: deleting
        ) { chat in
            Button("Delete", role: .destructive) { library.delete(chat.id) }
        } message: { _ in
            Text(actions.syncs() ? "This also deletes it on your other Macs. This can’t be undone." : "This can’t be undone.")
        }
    }

    private var title: String { library.conversation(library.selected)?.title ?? "New Chat" }

    private var newChat: some View {
        Button("New Chat", systemImage: "square.and.pencil", action: library.newChat)
            .keyboardShortcut("n").help("New Chat (⌘N)")
    }

    private var sidebar: some View {
        let sections = chatSections(library.conversations.filter { $0.matches(query) })
        return List(selection: $library.selected) {
            ForEach(sections, id: \.title) { section in
                Section(section.title) {
                    ForEach(section.chats) { chat in
                        HStack {
                            Text(chat.title).lineLimit(1)
                            Spacer()
                            if library.running.contains(chat.id) { ProgressView().controlSize(.small) }
                        }
                        .tag(Optional(chat.id))
                        .contextMenu { Button("Delete Chat…", role: .destructive) { deleting = chat } }
                    }
                }
            }
        }
        .searchable(text: $query, placement: .sidebar, prompt: "Search chats")
        .onDeleteCommand { deleting = library.conversation(library.selected) }
        .overlay {
            if library.conversations.isEmpty {
                Text("No Chats").foregroundStyle(.secondary)
            } else if sections.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
    }

    /// The title with the model below it, where the window’s title would be. The window keeps its own for the Dock.
    @ToolbarContentBuilder private var heading: some ToolbarContent {
        let item = ToolbarItem(placement: .navigation) {
            Button { choosing = true } label: {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.headline).lineLimit(1)
                    Text(library.model(for: library.selected).name).font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: 360, alignment: .leading).fixedSize(horizontal: true, vertical: false)
                .contentShape(.rect)
            }
            .buttonStyle(.plain).help("Change Model").accessibilityHint("Change Model")
            .popover(isPresented: $choosing, arrowEdge: .bottom) {
                ChatModelList(
                    models: assistant.catalog, recent: library.recentModels, current: library.model(for: library.selected),
                    issue: assistant.catalogIssue
                ) {
                    library.choose($0, for: library.selected)
                    choosing = false
                }
            }
        }
        // The space keeps the other items at the right edge.
        if #available(macOS 26, *) {
            item.sharedBackgroundVisibility(.hidden)
            ToolbarSpacer(.flexible)
        } else {
            item
            ToolbarItem { Spacer() }
        }
    }

    private var reasoning: some View {
        Menu("Reasoning", systemImage: "slider.horizontal.3") {
            ReasoningPicker(choice: model, models: assistant.catalog).pickerStyle(.inline)
        }
        .menuIndicator(.hidden).help("Reasoning")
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
                }
                .font(.callout).padding(.horizontal, 12).padding(.vertical, 8)
                .background(.regularMaterial, in: .rect(cornerRadius: 10))
            }
            HStack(alignment: .bottom, spacing: 8) {
                Composer(text: draft, focus: library.focus, send: library.send)
                    .overlay(alignment: .topLeading) {
                        if draft.wrappedValue.isEmpty {
                            Text("Ask anything…").foregroundStyle(.secondary).padding(.leading, 9).padding(.top, 7)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                if running, let id = library.selected {
                    Button("Stop", systemImage: "stop.circle.fill") { library.stop(id) }
                        .keyboardShortcut(".").help("Stop (⌘.)").modifier(ComposerButton())
                } else {
                    Button("Send", systemImage: "arrow.up.circle.fill", action: library.send)
                        .disabled(draft.wrappedValue.allSatisfy(\.isWhitespace))
                        .help("Send (↩)").modifier(ComposerButton())
                }
            }
            .padding(.leading, 10).padding(.trailing, 8).padding(.vertical, 5)
            .modifier(ComposerShape())
        }
        .padding(.horizontal, 12).padding(.bottom, 12)
    }
}

private struct ComposerButton: ViewModifier {
    func body(content: Content) -> some View {
        content.labelStyle(.iconOnly).buttonStyle(.borderless).font(.system(size: 22)).frame(height: 30)
    }
}

/// A capsule for one line, which keeps its corners as it grows. It floats above the messages.
private struct ComposerShape: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 20)
        if #available(macOS 26, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content.background(.regularMaterial, in: shape).overlay { shape.strokeBorder(.separator) }
        }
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
