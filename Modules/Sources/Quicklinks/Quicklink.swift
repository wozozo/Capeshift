import AppKit
import CommandAPI

/// A saved link. `{query}` in it stands for the text typed after its keyword or name.
public struct Quicklink: Codable, Identifiable, Equatable, Sendable {
    static let placeholder = "{query}"

    public let id: UUID
    public var name: String
    public var link: String
    public var keyword: String?

    public init(id: UUID = UUID(), name: String, link: String, keyword: String? = nil) {
        self.id = id
        self.name = name
        self.link = link
        self.keyword = keyword
    }

    var takesQuery: Bool { link.contains(Self.placeholder) }

    /// The address with the term in place of each `{query}`, encoded so it can’t change the rest of the address.
    func url(_ term: String?) -> URL? {
        guard takesQuery else { return URL(string: link) }
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let term = term?.addingPercentEncoding(withAllowedCharacters: safe) else { return nil }
        // Encode the rest of the link first, or characters in it that need encoding would encode the term twice.
        let token = UUID().uuidString
        guard let address = URL(string: link.replacingOccurrences(of: Self.placeholder, with: token)) else { return nil }
        return URL(string: address.absoluteString.replacingOccurrences(of: token, with: term))
    }

    func checkContent() throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.message("Enter a name.") }
        let plain = link.replacingOccurrences(of: Self.placeholder, with: "x")
        guard !plain.contains(where: { "{}".contains($0) }) else {
            throw Failure.message("Links can only use {query}.")
        }
        // “example.com:80” and “localhost:80” would otherwise read as links with their own scheme.
        guard let url = URL(string: plain), let scheme = url.scheme?.lowercased(), !scheme.contains("."),
            scheme != "localhost", !["http", "https"].contains(scheme) || url.host()?.isEmpty == false
        else { throw Failure.message("Enter a full link, such as https://example.com.") }
        guard !["file", "javascript"].contains(scheme) else {
            throw Failure.message("Links to files and scripts aren’t supported.")
        }
    }

    func checkKeyword(against others: some Sequence<Quicklink>, reserved: Set<String> = []) throws {
        guard let keyword else { return }
        guard !keyword.isEmpty, !keyword.contains(where: \.isWhitespace) else {
            throw Failure.message("Enter one word as the keyword.")
        }
        if reserved.contains(keyword.lowercased()) { throw Failure.message("This keyword is used by Web search.") }
        if let other = others.first(where: { $0.keyword?.lowercased() == keyword.lowercased() }) {
            throw Failure.message("This keyword is used by “\(other.name)”.")
        }
    }

    /// With a term, a candidate that opens the finished address. Without one, a link that takes a query fills the
    /// palette with its keyword or name.
    func candidate(_ term: String? = nil, reserved: Set<String> = []) -> Candidate? {
        let title = term.map { "\(name): “\($0)”" } ?? name
        let info = Descriptor(
            openQuicklink.info.id, title, "link", aliases: [keyword].compactMap { $0 }, input: .text, visible: false)
        let trigger = keyword.flatMap { reserved.contains($0.lowercased()) ? nil : $0 } ?? name
        let fill = takesQuery && term == nil ? trigger + " " : nil
        guard let address = fill == nil ? url(term)?.absoluteString : link else { return nil }
        return Candidate(info, value: .text(address), id: "quicklink.\(id)", verb: "Open", fill: fill)
    }
}

public let openQuicklink = Action(
    Descriptor("quicklink.open", "Open Quicklink", "link", input: .text, visible: false)
) { value, _ in
    guard case .text(let link) = value, let url = URL(string: link) else { throw Failure.invalid }
    guard await MainActor.run(body: { NSWorkspace.shared.open(url) }) else {
        throw Failure.message("No app can open this link.")
    }
    return .none
}
