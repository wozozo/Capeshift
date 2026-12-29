import CommandAPI
import Foundation

public struct QuicklinkPreferences: Codable, Equatable {
    public internal(set) var links = [Quicklink]()

    public init() {}

    // Reported as a decoding error so that Store never overwrites a file with invalid links.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        links = try values.decode([Quicklink].self, forKey: .links)
        do { try validate() } catch {
            throw DecodingError.dataCorruptedError(
                forKey: .links, in: values, debugDescription: error.localizedDescription)
        }
    }

    private func validate() throws {
        guard Set(links.map(\.id)).count == links.count else {
            throw Failure.message("Two quicklinks share the same identifier.")
        }
        for (index, link) in links.enumerated() {
            try link.checkContent()
            try link.checkKeyword(against: links[..<index])
        }
    }
}

/// The candidates for a query. Launcher decides their order.
public struct QuicklinkMatches {
    /// Every link, to be found by name or keyword.
    public var links = [Candidate]()
    /// The link whose keyword starts the query, with the rest as its term.
    public var keyword: Candidate?
    /// The links whose name starts the query, with the rest as their term. Names that start a Web search are left out.
    public var named = [Candidate]()
}

/// Saved links. A change is kept only after it is saved.
@MainActor public final class QuicklinkLibrary: ObservableObject {
    @Published public private(set) var preferences: QuicklinkPreferences
    /// The link open in the editor.
    @Published var draft: Quicklink?
    /// Why the saved links couldn’t be read. Every change is refused then, so the file is never overwritten.
    public let issue: String?
    private let reserved: () -> Set<String>
    private let save: (QuicklinkPreferences) throws -> Void

    /// Pass `nil` when the saved links can’t be read. `reserved` gives the lowercase words that start a Web search.
    public init(
        _ preferences: QuicklinkPreferences?, issue: String? = nil, reserved: @escaping () -> Set<String>,
        save: @escaping (QuicklinkPreferences) throws -> Void
    ) {
        self.preferences = preferences ?? QuicklinkPreferences()
        self.issue = preferences == nil ? issue ?? "Couldn’t read your quicklinks. Saving is disabled." : issue
        self.reserved = reserved
        self.save = save
    }

    /// Whether the open link differs from its saved version, or from an empty one if it is new.
    public var editing: Bool {
        guard let draft else { return false }
        return draft != preferences.links.first { $0.id == draft.id } ?? Quicklink(id: draft.id, name: "", link: "")
    }

    /// In lowercase.
    public var keywords: Set<String> { Set(preferences.links.compactMap { $0.keyword?.lowercased() }) }

    /// Adds the link, or replaces the one with the same identifier.
    func put(_ link: Quicklink) throws {
        var link = link
        link.name = link.name.trimmingCharacters(in: .whitespacesAndNewlines)
        link.link = link.link.trimmingCharacters(in: .whitespacesAndNewlines)
        if link.keyword?.isEmpty == true { link.keyword = nil }
        try link.checkContent()
        try update { next in
            let index = next.links.firstIndex { $0.id == link.id }
            // A clash that sync caused must not block edits to the rest of the link.
            let kept = index.map { next.links[$0].keyword == link.keyword } ?? false
            try link.checkKeyword(against: next.links.filter { $0.id != link.id }, reserved: kept ? [] : reserved())
            if let index { next.links[index] = link } else { next.links.append(link) }
        }
    }

    func remove(_ id: UUID) throws { try update { $0.links.removeAll { $0.id == id } } }

    /// Adds quicklinks from Raycast, saved together, and keeps the existing ones.
    public func merge(_ items: [ImportedQuicklink]) throws -> QuicklinkImport {
        try update { $0.merge(items, reserved: reserved()) }
    }

    public func matches(_ query: String) -> QuicklinkMatches {
        let reserved = reserved()
        var result = QuicklinkMatches(links: preferences.links.compactMap { $0.candidate(reserved: reserved) })
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        func term(after start: String) -> String? {
            guard let end = query.range(of: start, options: [.caseInsensitive, .anchored])?.upperBound,
                end < query.endIndex, query[end].isWhitespace
            else { return nil }
            return query[end...].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let links = preferences.links.filter(\.takesQuery)
        for link in links {
            guard let keyword = link.keyword, let term = term(after: keyword) else { continue }
            result.keyword = link.candidate(term)
            return result
        }
        let named = links.filter { !reserved.contains($0.name.lowercased()) }.compactMap { link in term(after: link.name).map { (link, $0) } }
        let longest = named.map { $0.0.name.count }.max()
        result.named = named.filter { $0.0.name.count == longest }.compactMap { $0.0.candidate($0.1) }
        return result
    }

    /// Takes settings that `commit` saves, possibly together with others.
    public func replace(_ next: QuicklinkPreferences, commit: () throws -> Void) throws {
        if let issue { throw Failure.message(issue) }
        try commit()
        // Saving an unchanged draft must not bring back the old version.
        if !editing, let id = draft?.id, preferences.links.contains(where: { $0.id == id }) {
            draft = next.links.first { $0.id == id }
        }
        preferences = next
    }

    private func update<T>(_ change: (inout QuicklinkPreferences) throws -> T) throws -> T {
        if let issue { throw Failure.message(issue) }
        var next = preferences
        let result = try change(&next)
        try save(next)
        preferences = next
        return result
    }
}
