import CommandAPI
import Foundation

/// Saved snippets. A change is kept only after it is saved.
@MainActor public final class SnippetLibrary: ObservableObject {
    @Published public private(set) var preferences: SnippetPreferences
    /// The snippet open in the editor.
    @Published var draft: Snippet?
    /// Why the saved snippets couldn’t be read. Every change is refused then, so the file is never overwritten.
    public let issue: String?
    /// Called after a change is saved.
    public var changed: () -> Void = {}
    private let save: (SnippetPreferences) throws -> Void

    /// Pass `nil` when the saved snippets can’t be read.
    public init(
        _ preferences: SnippetPreferences?, issue: String? = nil, save: @escaping (SnippetPreferences) throws -> Void
    ) {
        self.preferences = preferences ?? SnippetPreferences()
        self.issue = preferences == nil ? issue ?? "Couldn’t read your snippets. Saving is disabled." : issue
        self.save = save
    }

    public func setEnabled(_ on: Bool) throws { try update { $0.enabled = on } }

    /// Opens an empty snippet in the editor, unless the open one has unsaved changes.
    public func create() {
        if !editing { draft = Snippet(name: "", text: "") }
    }

    /// Opens the snippet in the editor if it still exists, unless the open one has unsaved changes.
    public func edit(_ id: UUID) {
        if !editing { draft = preferences.snippets.first { $0.id == id } }
    }

    /// Whether the open snippet differs from its saved version, or from an empty one if it is new.
    public var editing: Bool {
        guard let draft else { return false }
        return draft != preferences.snippets.first { $0.id == draft.id } ?? Snippet(id: draft.id, name: "", text: "")
    }

    func put(_ snippet: Snippet) throws { try update { try $0.put(snippet) } }

    func remove(_ id: UUID) throws { try update { $0.snippets.removeAll { $0.id == id } } }

    public func setExcluded(_ ids: [String]) throws { try update { $0.excluded = ids } }

    /// Adds snippets from another app and keeps the existing ones.
    public func merge(_ items: [Snippet]) throws -> SnippetImport { try update { $0.merge(items) } }

    func merge(_ data: Data) throws -> SnippetImport { try update { try $0.merge(data) } }

    /// Takes settings that `commit` saves, possibly together with others.
    public func replace(_ next: SnippetPreferences, commit: () throws -> Void) throws {
        if let issue { throw Failure.message(issue) }
        try commit()
        // Saving an unchanged draft must not bring back the old version.
        if !editing, let id = draft?.id, preferences.snippets.contains(where: { $0.id == id }) {
            draft = next.snippets.first { $0.id == id }
        }
        preferences = next
        changed()
    }

    private func update<T>(_ change: (inout SnippetPreferences) throws -> T) throws -> T {
        if let issue { throw Failure.message(issue) }
        var next = preferences
        let result = try change(&next)
        try save(next)
        preferences = next
        changed()
        return result
    }
}
