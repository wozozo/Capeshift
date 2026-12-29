import AppKit
import AppShell
import Assistant
import BrowserPages
import CommandAPI
import Preferences

/// AI commands, their answers, and the chat.
@MainActor final class AIFeature {
    let assistant: Assistant
    let commands: AICommandLibrary
    let pages: BrowserPages
    let chats: ChatLibrary
    /// The text selected in the app that was in front when the command started.
    var selection: (Invocation) async throws -> String? = { _ in nil }
    var paste: (String, Invocation) -> Void = { _, _ in }
    var copy: (String) -> Void = { _ in }
    var configure: (_ row: String?) -> Void = { _ in }
    /// Whether chats reach other Macs now.
    var sharesChats: () -> Bool = { false }

    private let notices: Notices
    private let windows: AppWindows
    private let panels: PanelHost
    private lazy var panel = AnswerPanel(
        panels,
        AnswerActions(
            copy: { [weak self] in self?.copy($0) }, replace: { [weak self] in self?.paste($0, $1) },
            settings: { [weak self] in self?.configure(nil) }, chat: { [weak self] in self?.presentChat() }))

    /// `remove` saves the commands without a deleted one and frees its key together.
    init(
        _ saved: SavedSettings, notices: Notices, windows: AppWindows, panels: PanelHost,
        changed: @escaping (SyncProfile.Section) -> Void,
        remove: @escaping (_ id: String, AICommandPreferences) throws -> Void
    ) {
        self.notices = notices
        self.windows = windows
        self.panels = panels
        let store = saved.store
        let preferences = saved.loadOptional("assistant", default: AssistantPreferences())
        assistant = Assistant(preferences.value, issue: preferences.issue) {
            try store.save($0, as: "assistant")
            changed(.assistant)
        }
        chats = ChatLibrary(assistant, files: ChatFiles())
        let custom = saved.loadOptional("ai-commands", default: AICommandPreferences())
        commands = AICommandLibrary(custom.value, issue: custom.issue, remove: remove) {
            try store.save($0, as: "ai-commands")
            changed(.assistant)
        }
        let access = saved.loadOptional("pages", default: PagePreferences())
        pages = BrowserPages(access.value, issue: access.issue) { try store.save($0, as: "pages") }
    }

    var actions: [Action] {
        [
            Action(Commands.chat, by: self) { feature, _ in feature.presentChat() },
            Action(Commands.translate, by: self) { feature, context in
                try await feature.answerSelection(
                    context, title: "Translation", loading: "Translating…", markdown: false
                ) { try await $0.translate($1, partial: $2) }
            },
            Action(Commands.summarize, by: self) { feature, context in
                try await feature.answerSelection(context, title: "Summary", loading: "Summarizing…", markdown: true) {
                    try await $0.summarize($1, partial: $2)
                }
            },
            Action(Commands.summarizePage, by: self) { feature, context in
                feature.answerPage(context, title: "Summary", loading: "Summarizing…") {
                    try await $0.summarizePage($1, partial: $2)
                }
            },
            Action(Commands.summarizeVideo, by: self) { feature, context in
                feature.answerPage(context, title: "Summary", loading: "Summarizing…") {
                    try await $0.summarizeVideo($1, partial: $2)
                }
            },
            Action(AICommand.run) { [weak self] value, context in
                guard case .text(let id) = value else { throw Failure.invalid }
                try await self?.run(id, context)
                return .none
            },
        ]
    }

    private func presentChat() {
        Task { [assistant] in await assistant.refreshModels() }
        windows.showChat {
            ChatView(
                chats, assistant, render: { chatText($0, partial: $1, scale: $2) },
                copy: { [weak self] in self?.copy($0) }, settings: { [weak self] in self?.configure(nil) },
                syncs: { [weak self] in self?.sharesChats() == true })
        }
    }

    private typealias Ask = @MainActor (Assistant, String, @escaping Assistant.Partial) async throws -> AssistantAnswer

    private func run(_ id: String, _ context: Invocation) async throws {
        let command = try commands.command(id)
        let loading = "Working…"
        let ask: Ask = { try await $0.run(command, on: $1, partial: $2) }
        switch command.input {
        case .selection:
            try await answerSelection(
                context, title: command.name, loading: loading, automatic: command.output == .replace,
                markdown: command.output == .show, ask: ask)
        case .page: answerPage(context, title: command.name, loading: loading, ask: ask)
        }
    }

    /// Shows what the model answers about the selected text. `automatic` then puts the answer in its place.
    private func answerSelection(
        _ context: Invocation, title: String, loading: String, automatic: Bool = false, markdown: Bool,
        ask: @escaping Ask
    ) async throws {
        guard assistant.preferences.enabled else { return configure(nil) }
        // The panel takes the keyboard, so ⌘C has to reach the app before it opens.
        guard let text = try await selection(context) else { throw Failure.message("Select some text first.") }
        panel.show(context, title: title, loading: loading, replaces: true, automatic: automatic, markdown: markdown) {
            [assistant, chats] partial in
            let answer = try await ask(assistant, text, partial)
            return PanelAnswer(answer.text, keep: automatic ? nil : { try chats.start(from: answer) })
        }
    }

    /// Shows what the model answers about the page in the browser.
    private func answerPage(_ context: Invocation, title: String, loading: String, ask: @escaping Ask) {
        guard pages.preferences.enabled else {
            configure(PageSettings.row)
            return notices.show("Turn on Read Pages with Raycast Companion first.")
        }
        let app = context.frontPID.flatMap { NSRunningApplication(processIdentifier: $0) }?.bundleIdentifier
        panel.show(context, title: title, loading: loading, replaces: false, markdown: true) {
            [pages, assistant, chats] partial in
            let answer = try await ask(assistant, pages.readPage(in: app), partial)
            return PanelAnswer(answer.text, keep: { try chats.start(from: answer) })
        }
    }
}
