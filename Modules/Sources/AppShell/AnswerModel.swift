import CommandAPI
import Foundation

/// A complete answer.
public struct PanelAnswer {
    let text: String
    let keep: (() throws -> Void)?

    /// `keep` saves the answer as a chat. Pass nil if it can’t be continued.
    public init(_ text: String, keep: (() throws -> Void)? = nil) {
        self.text = text
        self.keep = keep
    }
}

public struct AnswerActions {
    let copy: (String) -> Void
    let replace: (String, Invocation) -> Void
    let settings: () -> Void
    let chat: () -> Void

    /// `replace` puts the answer in place of the selected text. `chat` shows the chat that the answer was saved as.
    public init(
        copy: @escaping (String) -> Void, replace: @escaping (String, Invocation) -> Void,
        settings: @escaping () -> Void, chat: @escaping () -> Void
    ) {
        self.copy = copy
        self.replace = replace
        self.settings = settings
        self.chat = chat
    }
}

@MainActor final class AnswerModel: ObservableObject {
    typealias Load = AnswerPanel.Load
    /// `partial` is the start of an answer that is still arriving. It can’t be copied yet.
    enum State: Equatable { case loading, partial(String), done(String), failed(String) }
    enum Key { case copy, replace, chat, cancel }

    @Published private(set) var state = State.loading
    /// Why the answer couldn’t be continued in a chat.
    @Published private(set) var problem: String?
    private var keep: (() throws -> Void)?
    /// Whether the answer can be continued in a chat.
    var continues: Bool { keep != nil }
    private let actions: AnswerActions
    private let invocation: Invocation
    /// Whether the answer can take the place of the selected text.
    let replaces: Bool
    /// Whether it does so as soon as it is complete, without a key.
    private let automatic: Bool
    /// Whether the answer is shown with its Markdown applied. Copying keeps the Markdown.
    let markdown: Bool
    private let load: Load
    private let close: () -> Void
    private var task: Task<PanelAnswer, Error>?
    private var closed = false

    init(
        _ actions: AnswerActions, invocation: Invocation, replaces: Bool, automatic: Bool = false,
        markdown: Bool,
        load: @escaping Load,
        close: @escaping () -> Void
    ) {
        self.actions = actions
        self.invocation = invocation
        self.replaces = replaces
        self.automatic = automatic
        self.markdown = markdown
        self.load = load
        self.close = close
    }

    /// Returns once the answer arrives or the panel closes.
    func start() async {
        guard !closed, state == .loading, task == nil else { return }
        let task = Task { [weak self, load] in
            try await load { text in
                guard let self, !self.closed, self.task != nil else { return }
                self.state = .partial(text)
            }
        }
        self.task = task
        let result = await task.result
        self.task = nil
        guard !closed else { return }
        switch result {
        case .success(let answer):
            keep = answer.keep
            state = .done(answer.text)
            if automatic { handle(.replace) }
        case .failure(let error): state = .failed(error.localizedDescription)
        }
    }

    func handle(_ key: Key) {
        if key == .cancel { return finish { _ in } }
        if key == .chat { return continueInChat() }
        guard case .done(let text) = state, key != .replace || replaces else { return }
        finish { key == .copy ? $0.copy(text) : $0.replace(text, invocation) }
    }

    /// Closes the panel only once the answer is saved.
    private func continueInChat() {
        guard !closed, let keep else { return }
        do {
            try keep()
            finish { $0.chat() }
        } catch { problem = error.localizedDescription }
    }

    /// Runs the action after closing the panel.
    func finish(_ action: (AnswerActions) -> Void) {
        guard !closed else { return }
        dismiss()
        close()
        action(actions)
    }

    /// Stops the work. Keys and the answer are ignored after this.
    func dismiss() {
        closed = true
        task?.cancel()
    }
}
