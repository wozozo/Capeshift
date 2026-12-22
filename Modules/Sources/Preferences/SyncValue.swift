import CommandAPI
import Foundation

/// Settings of a feature as JSON, so that syncing doesn’t depend on the feature.
public enum SyncValue: Codable, Equatable, Sendable {
    case bool(Bool), int(Int), string(String), array([SyncValue]), object([String: SyncValue])

    public init(_ value: some Encodable) throws {
        self = try JSONDecoder().decode(Self.self, from: JSONEncoder().encode(value))
    }

    public func decode<T: Decodable>(_ type: T.Type) throws -> T {
        do { return try JSONDecoder().decode(type, from: JSONEncoder().encode(self)) } catch is DecodingError {
            throw Failure.message("Unsupported settings in the sync folder.")
        }
    }

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let bool = try? value.decode(Bool.self) {
            self = .bool(bool)
        } else if let int = try? value.decode(Int.self) {
            self = .int(int)
        } else if let string = try? value.decode(String.self) {
            self = .string(string)
        } else if let array = try? value.decode([SyncValue].self) {
            self = .array(array)
        } else {
            self = .object(try value.decode([String: SyncValue].self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    /// Describes the change by the items with an identifier, and names the ones that would be lost.
    func changes(to next: SyncValue) -> String? {
        guard self != next else { return nil }
        let old = items, new = next.items
        let removed = old.filter { new[$0.key] == nil }.values
        let names = removed.compactMap(\.name).sorted().joined(separator: ", ")
        let counts = [
            (new.keys.filter { old[$0] == nil }.count, "added"), (removed.count, "removed"),
            (new.filter { old[$0.key] != nil && old[$0.key] != $0.value }.count, "changed"),
        ]
        var parts = counts.filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        if !names.isEmpty, let index = parts.firstIndex(where: { $0.hasSuffix("removed") }) { parts[index] += " (\(names))" }
        if rest != next.rest { parts.append("settings changed") }
        return parts.isEmpty ? "order changed" : parts.joined(separator: ", ")
    }

    private var fields: [String: SyncValue] { if case .object(let fields) = self { fields } else { [:] } }
    private var elements: [SyncValue] { if case .array(let elements) = self { elements } else { [] } }
    private var text: String? { if case .string(let text) = self { text } else { nil } }
    private var name: String? { fields["name"]?.text.flatMap { $0.isEmpty ? nil : $0 } }
    private var holdsItems: Bool { elements.contains { $0.fields["id"] != nil } }

    private var items: [String: SyncValue] {
        fields.values.flatMap(\.elements).reduce(into: [:]) { result, item in
            if let id = item.fields["id"]?.text { result[id] = item }
        }
    }

    private var rest: [String: SyncValue] { fields.filter { !$0.value.holdsItems && $0.value != .array([]) } }
}
