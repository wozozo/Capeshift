import Foundation

public protocol ImageReference: AnyObject, Sendable {}

public enum Kind: Sendable { case none, image, text, app, visibility }

public enum Value: Sendable {
    case none
    case image(any ImageReference)
    case text(String)
    case app(URL)
    case visibility(Bool)

    public var kind: Kind {
        switch self {
        case .none: return .none
        case .image: return .image
        case .text: return .text
        case .app: return .app
        case .visibility: return .visibility
        }
    }
}

public struct Invocation: Sendable {
    public var executionID = UUID()
    public var clipboardChangeCount: Int?
    public let display: UInt32
    public let frontPID: Int32?
    public init(display: UInt32, frontPID: Int32?) {
        self.display = display
        self.frontPID = frontPID
    }
}

/// A question the user answers before a command runs.
public struct Confirmation: Sendable, Equatable {
    public let message: String
    public let action: String
    public init(message: String, action: String) {
        self.message = message
        self.action = action
    }
}

public struct Descriptor: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let symbol: String
    public let aliases: [String]
    public let input: Kind
    public let output: Kind
    public let visible: Bool
    /// By default, only commands without an input. Others need candidates that keep the same value under their ID.
    public let allowsShortcut: Bool
    public let needsScreen: Bool
    public let completion: String?
    // Grouped commands share a submenu and stay out of the palette until the user searches.
    public let group: String?
    /// Whether a divider precedes the command in its submenu.
    public let startsSection: Bool
    public let confirmation: Confirmation?

    public init(
        _ id: String, _ title: String, _ symbol: String, aliases: [String] = [],
        input: Kind = .none, output: Kind = .none, visible: Bool = true,
        allowsShortcut: Bool? = nil, needsScreen: Bool = false, completion: String? = nil,
        group: String? = nil, startsSection: Bool = false, confirmation: Confirmation? = nil
    ) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.aliases = aliases
        self.input = input
        self.output = output
        self.visible = visible
        self.allowsShortcut = allowsShortcut ?? (input == .none)
        self.needsScreen = needsScreen
        self.completion = completion
        self.group = group
        self.startsSection = startsSection
        self.confirmation = confirmation
    }
}

public struct Action: Sendable {
    public let info: Descriptor
    public let run: @Sendable (Value, Invocation) async throws -> Value
    public init(_ info: Descriptor, run: @escaping @Sendable (Value, Invocation) async throws -> Value) {
        self.info = info
        self.run = run
    }
}

/// An input and its result, shown side by side in place of a row.
public struct Card: Sendable, Equatable {
    public let input: String
    public let inputLabel: String
    public let result: String
    public let resultLabel: String
    /// Shown between the two, such as the source of a rate.
    public let note: String?

    public init(input: String, inputLabel: String, result: String, resultLabel: String, note: String?) {
        self.input = input
        self.inputLabel = inputLabel
        self.result = result
        self.resultLabel = resultLabel
        self.note = note
    }
}

public struct Candidate: Identifiable, Sendable {
    public let info: Descriptor
    public let value: Value
    /// The label of the button that runs it, if not the usual one.
    public let verb: String?
    public let card: Card?
    /// Replaces the query instead of running the command.
    public let fill: String?
    private let ownID: String?
    public var id: String { ownID ?? icon?.path ?? info.id }
    public var allowsShortcut: Bool { info.allowsShortcut || icon != nil }
    public var icon: URL? {
        if case .app(let url) = value { return url }
        return nil
    }
    /// Pass an `id` when several candidates run the same command.
    public init(
        _ info: Descriptor, value: Value = .none, id: String? = nil, verb: String? = nil, card: Card? = nil,
        fill: String? = nil
    ) {
        self.info = info
        self.value = value
        self.verb = verb
        self.card = card
        self.fill = fill
        ownID = id
    }
}

public enum Failure: LocalizedError, Equatable {
    case permission, accessibility, automation, busy, invalid
    case message(String)
    public var errorDescription: String? {
        switch self {
        case .permission: return "Allow Screen Recording in System Settings."
        case .accessibility: return "Allow Accessibility in System Settings."
        case .automation: return "Allow Capeshift to control other apps in System Settings."
        case .busy: return "A capture is already in progress."
        case .invalid: return "This action isn’t available."
        case .message(let message): return message
        }
    }
}
