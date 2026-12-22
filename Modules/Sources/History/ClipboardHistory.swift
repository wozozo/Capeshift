import CommandAPI
import Foundation

public struct HistoryPreferences: Codable, Equatable, Sendable {
    static let periods = [1, 7, 30]

    public var enabled = false
    public var days = 7
    public var excluded = ["com.apple.Passwords", "com.apple.keychainaccess"]

    public init() {}

    func start(from now: Date) -> Date {
        now.addingTimeInterval(-86_400 * Double(Self.periods.contains(days) ? days : 7))
    }
}

@MainActor public final class ClipboardHistory: ObservableObject {
    @Published public private(set) var preferences: HistoryPreferences
    /// Why saving stopped. Turning the history off and on again retries.
    @Published public private(set) var issue: String?
    public let store: HistoryStore
    /// Called when `recording` or the excluded apps may have changed.
    public var changed: () -> Void = {}
    /// Called after a copy is saved.
    public var recorded: () -> Void = {}
    private let readable: Bool
    private let save: (HistoryPreferences) throws -> Void
    private var timer: Timer?

    public var recording: Bool { preferences.enabled && issue == nil }

    /// Pass `nil` when the saved preferences can’t be read. Nothing expires then, because the period is unknown.
    public init(
        _ preferences: HistoryPreferences?, store: HistoryStore = HistoryStore(),
        save: @escaping (HistoryPreferences) throws -> Void
    ) {
        self.preferences = preferences ?? HistoryPreferences()
        self.store = store
        readable = preferences != nil
        self.save = save
    }

    /// Expired entries are removed even while saving is off.
    public func start() async {
        guard readable, timer == nil else { return }
        let timer = Timer(timeInterval: 3_600, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.prune() }
        }
        timer.tolerance = 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        await prune()
    }

    public func update(_ next: HistoryPreferences) async throws {
        try save(next)
        if next.enabled && !preferences.enabled { issue = nil }
        preferences = next
        changed()
        await prune()
    }

    public func record(_ content: ClipboardContent, source: String?, at date: Date) async {
        guard recording else { return }
        await perform {
            try await $0.record(content, source: source, at: date, keeping: preferences.start(from: .now))
            recorded()
        }
    }

    /// Why new copies aren’t being saved. `blocked` tells whether macOS prevents reading the clipboard.
    public func notice(blocked: Bool) -> String? {
        if !preferences.enabled { return "Clipboard History is off" }
        if issue != nil { return "Clipboard History stopped saving" }
        return blocked ? "macOS is blocking clipboard access" : nil
    }

    private func prune() async {
        await perform { try await $0.prune(before: preferences.start(from: .now)) }
    }

    private func perform(_ action: (HistoryStore) async throws -> Void) async {
        do { try await action(store) } catch {
            issue = error.localizedDescription
            changed()
        }
    }
}
