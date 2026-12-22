import CommandAPI
import Foundation

/// A quicklink from Raycast, as written there.
public struct ImportedQuicklink {
    let name: String
    let link: String
    let keyword: String?
    /// Whether it opens in a chosen app, which Capeshift doesn’t support.
    let opensWith: Bool

    public init(name: String, link: String, keyword: String?, opensWith: Bool) {
        self.name = name
        self.link = link
        self.keyword = keyword
        self.opensWith = opensWith
    }
}

public struct QuicklinkImport: Equatable {
    /// `existing` are already saved.
    public var added = 0, existing = 0, skipped = 0
    /// What was skipped or left out, and why.
    public var details = [String]()

    public var summary: String { "Added \(added), already saved \(existing), skipped \(skipped)." }
}

extension QuicklinkPreferences {
    /// Adds Raycast's quicklinks and keeps the existing ones.
    mutating func merge(_ items: [ImportedQuicklink], reserved: Set<String>) -> QuicklinkImport {
        var result = QuicklinkImport()
        for item in items {
            do {
                let (address, simplified) = try RaycastLink.converted(item.link)
                var link = Quicklink(
                    name: item.name.trimmingCharacters(in: .whitespacesAndNewlines), link: address,
                    keyword: item.keyword.flatMap { $0.isEmpty ? nil : $0 })
                guard (try? link.checkContent()) != nil else { throw Failure.message("The link isn’t valid.") }
                if links.contains(where: { $0.name == link.name && $0.link == link.link }) {
                    result.existing += 1
                    continue
                }
                if let keyword = link.keyword, (try? link.checkKeyword(against: links, reserved: reserved)) == nil {
                    link.keyword = nil
                    let reason = keyword.contains(where: \.isWhitespace) ? "can’t be used" : "is already in use"
                    result.details.append("\(link.name): Added without its keyword, which \(reason).")
                }
                if simplified {
                    result.details.append("\(link.name): Added without the argument’s default or options.")
                }
                if item.opensWith { result.details.append("\(link.name): Added without its app.") }
                links.append(link)
                result.added += 1
            } catch {
                result.skipped += 1
                result.details.append("\(item.name): Skipped. \(error.localizedDescription)")
            }
        }
        return result
    }
}

private enum RaycastLink {
    private static let unsupported: Set = [
        "clipboard", "date", "time", "datetime", "day", "uuid", "selection", "snippet", "ai", "cursor",
    ]

    /// Replaces a single argument with `{query}`. `simplified` tells whether its default or options were dropped.
    static func converted(_ link: String) throws -> (link: String, simplified: Bool) {
        let link = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !link.hasPrefix("/"), !link.hasPrefix("~"), !link.lowercased().hasPrefix("file:") else {
            throw Failure.message("Files and folders aren’t supported.")
        }
        var result = ""
        var rest = Substring(link)
        var arguments = Set<String>()
        var simplified = false
        while let open = rest.firstIndex(of: "{") {
            result += rest[..<open]
            rest = rest[open...].dropFirst()
            guard let end = closing(rest) else { throw Failure.message("The link isn’t valid.") }
            let body = rest[..<end].trimmingCharacters(in: .whitespaces)
            rest = rest[end...].dropFirst()
            let (name, extra) = try argument(body)
            // Arguments without a name each ask for their own text.
            arguments.insert(name ?? "\(arguments.count)\n")
            if extra { simplified = true }
            result += Quicklink.placeholder
        }
        guard arguments.count <= 1 else { throw Failure.message("Only one argument is supported.") }
        return (result + rest, simplified)
    }

    /// The brace that ends a placeholder. Quoted values can contain braces.
    private static func closing(_ text: Substring) -> Substring.Index? {
        var quoted = false
        return text.indices.first {
            if text[$0] == "\"" { quoted.toggle() }
            return !quoted && text[$0] == "}"
        }
    }

    /// The name of an argument, if it has one, and whether it has a default or options.
    private static func argument(_ body: String) throws -> (name: String?, extra: Bool) {
        // Quoted values could contain anything, so look only at what is around them.
        let outline = body.replacingOccurrences(of: "\"[^\"]*\"", with: "\"\"", options: .regularExpression)
        let word = String(outline.prefix { $0.isLetter || $0.isNumber }).lowercased()
        if unsupported.contains(word) { throw Failure.message("It uses {\(word)}.") }
        if outline.contains("|") { throw Failure.message("It changes the argument’s text.") }
        guard word == "argument" else {
            // The older form, such as {Query} or {Query:default}.
            let parts = body.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            let name = parts[0].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { throw Failure.message("The link isn’t valid.") }
            return (name, parts.count > 1)
        }
        let name = body.range(of: "\\bname\\s*=\\s*\"[^\"]*\"", options: .regularExpression).map {
            body[$0].split(separator: "\"", omittingEmptySubsequences: false)[1].trimmingCharacters(in: .whitespaces)
        }
        let extra = outline.range(of: "\\b(default|options)\\s*=", options: .regularExpression) != nil
        return (name.flatMap { $0.isEmpty ? nil : $0 }, extra)
    }
}
