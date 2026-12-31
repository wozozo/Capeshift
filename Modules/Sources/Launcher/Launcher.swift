import AppKit
import CommandAPI

public let openApp = Action(
    Descriptor(
        "app.open", "Open Application", "app", input: .app,
        visible: false)
) { value, _ in
    guard case .app(let url) = value else { throw Failure.invalid }
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = true
    configuration.createsNewApplicationInstance = false
    _ = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
    return .none
}

public let toggleApp = Action(
    Descriptor("app.toggle", "Toggle Application", "app", input: .app, output: .visibility, visible: false)
) { value, context in
    guard case .app(let url) = value else { throw Failure.invalid }
    if try await hideIfFrontmost(url, context: context) { return .visibility(false) }
    _ = try await openApp.run(value, context)
    return .visibility(true)
}

@MainActor private func hideIfFrontmost(_ url: URL, context: Invocation) async throws -> Bool {
    guard let app = NSWorkspace.shared.frontmostApplication,
        app.processIdentifier == context.frontPID, !app.isHidden
    else { return false }

    // Discord and similar launchers run an updated copy outside /Applications.
    if app.bundleURL?.resolvingSymlinksInPath().path != url.resolvingSymlinksInPath().path {
        guard let id = app.bundleIdentifier, Bundle(url: url)?.bundleIdentifier == id else { return false }
    }

    if !app.hide() {
        // The visibility change can arrive after the hide request returns.
        try await Task.sleep(for: .milliseconds(200))
        guard app.isHidden || app.isTerminated else { throw Failure.message("Couldn’t hide the application.") }
    }
    return true
}

public enum WebSearch: String, CaseIterable, Codable, Sendable {
    case google = "Google"
    case youtube = "YouTube"
    case duckduckgo = "DuckDuckGo"

    func url(for term: String) -> URL? {
        var parts = URLComponents()
        parts.scheme = "https"
        switch self {
        case .google:
            parts.host = "www.google.com"
            parts.path = "/search"
        case .youtube:
            parts.host = "www.youtube.com"
            parts.path = "/results"
        case .duckduckgo:
            parts.host = "duckduckgo.com"
            parts.path = "/"
        }
        parts.queryItems = [URLQueryItem(name: self == .youtube ? "search_query" : "q", value: term)]
        // Search engines decode literal plus signs as spaces.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return parts.url
    }

    private func descriptor(_ title: String) -> Descriptor {
        Descriptor("web.\(rawValue.lowercased())", title, "globe", input: .text, visible: false)
    }

    public var action: Action {
        Action(descriptor("Search \(rawValue)")) { value, _ in
            guard case .text(let term) = value, let url = url(for: term) else { throw Failure.invalid }
            guard await MainActor.run(body: { NSWorkspace.shared.open(url) }) else {
                throw Failure.message("Couldn’t open the browser.")
            }
            return .none
        }
    }

    func candidate(_ term: String) -> Candidate {
        Candidate(descriptor("Search \(rawValue) for “\(term)”"), value: .text(term), verb: "Search")
    }
}

@MainActor public final class Launcher {
    public var preferences = SearchPreferences()
    /// The IDs of the apps and commands that the user turned off.
    public var disabled = Set<String>()
    public private(set) var apps = [Candidate]()
    private var usage = UserDefaults.standard.dictionary(forKey: "frequency") as? [String: Int] ?? [:]
    public init() {}

    public func refresh() async {
        apps = await Task.detached(priority: .utility) {
            let fm = FileManager.default
            let urls = findApps(
                in: [
                    "/Applications", "/System/Applications", fm.homeDirectoryForCurrentUser.path + "/Applications",
                    "/System/Library/CoreServices/Applications",
                    // Safari is here. /Applications has only a hidden link to it.
                    "/System/Cryptexes/App/System/Applications",
                ], homebrew: ["/opt/homebrew/opt", "/usr/local/opt"])
            let finder = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
            let result = ([finder] + urls).map { url in
                let title = fm.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
                let name = url.deletingPathExtension().lastPathComponent
                return Candidate(
                    Descriptor(
                        "app.open", title, "app", aliases: [name] + spotlightNames(of: url),
                        input: .app), value: .app(url))
            }
            return result.sorted { $0.info.title.localizedStandardCompare($1.info.title) == .orderedAscending }
        }.value
    }

    public func record(_ item: Candidate, result: Value = .none) {
        if case .visibility(false) = result { return }
        usage[item.id, default: 0] += 1
        UserDefaults.standard.set(usage, forKey: "frequency")
    }

    /// `links` are found like apps. `keyword` and `named` already contain a term from the query: `keyword` takes the
    /// place of the default Web search, and `named` ranks as a prefix match. A Web search keyword replaces
    /// `keyword`.
    public func search(
        _ query: String, commands: [Descriptor], value: Value,
        links: [Candidate] = [], keyword: Candidate? = nil, named: [Candidate] = []
    ) -> [Candidate] {
        var pool = commands.filter { $0.input == value.kind }.map { Candidate($0, value: value) }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = term.lowercased()
        let canSearchWeb = preferences.webEnabled && value.kind == .none && !term.isEmpty
        if value.kind == .none { pool += apps }
        if !key.isEmpty { pool += links }
        if value.kind == .none { pool.removeAll { disabled.contains($0.id) } }
        let webKeyword = canSearchWeb ? preferences.explicitSearch(term) : nil
        let explicit = webKeyword ?? keyword
        var ranked = pool.compactMap { item -> (Candidate, Int, Int)? in
            if key.isEmpty && item.info.group != nil { return nil }
            let rank =
                key.isEmpty
                ? 0
                : ([item.info.title] + item.info.aliases)
                    .map { match(key, $0.lowercased()) }.max() ?? 0
            guard key.isEmpty || rank >= (explicit == nil ? 1 : 3) else { return nil }
            return (item, rank, usage[item.id, default: 0])
        }
        let noMatches = ranked.isEmpty
        ranked += named.map { ($0, 3, usage[$0.id, default: 0]) }
        // Frequent hotkey use must not push grouped commands ahead of apps that match equally well.
        var results = ranked.sorted { a, b in
            if a.1 != b.1 { return a.1 > b.1 }
            let secondary = a.0.info.group != nil
            return secondary == (b.0.info.group != nil) ? a.2 > b.2 : !secondary
        }.map(\.0)
        if let explicit {
            results.append(explicit)
        } else if canSearchWeb, preferences.mode == .always || (preferences.mode == .fallback && noMatches) {
            results.append(preferences.engine.candidate(term))
        }
        return results
    }
}

/// Homebrew formulas keep their apps at the top of `opt/<formula>`, a link that stays the same across upgrades. One is
/// added only if the same app isn’t there yet, so that a second copy or version doesn’t compete with it.
func findApps(in roots: [String], homebrew: [String]) -> [URL] {
    let fm = FileManager.default
    func isApp(_ url: URL) -> Bool { url.pathExtension == "app" && url.lastPathComponent != "Capeshift.app" }
    var apps = [URL]()
    for root in roots {
        guard
            let files = fm.enumerator(
                at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { continue }
        while let url = files.nextObject() as? URL { if isApp(url) { apps.append(url) } }
    }
    func identity(_ url: URL) -> String { Bundle(url: url)?.bundleIdentifier ?? url.resolvingSymlinksInPath().path }
    var seen = Set(apps.map(identity))
    for root in homebrew {
        for formula in ((try? fm.contentsOfDirectory(atPath: root)) ?? []).sorted() {
            let folder = root + "/" + formula
            apps += ((try? fm.contentsOfDirectory(atPath: folder)) ?? []).map {
                URL(fileURLWithPath: folder + "/" + $0)
            }.filter { isApp($0) && seen.insert(identity($0)).inserted }
        }
    }
    return apps
}

/// The name that Finder shows and the app's other names, such as iCal for Calendar. `FileManager.displayName` uses
/// Capeshift's own language, which is always English.
private func spotlightNames(of url: URL) -> [String] {
    guard let item = MDItemCreateWithURL(nil, url as CFURL) else { return [] }
    let shown = MDItemCopyAttribute(item, kMDItemDisplayName) as? String
    let others = MDItemCopyAttribute(item, "kMDItemAlternateNames" as CFString) as? [String] ?? []
    // Some system apps leave placeholders such as ALTERNATE_NAME_1 where a language has no other name.
    return ([shown].compactMap { $0 } + others.filter { !$0.hasPrefix("ALTERNATE_NAME") })
        .map { $0.replacingOccurrences(of: ".app", with: "") }
}

func match(_ key: String, _ name: String) -> Int {
    if name == key { return 4 }
    if name.hasPrefix(key) { return 3 }
    if name.contains(key) { return 2 }
    var remaining = key[...]
    for letter in name where remaining.first == letter { remaining.removeFirst() }
    return remaining.isEmpty ? 1 : 0
}
