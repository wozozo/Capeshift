import CommandAPI
import Foundation

/// A model that OpenCode Go offers for text.
struct ModelInfo: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    /// The levels of reasoning it accepts, from low to high.
    let efforts: [String]
    /// Whether the provider may train on the text. Nil if unknown.
    let trains: Bool?
    /// Whether the provider keeps nothing. Nil if unknown.
    let zdr: Bool?
    /// How many tokens it accepts. Nil if unknown.
    var limit: Int?
    /// Whether it accepts a temperature. Nil if unknown.
    var temperature: Bool?
    /// Whether it can call tools. Nil if unknown.
    var tools: Bool?

    /// Reads the list, without the models that aren’t for text and those that can’t be read.
    static func parse(_ data: Data) throws -> [ModelInfo] {
        let list = try? JSONDecoder().decode(ModelList.self, from: data)
        let models = (list?.data ?? []).compactMap(\.model).filter { $0.type == "chat" }
        // An empty list would make every saved model look unavailable.
        guard !models.isEmpty else { throw Failure.message("Couldn’t read the list of models.") }
        return models.map {
            ModelInfo(
                id: $0.id, name: $0.name, efforts: $0.capabilities?.reasoning?.effort ?? [], trains: $0.go?.training,
                zdr: $0.go?.zdr, limit: $0.limit?.input ?? $0.limit?.context,
                temperature: $0.capabilities?.temperature, tools: $0.capabilities?.tools?.supported)
        }
    }

    /// Chooses this model. An effort it doesn’t accept is dropped.
    func choice(keeping effort: String?) -> ModelChoice {
        ModelChoice(id: id, name: name, effort: effort.flatMap { efforts.contains($0) ? $0 : nil })
    }
}

private struct ModelList: Decodable {
    struct Entry: Decodable {
        let model: Model?
        init(from decoder: Decoder) throws { model = try? Model(from: decoder) }
    }

    struct Model: Decodable {
        struct Capabilities: Decodable {
            struct Reasoning: Decodable { let effort: [String]? }
            struct Tools: Decodable { let supported: Bool? }
            let reasoning: Reasoning?
            let tools: Tools?
            let temperature: Bool?
        }

        struct Terms: Decodable {
            let training: Bool?
            let zdr: Bool?
        }

        struct Limit: Decodable {
            let context: Int?
            /// Some models accept less than their whole context.
            let input: Int?
        }

        let id: String
        let name: String
        let type: String
        let capabilities: Capabilities?
        let go: Terms?
        let limit: Limit?
    }

    let data: [Entry]
}
