import Foundation

public struct Snippet: Codable, Identifiable, Sendable, Equatable {
    public let id: UUID
    public var name: String
    public var text: String
    public var keyword: String?

    public init(id: UUID = UUID(), name: String, text: String, keyword: String? = nil) {
        self.id = id
        self.name = name
        self.text = text
        self.keyword = keyword
    }
}
