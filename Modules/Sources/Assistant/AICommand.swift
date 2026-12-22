import CommandAPI
import Foundation

/// A command that the user wrote: a prompt, and the text it works on.
public struct AICommand: Codable, Identifiable, Equatable, Sendable {
    public enum Input: String, Codable, Sendable { case selection, page }
    /// `replace` puts the answer in place of the selected text without asking.
    public enum Output: String, Codable, Sendable { case show, replace }

    static let promptLimit = 10_000

    public let id: UUID
    public var name: String
    var prompt: String
    public var input: Input {
        // A page has no selected text to replace.
        didSet { if input == .page { output = .show } }
    }
    /// Nil follows the default model.
    var model: ModelChoice?
    public var output: Output

    init(
        id: UUID = UUID(), name: String = "", prompt: String = "", input: Input = .selection,
        model: ModelChoice? = nil, output: Output = .show
    ) {
        self.id = id
        self.name = name
        self.prompt = prompt
        self.input = input
        self.model = model
        self.output = output
    }

    /// Runs any of them. The value is the ID.
    public static let run = Descriptor("ai.run", "Run AI Command", "sparkles", input: .text, visible: false)

    var candidate: Candidate {
        let info = Descriptor(
            Self.run.id, name, "sparkles", input: .text, visible: false, allowsShortcut: true, group: "AI Commands")
        return Candidate(info, value: .text(id.uuidString), id: Self.candidatePrefix + id.uuidString)
    }

    private static let candidatePrefix = "ai:"
    // Versions without AI commands refuse IDs that don’t start like this, but keep a command they don’t know.
    private static let syncedPrefix = "command:ai."

    /// The ID that Macs share for the key of a command. Nil if the item isn’t an AI command.
    public static func syncedKeyID(for candidate: String) -> String? {
        exchange(candidatePrefix, for: syncedPrefix, in: candidate)
    }

    public static func candidateID(forSyncedKey id: String) -> String? {
        exchange(syncedPrefix, for: candidatePrefix, in: id)
    }

    private static func exchange(_ old: String, for new: String, in id: String) -> String? {
        guard id.hasPrefix(old), let id = UUID(uuidString: String(id.dropFirst(old.count))) else { return nil }
        return new + id.uuidString
    }

    func checkContent() throws {
        guard !name.allSatisfy(\.isWhitespace) else { throw Failure.message("Enter a name.") }
        guard !prompt.allSatisfy(\.isWhitespace) else { throw Failure.message("Enter a prompt.") }
        guard prompt.count <= Self.promptLimit else {
            throw Failure.message("Use up to 10,000 characters in the prompt.")
        }
        guard input == .selection || output == .show else {
            throw Failure.message("Only selected text can be replaced.")
        }
    }
}

public struct AICommandPreferences: Codable, Equatable {
    public internal(set) var commands = [AICommand]()

    public init() {}

    // Reported as a decoding error so that Store never overwrites a file with invalid commands.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        commands = try values.decode([AICommand].self, forKey: .commands)
        do { try validate() } catch {
            throw DecodingError.dataCorruptedError(
                forKey: .commands, in: values, debugDescription: error.localizedDescription)
        }
    }

    fileprivate func validate() throws {
        guard Set(commands.map(\.id)).count == commands.count else {
            throw Failure.message("Two AI commands share the same identifier.")
        }
        for command in commands { try command.checkContent() }
    }
}

/// What other Macs can use. Each Mac decides whether to send text to a provider, and keeps its own API key.
public struct SharedAssistant: Codable, Equatable {
    private let defaultModel: ModelChoice
    private let models: [String: ModelChoice]
    private let commands: [AICommand]

    public init(_ assistant: AssistantPreferences, _ commands: AICommandPreferences) {
        defaultModel = assistant.defaultModel
        models = assistant.models
        self.commands = commands.commands
    }

    public func applying(
        to assistant: AssistantPreferences
    ) throws -> (assistant: AssistantPreferences, commands: AICommandPreferences) {
        var assistant = assistant, next = AICommandPreferences()
        assistant.defaultModel = defaultModel
        assistant.models = models
        next.commands = commands
        try next.validate()
        return (assistant, next)
    }
}
