import CommandAPI
import Foundation

public struct SnippetActions {
    public var search: (String) -> [Snippet]
    public var use: (Snippet, Invocation, _ paste: Bool) -> Void
    public var create: () -> Void
    public var edit: (UUID) -> Void
    public var settings: () -> Void

    public init(
        search: @escaping (String) -> [Snippet],
        use: @escaping (Snippet, Invocation, _ paste: Bool) -> Void,
        create: @escaping () -> Void,
        edit: @escaping (UUID) -> Void,
        settings: @escaping () -> Void
    ) {
        self.search = search
        self.use = use
        self.create = create
        self.edit = edit
        self.settings = settings
    }
}

@MainActor final class SnippetModel: ObservableObject {
    enum Key { case up, down, accept, copy, create, edit, cancel }

    @Published var query = "" {
        didSet { reload() }
    }
    @Published private(set) var entries = [Snippet]()
    @Published var selection: UUID?
    let actions: SnippetActions
    private var closed = false
    private let invocation: Invocation
    private let close: () -> Void

    var selected: Snippet? { entries.first { $0.id == selection } }

    init(_ actions: SnippetActions, invocation: Invocation, close: @escaping () -> Void) {
        self.actions = actions
        self.invocation = invocation
        self.close = close
        reload()
    }

    /// Keys are ignored after this.
    func dismiss() { closed = true }

    func handle(_ key: Key) {
        guard !closed else { return }
        switch key {
        case .up: selection = entries.map(\.id).step(from: selection, by: -1)
        case .down: selection = entries.map(\.id).step(from: selection, by: 1)
        case .accept: if let selected { finish { $0.use(selected, self.invocation, true) } }
        case .copy: if let selected { finish { $0.use(selected, self.invocation, false) } }
        case .create: finish { $0.create() }
        case .edit: if let selection { finish { $0.edit(selection) } }
        case .cancel: if query.isEmpty { finish { _ in } } else { query = "" }
        }
    }

    /// Runs the action after closing the panel.
    func finish(_ action: (SnippetActions) -> Void) {
        guard !closed else { return }
        closed = true
        close()
        action(actions)
    }

    private func reload() {
        entries = actions.search(query)
        selection = entries.first?.id
    }
}
