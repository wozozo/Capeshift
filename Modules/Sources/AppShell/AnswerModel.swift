import CommandAPI
import Foundation

public struct AnswerActions {
    let copy: (String) -> Void
    let replace: (String, Invocation) -> Void
    let settings: () -> Void

    /// `replace` puts the answer in place of the selected text.
    public init(
        copy: @escaping (String) -> Void, replace: @escaping (String, Invocation) -> Void,
        settings: @escaping () -> Void
    ) {
        self.copy = copy
        self.replace = replace
        self.settings = settings
    }
}

@MainActor final class AnswerModel: ObservableObject {
    typealias Load = AnswerPanel.Load
    /// `partial` is the start of an answer that is still arriving. It can’t be copied yet.
    enum State: Equatable { case loading, partial(String), done(String), failed(String) }
    enum Key { case copy, replace, cancel }

    @Published private(set) var state = State.loading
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
    private var task: Task<String, Error>?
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
        case .success(let text):
            state = .done(text)
            if automatic { handle(.replace) }
        case .failure(let error): state = .failed(error.localizedDescription)
        }
    }

    func handle(_ key: Key) {
        if key == .cancel { return finish { _ in } }
        guard case .done(let text) = state, key != .replace || replaces else { return }
        finish { key == .copy ? $0.copy(text) : $0.replace(text, invocation) }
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
