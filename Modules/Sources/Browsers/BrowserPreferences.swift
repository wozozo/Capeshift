import CommandAPI
import Foundation

enum Destination: Codable, Hashable, Sendable {
    case prompt
    /// An app, by bundle identifier.
    case app(String)
    /// A Chrome profile, by directory name, which stays the same when the profile is renamed.
    case profile(String)
    /// A Chrome profile this Mac doesn’t have, by the name it has on another Mac.
    case named(String)

    static let safari = Destination.app("com.apple.Safari")
}

struct URLCondition: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable { case domain, prefix, contains }

    var kind: Kind
    var pattern: String

    var isValid: Bool {
        if kind == .contains { return !Self.withoutScheme(pattern).isEmpty }
        guard let host = components?.host else { return false }
        return !host.isEmpty && !host.contains("*")
    }

    func matches(_ url: URL) -> Bool {
        guard isValid else { return false }
        if kind == .contains {
            let link = Self.withoutScheme(url.absoluteString)
            // Links arrive percent-encoded, but people type the text they see.
            return [link, link.removingPercentEncoding ?? link].contains {
                $0.range(of: Self.withoutScheme(pattern), options: .caseInsensitive) != nil
            }
        }
        // Compare parsed hosts, so lookalikes such as example.com.evil.test never match.
        guard let link = URLComponents(url: url, resolvingAgainstBaseURL: true), let host = Self.host(link),
            let components, let expected = Self.host(components)
        else { return false }
        if kind == .domain { return host == expected || host.hasSuffix("." + expected) }
        return Self.withoutWWW(host) == Self.withoutWWW(expected)
            && Self.location(link).hasPrefix(Self.location(components))
    }

    private var components: URLComponents? {
        var text = Self.withoutScheme(pattern)
        // Subdomains always match, so a wildcard adds nothing.
        if kind == .domain, let wildcard = text.range(of: "^\\*?\\.", options: .regularExpression) {
            text.removeSubrange(wildcard)
        }
        guard text.range(of: "^[a-z][a-z0-9+.-]*://", options: [.regularExpression, .caseInsensitive]) == nil else {
            return nil
        }
        return URLComponents(string: "https://" + text)
    }

    private static func withoutScheme(_ text: String) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let scheme = text.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) else {
            return text
        }
        return String(text[scheme.upperBound...])
    }

    /// The host without the dot that a fully qualified name can end with.
    private static func host(_ components: URLComponents) -> String? {
        components.host.map { ($0.hasSuffix(".") ? String($0.dropLast()) : $0).lowercased() }
    }

    private static func withoutWWW(_ host: String) -> String {
        host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Everything after the host and port. Percent escapes mean the same in either case.
    private static func location(_ components: URLComponents) -> String {
        let text = (components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath)
            + (components.percentEncodedQuery.map { "?" + $0 } ?? "")
            + (components.percentEncodedFragment.map { "#" + $0 } ?? "")
        return text.replacing(#/%[0-9a-fA-F]{2}/#) { $0.output.uppercased() }
    }
}

struct BrowserRule: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name = ""
    var enabled = true
    var destination: Destination
    /// Any one of these is enough. Empty accepts every link.
    var conditions = [URLCondition]()
    /// Bundle identifiers of the apps a link may come from. Empty accepts every app.
    var sources = [String]()

    var isValid: Bool {
        !(conditions.isEmpty && sources.isEmpty) && conditions.allSatisfy(\.isValid)
    }

    func matches(_ url: URL, source: String?) -> Bool {
        enabled && isValid
            && (conditions.isEmpty || conditions.contains { $0.matches(url) })
            && (sources.isEmpty || source.map(sources.contains) == true)
    }
}

public struct BrowserPreferences: Codable, Equatable, Sendable {
    /// Where links go when no rule matches.
    var fallback = Destination.safari
    /// The choices in the prompt, in order. `nil` shows all of them.
    var shown: [Destination]?
    /// The profiles Chrome had when they were last read.
    var profiles = [ChromeProfile]()
    var rules = [BrowserRule]()

    public init() {}

    /// What other Macs can use. Profiles are named, because a directory can be another account on another Mac.
    public struct Shared: Codable, Equatable, Sendable {
        var fallback: Destination
        var shown: [Destination]?
        var rules: [BrowserRule]
    }

    public var shared: Shared {
        Shared(
            fallback: portable(fallback), shown: shown?.map(portable).withoutDuplicates,
            rules: rules.map { rule in
                var rule = rule
                rule.destination = portable(rule.destination)
                return rule
            })
    }

    public func applying(_ shared: Shared) throws -> Self {
        let all = [shared.fallback] + (shared.shown ?? []) + shared.rules.map(\.destination)
        guard !all.contains(where: { if case .profile = $0 { true } else { false } }),
            Set(shared.rules.map(\.id)).count == shared.rules.count
        else { throw Failure.message("Unsupported browser rules.") }
        var next = self
        next.fallback = local(shared.fallback, unless: fallback)
        if shared.shown != self.shared.shown {
            next.shown = shared.shown?.flatMap { item in
                let current = (shown ?? []).filter { if case .profile = $0 { portable($0) == item } else { false } }
                return current.isEmpty ? [local(item)] : current
            }.withoutDuplicates
        }
        next.rules = shared.rules.map { rule in
            var rule = rule
            rule.destination = local(rule.destination, unless: rules.first { $0.id == rule.id }?.destination)
            return rule
        }
        return next
    }

    /// Names the destinations whose profile is gone, and finds the named ones that are back.
    mutating func setProfiles(_ next: [ChromeProfile]) {
        let old = self
        profiles = next
        func update(_ item: Destination) -> Destination {
            if case .profile(let directory) = item, next.contains(where: { $0.directory == directory }) { return item }
            return local(old.portable(item))
        }
        fallback = update(fallback)
        shown = shown?.map(update).withoutDuplicates
        for index in rules.indices { rules[index].destination = update(rules[index].destination) }
    }

    private func portable(_ item: Destination) -> Destination {
        guard case .profile(let directory) = item else { return item }
        return .named(profiles.first { $0.directory == directory }?.name ?? directory)
    }

    /// Finds the profile with the name, unless `current` already stands for it. Several with that name are not a match.
    private func local(_ item: Destination, unless current: Destination? = nil) -> Destination {
        guard case .named(let name) = item else { return item }
        if let current, case .profile = current, portable(current) == item { return current }
        let matches = profiles.filter { $0.name == name }
        return matches.count == 1 ? .profile(matches[0].directory) : item
    }

    func destination(for url: URL, source: String?, choosing: Bool) -> Destination {
        if choosing { return .prompt }
        return rules.first { $0.matches(url, source: source) }?.destination ?? fallback
    }

    /// The destinations to try in order. Chrome would create a profile that no longer exists, so those are left out.
    func attempts(_ destination: Destination) -> [Destination] {
        var result = [Destination]()
        for item in [destination, fallback, .safari] where !result.contains(item) {
            switch item {
            case .prompt, .named: continue
            case .profile(let directory) where !profiles.contains { $0.directory == directory }: continue
            case .app, .profile: result.append(item)
            }
        }
        return result
    }
}

private extension [Destination] {
    var withoutDuplicates: Self {
        var seen = Set<Destination>()
        return filter { seen.insert($0).inserted }
    }
}
