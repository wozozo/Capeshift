import CommandAPI
import Foundation

/// The AI commands of the user. A change is kept only after it is saved.
@MainActor public final class AICommandLibrary: ObservableObject {
    @Published public private(set) var preferences: AICommandPreferences
    /// The command open in the editor.
    @Published var draft: AICommand?
    /// Why the saved commands couldn’t be read. Every change is refused then, so the file is never overwritten.
    public let issue: String?
    /// Called after each change made here, but not after `replace`.
    public var changed: () -> Void = {}
    private let delete: (_ id: String, AICommandPreferences) throws -> Void
    private let save: (AICommandPreferences) throws -> Void

    /// Pass `nil` when the saved commands can’t be read. `remove` saves the commands without a deleted one and
    /// frees its key together, given the ID of its candidate.
    public init(
        _ preferences: AICommandPreferences?, issue: String? = nil,
        remove: @escaping (_ id: String, AICommandPreferences) throws -> Void,
        save: @escaping (AICommandPreferences) throws -> Void
    ) {
        self.preferences = preferences ?? AICommandPreferences()
        self.issue = preferences == nil ? issue ?? "Couldn’t read your AI commands. Saving is disabled." : issue
        delete = remove
        self.save = save
    }

    /// Whether the open command differs from its saved version, or from an empty one if it is new.
    public var editing: Bool {
        guard let draft else { return false }
        return draft != preferences.commands.first { $0.id == draft.id } ?? AICommand(id: draft.id)
    }

    public var candidates: [Candidate] { preferences.commands.map(\.candidate) }

    /// The command with the ID that its candidate holds. It may have been deleted since the palette opened.
    public func command(_ id: String) throws -> AICommand {
        guard let command = preferences.commands.first(where: { $0.id.uuidString == id }) else {
            throw Failure.message("This AI command no longer exists.")
        }
        return command
    }

    /// Adds the command, or replaces the one with the same identifier.
    func put(_ command: AICommand) throws {
        var command = command
        command.name = command.name.trimmingCharacters(in: .whitespacesAndNewlines)
        command.prompt = command.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        try command.checkContent()
        try update { next in
            if let index = next.commands.firstIndex(where: { $0.id == command.id }) {
                next.commands[index] = command
            } else {
                next.commands.append(command)
            }
        }
    }

    /// Deletes the command together with its key.
    func remove(_ id: UUID) throws {
        if let issue { throw Failure.message(issue) }
        var next = preferences
        guard let index = next.commands.firstIndex(where: { $0.id == id }) else { return }
        try delete(next.commands.remove(at: index).candidate.id, next)
        preferences = next
        changed()
    }

    /// Takes settings that `commit` saves, possibly together with others.
    public func replace(_ next: AICommandPreferences, commit: () throws -> Void) throws {
        if let issue { throw Failure.message(issue) }
        try commit()
        // Saving an unchanged draft must not bring back the old version.
        if !editing, let id = draft?.id, preferences.commands.contains(where: { $0.id == id }) {
            draft = next.commands.first { $0.id == id }
        }
        preferences = next
    }

    private func update(_ change: (inout AICommandPreferences) throws -> Void) throws {
        if let issue { throw Failure.message(issue) }
        var next = preferences
        try change(&next)
        try save(next)
        preferences = next
        changed()
    }
}
