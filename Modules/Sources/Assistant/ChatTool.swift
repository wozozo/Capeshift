import CommandAPI
import Foundation

/// What a model can do while it answers in a chat.
enum ChatTool: String, CaseIterable {
    case search = "web_search"
    case question = "ask_user_question"

    static let maxQuery = 500
    static let optionCount = 2...6

    struct Definition: Encodable {
        struct Function: Encodable {
            let name: String
            let description: String
            let parameters: JSONValue
        }

        let type = "function"
        let function: Function
    }

    var definition: Definition {
        switch self {
        case .search:
            return define(
                "Search the public web. Returns up to 8 results, each with a URL, a title, and matching passages.",
                ["query": .object(["type": "string", "minLength": 1, "maxLength": .number(Self.maxQuery)])])
        case .question:
            return define(
                "Ask the user one multiple-choice question and wait for the answer. The user can also type another answer.",
                [
                    "question": .object(["type": "string"]),
                    "options": .object([
                        "type": "array", "items": .object(["type": "string"]),
                        "minItems": .number(Self.optionCount.lowerBound), "maxItems": .number(Self.optionCount.upperBound),
                    ]),
                ])
        }
    }

    private func define(_ description: String, _ properties: [String: JSONValue]) -> Definition {
        Definition(
            function: .init(
                name: rawValue, description: description,
                parameters: .object([
                    "type": "object", "properties": .object(properties),
                    "required": .array(properties.keys.sorted().map(JSONValue.string)),
                ])))
    }

    /// The search terms in the arguments of a call. Throws a reason for the model.
    static func query(_ arguments: String) throws -> String {
        struct Arguments: Decodable { let query: String }
        let query = trimmed(try read(Arguments.self, arguments).query)
        guard (1...maxQuery).contains(query.count) else {
            throw Failure.message("The query must have 1 to \(maxQuery) characters.")
        }
        return query
    }

    /// The question in the arguments of a call. Throws a reason for the model.
    static func question(_ arguments: String) throws -> (text: String, options: [String]) {
        struct Arguments: Decodable {
            let question: String
            let options: [String]
        }
        let arguments = try read(Arguments.self, arguments)
        let text = trimmed(arguments.question), options = arguments.options.map(trimmed)
        guard !text.isEmpty, optionCount.contains(options.count), !options.contains(""),
            Set(options).count == options.count
        else { throw Failure.message("Ask one question with 2 to 6 different options.") }
        return (text, options)
    }

    private static func read<T: Decodable>(_ type: T.Type, _ arguments: String) throws -> T {
        do { return try JSONDecoder().decode(type, from: Data(arguments.utf8)) } catch {
            throw Failure.message("The arguments can’t be read.")
        }
    }

    private static func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// The schema of a tool. Encoders leave the keys of dictionaries as they are, unlike those of other types.
enum JSONValue: Encodable, ExpressibleByStringLiteral, ExpressibleByIntegerLiteral {
    case string(String), number(Int), array([JSONValue]), object([String: JSONValue])

    init(stringLiteral value: String) { self = .string(value) }
    init(integerLiteral value: Int) { self = .number(value) }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}
