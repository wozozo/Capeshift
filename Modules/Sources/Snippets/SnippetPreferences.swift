import CommandAPI
import Foundation

public struct SnippetPreferences: Codable, Equatable {
    public internal(set) var enabled = false
    public internal(set) var excluded = ["com.apple.Passwords", "com.apple.keychainaccess", "com.apple.finder"]
    public internal(set) var snippets = [Snippet]()

    public init() {}

    // Reported as a decoding error so that Store never overwrites a file with invalid snippets.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decode(Bool.self, forKey: .enabled)
        excluded = try values.decode([String].self, forKey: .excluded)
        snippets = try values.decode([Snippet].self, forKey: .snippets)
        do { try validate() } catch {
            throw DecodingError.dataCorruptedError(
                forKey: .snippets, in: values, debugDescription: error.localizedDescription)
        }
    }

    /// What other Macs can use. Automatic expansion needs access on each Mac, so it stays.
    public struct Shared: Codable, Equatable {
        var excluded: [String]
        var snippets: [Snippet]
    }

    public var shared: Shared { Shared(excluded: excluded, snippets: snippets) }

    public func applying(_ shared: Shared) throws -> Self {
        var next = self
        next.excluded = shared.excluded
        next.snippets = shared.snippets
        try next.validate()
        return next
    }

    func validate() throws {
        guard Set(snippets.map(\.id)).count == snippets.count else {
            throw Failure.message("Two snippets share the same identifier.")
        }
        for (index, snippet) in snippets.enumerated() {
            try snippet.checkContent()
            try snippet.checkKeyword(against: snippets[..<index])
        }
    }

    /// Exact keyword matches first, then name prefixes, then other matches, each by name.
    public func search(_ query: String) -> [Snippet] {
        func rank(_ snippet: Snippet) -> Int? {
            if snippet.keyword?.caseInsensitiveCompare(query) == .orderedSame { return 0 }
            if query.isEmpty || snippet.name.range(of: query, options: [.caseInsensitive, .anchored]) != nil {
                return 1
            }
            let fields = [snippet.name, snippet.text, snippet.keyword ?? ""]
            return fields.contains { $0.range(of: query, options: .caseInsensitive) != nil } ? 2 : nil
        }
        let ranked: [(rank: Int, snippet: Snippet)] = snippets.compactMap { snippet in
            rank(snippet).map { ($0, snippet) }
        }
        return ranked.sorted { a, b in
            a.rank != b.rank
                ? a.rank < b.rank : a.snippet.name.localizedStandardCompare(b.snippet.name) == .orderedAscending
        }.map(\.snippet)
    }

    /// Adds the snippet, or replaces the one with the same identifier.
    mutating func put(_ snippet: Snippet) throws {
        var snippet = snippet
        if snippet.keyword?.isEmpty == true { snippet.keyword = nil }
        try snippet.checkContent()
        try snippet.checkKeyword(against: snippets.filter { $0.id != snippet.id })
        if let index = snippets.firstIndex(where: { $0.id == snippet.id }) {
            snippets[index] = snippet
        } else {
            snippets.append(snippet)
        }
    }

    /// Imports Raycast's snippet export. Nothing changes unless every item can be read.
    mutating func merge(_ data: Data) throws -> SnippetImport {
        struct Item: Decodable {
            var name: String
            var text: String
            var keyword: String?
        }
        let items: [Item]
        do { items = try JSONDecoder().decode([Item].self, from: data) } catch {
            throw Failure.message("This file isn’t a snippet export. Each item needs a name and text.")
        }
        let snippets = items.map { Snippet(name: $0.name, text: $0.text, keyword: $0.keyword) }
        for snippet in snippets {
            switch snippet.contentProblem {
            case nil: break
            case .name: throw Failure.message("An item in this file has no name.")
            case .text: throw Failure.message("An item in this file has no text.")
            case .length: throw Failure.message("An item in this file is longer than 65,536 characters.")
            }
        }
        return merge(snippets)
    }

    /// Adds Raycast's snippets and keeps the existing ones. Items without a name or text, or too long, are left out.
    mutating func merge(_ items: [Snippet]) -> SnippetImport {
        var next = snippets
        var result = SnippetImport()
        for item in items {
            var snippet = item
            snippet.text = SnippetTemplate.converted(item.text)
            if snippet.keyword?.isEmpty == true { snippet.keyword = nil }
            guard snippet.contentProblem == nil else {
                result.invalid += 1
                continue
            }
            // An earlier import may have kept the older dates.
            let twins = next.filter { $0.name == snippet.name && SnippetTemplate.converted($0.text) == snippet.text }
            if twins.contains(where: { $0.keyword == snippet.keyword }) {
                result.skipped += 1
                continue
            }
            if (try? snippet.checkKeyword(against: next)) == nil {
                if !twins.isEmpty {
                    result.skipped += 1
                    continue
                }
                snippet.keyword = nil
                result.withoutKeyword += 1
            }
            next.append(snippet)
            result.added += 1
        }
        snippets = next
        return result
    }
}

public struct SnippetImport: Equatable {
    /// `skipped` are already saved. `invalid` have no name or text, or are too long.
    var added = 0, skipped = 0, withoutKeyword = 0, invalid = 0

    public var summary: String {
        var summary = "Imported \(added), skipped \(skipped)."
        if invalid > 0 { summary += " \(invalid) left out: no name or text, or too long." }
        switch withoutKeyword {
        case 0: return summary
        case 1: return summary + " 1 was added without its keyword."
        default: return summary + " \(withoutKeyword) were added without their keyword."
        }
    }
}

extension Snippet {
    static let maxLength = 65_536

    enum ContentProblem { case name, text, length }

    var contentProblem: ContentProblem? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .name }
        if text.isEmpty { return .text }
        return text.count > Self.maxLength ? .length : nil
    }

    func checkContent() throws {
        switch contentProblem {
        case nil: break
        case .name: throw Failure.message("Enter a name.")
        case .text: throw Failure.message("Enter the text.")
        case .length: throw Failure.message("Text can be up to 65,536 characters.")
        }
    }

    /// Keywords expand as soon as they’re typed, so one can’t start with another.
    func checkKeyword(against others: some Sequence<Snippet>) throws {
        guard let keyword else { return }
        guard !keyword.isEmpty,
            keyword.unicodeScalars.allSatisfy({
                (0x21...0x7E).contains($0.value) && !"'\"`".unicodeScalars.contains($0)
            })
        else {
            throw Failure.message("Keywords can use letters, numbers and symbols, but not spaces, quotes or backticks.")
        }
        if let other = others.first(where: {
            $0.keyword.map { keyword.hasPrefix($0) || $0.hasPrefix(keyword) } ?? false
        }) {
            throw Failure.message("This keyword overlaps with “\(other.name)”.")
        }
    }
}
