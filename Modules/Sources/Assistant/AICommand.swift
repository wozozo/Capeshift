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
        return Candidate(info, value: .text(id.uuidString), id: "ai:\(id)")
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
        do {
            guard Set(commands.map(\.id)).count == commands.count else {
                throw Failure.message("Two AI commands share the same identifier.")
            }
            for command in commands { try command.checkContent() }
        } catch {
            throw DecodingError.dataCorruptedError(
                forKey: .commands, in: values, debugDescription: error.localizedDescription)
        }
    }
}
