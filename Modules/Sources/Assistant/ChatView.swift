import SwiftUI

/// Changes the size of the text in chats, in percent.
func zoomed(_ percent: Int, by change: Int) -> Int { min(max(percent + change, 70), 200) }

/// The content of the chat window: the chats at the side, and the selected one.
public struct ChatView: View {
    @ObservedObject private var library: ChatLibrary
    @ObservedObject private var assistant: Assistant
    private let actions: Actions
    @State private var deleting: Conversation?
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var query = ""
    @State private var choosing = false
    @State private var showsSettings = false
    @AppStorage("chatZoom") private var zoom = 100
    /// Counts the changes of the zoom, so that each one shows the notice again.
    @State private var zooms = 0
    @State private var zoomNotice = false
    /// The question that the composer answers. It follows a new question only after a pause in typing.
    @State private var answering: ChatQuestion.ID?
    @State private var highlighted = 0
    @State private var composing = false

    /// Changes with each key, so that the pause starts again.
    private struct TypingPause: Equatable {
        let question: ChatQuestion.ID?
        let draft: String
        let composing: Bool
    }

    struct Actions {
        /// Applies the Markdown of an answer. A partial one is still arriving.
        let render: (_ text: String, _ partial: Bool, _ scale: CGFloat) -> NSAttributedString
        let copy: (String) -> Void
        let settings: () -> Void
        /// Whether a deletion reaches other Macs.
        let syncs: () -> Bool
    }

    public init(
        _ library: ChatLibrary, _ assistant: Assistant,
        render: @escaping (_ text: String, _ partial: Bool, _ scale: CGFloat) -> NSAttributedString,
        copy: @escaping (String) -> Void, settings: @escaping () -> Void, syncs: @escaping () -> Bool
    ) {
        self.library = library
        self.assistant = assistant
        actions = Actions(render: render, copy: copy, settings: settings, syncs: syncs)
    }

    public var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            sidebar
                // The system puts its button at the right edge of an open sidebar. This one stays where it is when closed.
                .toolbar(removing: columns == .detailOnly ? nil : .sidebarToggle)
                .toolbar {
                    if columns != .detailOnly {
                        ToolbarItem { hideSidebar }
                        space
                        ToolbarItem { newChat }
                    }
                }
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 340)
        } detail: {
            detail
                .navigationTitle(title)
                .toolbar {
                    if columns == .detailOnly { ToolbarItem(placement: .navigation) { newChat } }
                    heading
                    if !showsSettings {
                        ToolbarItem(placement: .primaryAction) {
                            Button("Chat Settings", systemImage: "slider.horizontal.3") { showsSettings = true }
                                .help("Chat Settings")
                        }
                    }
                }
        }
        // Around the split view, the settings reach the top of the window.
        .inspector(isPresented: $showsSettings) { settings }
        .frame(minWidth: 640, minHeight: 420)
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

    private var hideSidebar: some View {
        Button("Hide Sidebar", systemImage: "sidebar.left") { withAnimation { columns = .detailOnly } }
            .help("Hide Sidebar")
    }

    /// Pushes the items after it to the right edge.
    @ToolbarContentBuilder private var space: some ToolbarContent {
        if #available(macOS 26, *) { ToolbarSpacer(.flexible) } else { ToolbarItem { Spacer() } }
    }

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
                            if library.questions[chat.id] != nil {
                                Image(systemName: "questionmark.bubble").foregroundStyle(.tint)
                                    .help("Waiting for your answer").accessibilityLabel("Waiting for your answer")
                            } else if library.running.contains(chat.id) { ProgressView().controlSize(.small) }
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
                ChatModelPicker(library: library, assistant: assistant) { choosing = false }
            }
        }
        if #available(macOS 26, *) { item.sharedBackgroundVisibility(.hidden) } else { item }
        space
    }

    private var settings: some View {
        ChatSettings(library: library, assistant: assistant, zoom: zoom, changeZoom: changeZoom)
            .toolbar {
                if showsSettings {
                    space
                    settingsTitle
                    space
                    ToolbarItem {
                        Button("Close Chat Settings", systemImage: "xmark") { showsSettings = false }
                            .help("Close Chat Settings")
                    }
                }
            }
            .inspectorColumnWidth(min: 230, ideal: 256, max: 340)
    }

    @ToolbarContentBuilder private var settingsTitle: some ToolbarContent {
        let item = ToolbarItem {
            Text("Chat Settings").foregroundStyle(.secondary).fixedSize().accessibilityAddTraits(.isHeader)
        }
        if #available(macOS 26, *) { item.sharedBackgroundVisibility(.hidden) } else { item }
    }

    /// Works whether the settings are open or not.
    private var zoomKeys: some View {
        Group {
            Button("Zoom In") { changeZoom(to: zoomed(zoom, by: 5)) }.keyboardShortcut("+")
            Button("Zoom Out") { changeZoom(to: zoomed(zoom, by: -5)) }.keyboardShortcut("-")
            Button("Actual Size") { changeZoom(to: 100) }.keyboardShortcut("0")
            // The key of + without Shift, as in browsers.
            Button("Zoom In") { changeZoom(to: zoomed(zoom, by: 5)) }.keyboardShortcut("=")
        }
        .opacity(0).allowsHitTesting(false).accessibilityHidden(true)
    }

    private var scale: CGFloat { CGFloat(zoomed(zoom, by: 0)) / 100 }

    private func changeZoom(to percent: Int) {
        zoom = percent
        zooms += 1
        AccessibilityNotification.Announcement("Zoomed to \(percent)%").post()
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
        .overlay(alignment: .top) {
            if zoomNotice {
                Text("Zoomed to \(zoom)%").padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: .capsule).overlay { Capsule().strokeBorder(.separator) }
                    .padding(.top, 8).allowsHitTesting(false).transition(.opacity)
            }
        }
        .animation(.default, value: zoomNotice)
        .background { zoomKeys }
        .task(id: zooms) {
            guard zooms > 0 else { return }
            zoomNotice = true
            // The next change cancels this and keeps the notice.
            do { try await Task.sleep(for: .seconds(1.5)) } catch { return }
            zoomNotice = false
        }
    }

    private func transcript(_ chat: Conversation) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    ForEach(chat.turns) { turn in
                        let last = turn.id == chat.turns.last?.id
                        TurnView(
                            turn: turn, retries: last && turn.state != .running && turn.state != .done, scale: scale,
                            actions: actions
                        ) { library.retry(chat.id) }
                        .equatable()
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .frame(maxWidth: 720 * scale).frame(maxWidth: .infinity)
                .padding(.horizontal, 20).padding(.top, 20)
            }
            .modifier(KeepsEnd())
            // The user may have scrolled up before asking.
            .onChange(of: chat.turns.count) { proxy.scrollTo("end", anchor: .bottom) }
        }
    }

    private var composer: some View {
        let running = library.selected.map(library.running.contains) ?? false
        let question = library.selected.flatMap { library.questions[$0] }
        let answers = question != nil && answering == question?.id
        let draft = answers ? reply : Binding(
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
            if let question {
                QuestionCard(
                    question: question, highlighted: answers && draft.wrappedValue.isEmpty ? highlighted : nil, scale: scale,
                    choose: { answer(question, with: $0) }, dismiss: { answer(question, with: nil) }
                )
                .modifier(ComposerShape())
            }
            HStack(alignment: .bottom, spacing: 8) {
                Composer(
                    text: draft, focus: library.focus, scale: scale, composing: $composing,
                    options: question?.options.count ?? 0,
                    answerKey: answers ? { key in if let question { press(key, for: question) } } : nil,
                    send: library.send)
                    .overlay(alignment: .topLeading) {
                        if draft.wrappedValue.isEmpty {
                            Text(answers ? "Type your answer…" : "Ask anything…").font(.system(size: 13 * scale)).foregroundStyle(.secondary).padding(.leading, 9).padding(.top, 7)
                                .allowsHitTesting(false).accessibilityHidden(true)
                        }
                    }
                if answers, let question, let id = library.selected {
                    Button("Dismiss") { answer(question, with: nil) }.buttonStyle(.borderless).help("Dismiss (Esc)")
                        .frame(height: 30)
                    Button("Answer") { press(.answer, for: question) }
                        .disabled(!draft.wrappedValue.isEmpty && draft.wrappedValue.allSatisfy(\.isWhitespace))
                        .help("Answer (↩)").frame(height: 30)
                        .background {
                            Button("Stop") { library.stop(id) }.keyboardShortcut(".").opacity(0).allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                } else if running, let id = library.selected {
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
        .onChange(of: question?.id) {
            highlighted = 0
            if let question { AccessibilityNotification.Announcement(question.text).post() }
        }
        .task(id: TypingPause(question: question?.id, draft: draft.wrappedValue, composing: composing)) {
            guard let question, answering != question.id, !composing else { return }
            // A key meant for the next message must not answer the question.
            do { try await Task.sleep(for: .seconds(0.5)) } catch { return }
            answering = question.id
        }
    }

    /// What the user is typing as an answer in the selected chat.
    private var reply: Binding<String> {
        Binding(
            get: { library.selected.flatMap { library.replies[$0] } ?? "" },
            set: { if let id = library.selected { library.replies[id] = $0 } })
    }

    private func press(_ key: AnswerKey, for question: ChatQuestion) {
        switch key {
        case .option(let index): answer(question, with: question.options[index])
        case .up: highlighted = max(highlighted - 1, 0)
        case .down: highlighted = min(highlighted + 1, question.options.count - 1)
        case .answer: answer(question, with: reply.wrappedValue.isEmpty ? question.options[highlighted] : reply.wrappedValue)
        case .dismiss: answer(question, with: nil)
        }
    }

    private func answer(_ question: ChatQuestion, with text: String?) {
        if let id = library.selected { library.answer(question.id, in: id, with: text) }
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
    let scale: CGFloat
    let actions: ChatView.Actions
    let retry: () -> Void

    nonisolated static func == (old: TurnView, new: TurnView) -> Bool {
        old.turn == new.turn && old.retries == new.retries && old.scale == new.scale
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let command = turn.command {
                VStack(alignment: .leading, spacing: 6) {
                    Text(command).font(.system(size: 13 * scale, weight: .semibold))
                    if let source = turn.source {
                        DisclosureGroup("Original Text") { SourceText(text: source, scale: scale).frame(height: 220) }
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Text(turn.text).font(.system(size: 15 * scale)).foregroundStyle(.secondary).textSelection(.enabled)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .background(.quinary, in: .rect(cornerRadius: 16))
                    .padding(.leading, 60).frame(maxWidth: .infinity, alignment: .trailing)
            }
            ForEach(turn.steps ?? []) { StepRow(step: $0, running: turn.state == .running, scale: scale) }
            if !turn.answer.isEmpty { MessageText(text: actions.render(turn.answer, turn.state != .done, scale)) }
            if turn.state != .running && !turn.sources.isEmpty { SourceList(sources: turn.sources, scale: scale) }
            switch turn.state {
            case .running:
                // The row of a tool shows that it is still running.
                if turn.answer.isEmpty && turn.steps?.last?.isFinished != false { ProgressView().controlSize(.small) }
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
