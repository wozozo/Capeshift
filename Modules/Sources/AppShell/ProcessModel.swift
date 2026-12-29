import CommandAPI
import Foundation

public protocol ProcessItem: Identifiable, Sendable where ID == String {
    var pid: Int32 { get }
    var name: String { get }
    var path: String { get }
    var isApp: Bool { get }
    var restriction: String? { get }
    var cpu: Double { get }
    var memory: Int64 { get }
    var port: Int? { get }
    var directory: String? { get }
    var listeners: [Int: [String]] { get }
    static func load(ports: Bool, port: Int?) async throws -> [Self]
    func reviewed() async throws -> Self
    func inspect(connections: Bool) async throws -> [String]
    func stop(force: Bool) async throws -> (message: String, close: Bool)
}

public enum PortQuery: Equatable {
    case search, all, invalid, number(Int)

    public init(_ query: String, ports: Bool = false) {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let prefix = text.hasPrefix(":") ? 1 : text.hasPrefix("port:") ? 5 : 0
        let number = text.dropFirst(prefix)
        if prefix == 0 && (!ports || !number.allSatisfy(\.isNumber)) { self = .search }
        else if number.isEmpty { self = .all }
        else if number.allSatisfy(\.isNumber), let port = Int(number), (1...65535).contains(port) { self = .number(port) }
        else { self = .invalid }
    }
}

@MainActor final class ProcessModel<Item: ProcessItem>: ObservableObject {
    @Published var ports: Bool
    @Published var query: String
    @Published var memory = false {
        didSet {
            guard memory != oldValue else { return }
            selection = nil
            filterRows()
        }
    }
    @Published var rows = [Item]()
    @Published var selection: String?
    @Published var target: Item?
    @Published var details = false
    @Published var force = false
    @Published var confirms = false
    @Published var busy = false
    @Published var message = ""
    @Published var loading = true
    @Published private(set) var refreshError: String?
    private var snapshot = [Item]()
    private var refresh: Task<Void, Never>?
    private var review: Task<Void, Never>?
    private var direct: Int?
    private var dismissed = false
    private var fromConfirmation = false
    private var fromDirectLookup = false
    private var history: [(ports: Bool, query: String, selection: String?, direct: Int?)] = []
    var canGoBack: Bool { !history.isEmpty }
    private let close: () -> Void
    private let notice: (String) -> Void

    init(ports: Bool, port: Int?, close: @escaping () -> Void, notice: @escaping (String) -> Void) {
        self.ports = ports
        direct = port
        query = port.map(String.init) ?? ""
        self.close = close
        self.notice = notice
    }

    var filter: PortQuery { PortQuery(query, ports: ports) }
    var showingPorts: Bool { ports || filter != .search }
    var selected: Item? { rows.first { $0.id == selection } }

    func dismiss() {
        dismissed = true
        refresh?.cancel()
        review?.cancel()
    }

    func change(ports: Bool, query: String) {
        guard !busy else { return }
        let previous = showingPorts
        let restricted = direct != nil
        direct = nil
        self.ports = ports
        self.query = query
        message = ""
        if previous != showingPorts || restricted {
            snapshot = []
            reload()
        }
        selection = nil
        filterRows()
    }

    func filterRows() {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let filter = filter
        rows = snapshot.filter { row in
            switch filter {
            case .invalid: return false
            case .all: return true
            case .number(let number): return row.port == number
            case .search:
                return term.isEmpty || String(row.pid) == term || row.name.localizedCaseInsensitiveContains(term)
                    || row.path.localizedCaseInsensitiveContains(term)
                    || row.directory?.localizedCaseInsensitiveContains(term) == true
            }
        }.sorted { a, b in
            if let port = a.port, let other = b.port {
                return port == other ? a.pid < b.pid : port < other
            }
            if memory && a.memory != b.memory { return a.memory > b.memory }
            if !memory && a.cpu != b.cpu { return a.cpu > b.cpu }
            return a.pid < b.pid
        }
        if selection != nil && selected == nil { selection = nil }
    }

    func reload(autoOpen: Bool = false) {
        refresh?.cancel()
        loading = snapshot.isEmpty
        refresh = Task {
            var initial = true
            while !Task.isCancelled {
                do {
                    let items = try await Item.load(ports: showingPorts, port: direct)
                    try Task.checkCancellation()
                    refreshError = nil
                    snapshot = items
                    filterRows()
                    loading = false
                    if initial, autoOpen, direct != nil, let item = rows.first, rows.count == 1 {
                        if let reason = item.restriction { message = reason }
                        else {
                            selection = item.id
                            prepare(directLookup: true)
                        }
                    }
                    initial = false
                } catch {
                    guard !Task.isCancelled else { return }
                    // Keep the viewport and selection until a fresh snapshot can replace them.
                    refreshError = error.localizedDescription
                    loading = false
                }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }

    func move(_ delta: Int) {
        guard !busy, !details else { return }
        if target != nil { confirms.toggle(); return }
        guard !rows.isEmpty else { return }
        let index = rows.firstIndex { $0.id == selection } ?? (delta > 0 ? -1 : rows.count)
        selection = rows[min(max(index + delta, 0), rows.count - 1)].id
    }

    func prepare(force: Bool = false, details: Bool = false, directLookup: Bool = false) {
        guard let item = selected, !busy, target == nil, refreshError == nil else { return }
        if let reason = item.restriction { message = reason; return }
        refresh?.cancel()
        busy = true
        message = ""
        review = Task {
            do {
                let checked = try await item.reviewed()
                try Task.checkCancellation()
                fromDirectLookup = directLookup
                self.force = force
                confirms = false
                self.details = details
                target = checked
            } catch {
                guard !Task.isCancelled else { return }
                message = error.localizedDescription
                selection = nil
                reload()
            }
            busy = false
        }
    }

    func open(_ port: Int) {
        history.append((ports, query, selection, direct))
        message = ""
        target = nil
        details = false
        fromConfirmation = false
        ports = true
        query = String(port)
        direct = port
        selection = nil
        snapshot = []
        rows = []
        reload()
    }

    func back() {
        if details && fromConfirmation {
            details = false
            fromConfirmation = false
            confirms = false
        } else if target != nil && !fromDirectLookup && !busy {
            target = nil
            details = false
            reload()
        } else if !busy, target == nil, let previous = history.popLast() {
            (ports, query, selection, direct) = previous
            snapshot = []
            rows = []
            message = ""
            reload()
        } else { close() }
    }

    func showDetails() {
        guard !busy else { return }
        if target == nil { prepare(details: true) }
        else { fromConfirmation = true; details = true }
    }

    func accept() {
        guard !busy, !details else { return }
        guard target != nil else { prepare(); return }
        if confirms { submit() } else { back() }
    }

    func submit() {
        guard let item = target, !busy, !details else { return }
        busy = true
        // Once submitted, verify the outcome even if the app opens a save dialog.
        Task {
            do {
                let result = try await item.stop(force: force)
                if dismissed || (fromDirectLookup && result.close) {
                    if !dismissed { close() }
                    notice(result.message)
                    return
                }
                message = result.message
            } catch {
                if dismissed { notice(error.localizedDescription); return }
                message = error.localizedDescription
            }
            busy = false
            target = nil
            selection = nil
            reload()
        }
    }
}
