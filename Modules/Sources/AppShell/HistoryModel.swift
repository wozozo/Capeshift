import CommandAPI
import Foundation

public struct HistoryActions {
    public var search: (String) async throws -> [ClipboardEntry]
    public var content: (Int64) async throws -> ClipboardContent?
    public var ids: (ClipboardPeriod) async throws -> [Int64]
    public var delete: ([Int64]) async throws -> Void
    public var use: (ClipboardEntry, Invocation, _ paste: Bool) -> Void
    public var settings: () -> Void

    public init(
        search: @escaping (String) async throws -> [ClipboardEntry],
        content: @escaping (Int64) async throws -> ClipboardContent?,
        ids: @escaping (ClipboardPeriod) async throws -> [Int64],
        delete: @escaping ([Int64]) async throws -> Void,
        use: @escaping (ClipboardEntry, Invocation, _ paste: Bool) -> Void,
        settings: @escaping () -> Void
    ) {
        self.search = search
        self.content = content
        self.ids = ids
        self.delete = delete
        self.use = use
        self.settings = settings
    }
}

@MainActor final class HistoryModel: ObservableObject {
    enum Mode: Equatable {
        case list, periods
        /// Holds the entries chosen with the period, so later copies are kept.
        case confirm(ClipboardPeriod, [Int64])
    }

    enum Key { case up, down, accept, copy, delete, deleteEntries, cancel }

    @Published var query = ""
    @Published private(set) var entries = [ClipboardEntry]()
    @Published var selection: Int64?
    @Published private(set) var mode = Mode.list
    @Published private(set) var counts = [ClipboardPeriod: Int]()
    @Published private(set) var period: ClipboardPeriod?
    @Published private(set) var confirmsDeletion = false
    @Published private(set) var error: String?
    let actions: HistoryActions
    private var loaded: String?
    private var closed = false
    private let invocation: Invocation
    private let close: () -> Void

    var selected: ClipboardEntry? { entries.first { $0.id == selection } }

    init(_ actions: HistoryActions, invocation: Invocation, close: @escaping () -> Void) {
        self.actions = actions
        self.invocation = invocation
        self.close = close
    }

    /// Keys still waiting for results are ignored after this.
    func dismiss() { closed = true }

    func reload() async {
        let term = query
        await perform {
            let found = try await actions.search(term)
            guard term == query else { return }
            entries = found
            if selected == nil || loaded != term { selection = found.first?.id }
            loaded = term
        }
    }

    func handle(_ key: Key) async {
        guard !closed else { return }
        switch mode {
        case .list: await handleList(key)
        case .periods: await handlePeriods(key)
        case .confirm(_, let ids): await handleConfirmation(key, ids)
        }
    }

    func use(paste: Bool) {
        guard !closed, let selected else { return }
        closed = true
        close()
        actions.use(selected, invocation, paste)
    }

    func choose(_ period: ClipboardPeriod) async {
        await perform {
            let ids = try await actions.ids(period)
            guard !ids.isEmpty else { return await showPeriods() }
            self.period = period
            confirmsDeletion = false
            mode = .confirm(period, ids)
        }
    }

    private func handleList(_ key: Key) async {
        if loaded != query {
            await reload()
            guard !closed, loaded == query || key == .cancel else { return }
        }
        switch key {
        case .up: selection = entries.map(\.id).step(from: selection, by: -1)
        case .down: selection = entries.map(\.id).step(from: selection, by: 1)
        case .accept: use(paste: true)
        case .copy: use(paste: false)
        case .delete: await deleteSelected()
        case .deleteEntries: await showPeriods()
        case .cancel:
            guard !query.isEmpty else { return close() }
            query = ""
            await reload()
        }
    }

    private func handlePeriods(_ key: Key) async {
        let available = ClipboardPeriod.allCases.filter { counts[$0, default: 0] > 0 }
        switch key {
        case .up: period = available.step(from: period, by: -1)
        case .down: period = available.step(from: period, by: 1)
        case .accept: if let period { await choose(period) }
        case .cancel:
            mode = .list
            error = nil
            await reload()
        case .copy, .delete, .deleteEntries: break
        }
    }

    private func handleConfirmation(_ key: Key, _ ids: [Int64]) async {
        switch key {
        case .up, .down: confirmsDeletion.toggle()
        case .accept where confirmsDeletion: await delete(ids)
        case .accept, .cancel: mode = .periods
        case .copy, .delete, .deleteEntries: break
        }
    }

    func delete(_ ids: [Int64]) async {
        mode = .periods
        await perform {
            try await actions.delete(ids)
            mode = .list
        }
        if mode == .list { await reload() }
    }

    private func deleteSelected() async {
        guard let index = entries.firstIndex(where: { $0.id == selection }) else { return }
        let id = entries[index].id
        await perform {
            try await actions.delete([id])
            entries.removeAll { $0.id == id }
            selection = entries.isEmpty ? nil : entries[min(index, entries.count - 1)].id
        }
    }

    private func showPeriods() async {
        await perform {
            var counts = [ClipboardPeriod: Int]()
            for period in ClipboardPeriod.allCases { counts[period] = try await actions.ids(period).count }
            self.counts = counts
            period = ClipboardPeriod.allCases.first { counts[$0, default: 0] > 0 }
            mode = .periods
        }
    }

    private func perform(_ action: () async throws -> Void) async {
        do {
            error = nil
            try await action()
        } catch { self.error = error.localizedDescription }
    }
}

extension Array where Element: Equatable {
    /// Moves from the current element with wraparound, starting at the first when it is missing.
    func step(from current: Element?, by offset: Int) -> Element? {
        guard !isEmpty else { return nil }
        guard let index = firstIndex(where: { $0 == current }) else { return first }
        return self[(index + offset + count) % count]
    }
}
