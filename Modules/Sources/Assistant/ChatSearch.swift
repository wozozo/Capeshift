import Foundation

/// The web search of OpenCode, which costs money for each successful search.
enum ChatSearch {
    struct Result: Equatable {
        let url: String
        let title: String?
        let content: String?
        let published: Date?
    }

    enum Problem: Error, Equatable {
        case key, billing, off, region, unavailable, turnedOff

        var message: String {
            switch self {
            case .key: return "The API key can’t use web search."
            case .billing: return "OpenCode couldn’t charge for the search. Check billing in Console."
            case .off: return "Web search is off in your OpenCode workspace."
            case .region: return "Web search isn’t available in your region."
            case .unavailable: return "Web search is unavailable right now."
            case .turnedOff: return "Web search was turned off."
            }
        }

        /// Whether another search would fail the same way.
        var isFinal: Bool { self != .unavailable }

        /// Nil if the search worked.
        init?(status: Int) {
            switch status {
            case 200: return nil
            case 401, 403: self = .key
            case 402: self = .billing
            case 404: self = .off
            case 451: self = .region
            default: self = .unavailable
            }
        }
    }

    static let console = URL(string: "https://opencode.ai/console")

    static func request(_ query: String, key: String) throws -> URLRequest {
        var request = try authorized("", key: key)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["query": query])
        return request
    }

    /// Asks whether searches would work. This costs nothing.
    static func availability(key: String) throws -> URLRequest { try authorized("/provider", key: key) }

    private static func authorized(_ path: String, key: String) throws -> URLRequest {
        var request = try ModelRequest.identified("https://opencode.ai/console/api/websearch" + path)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 30
        return request
    }

    static func results(_ body: String) throws -> [Result] {
        struct Response: Decodable {
            struct Item: Decodable {
                struct Time: Decodable { let published: Double? }
                let url: String
                let title: String?
                let content: String?
                let time: Time?
            }
            let results: [Item]
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: Data(body.utf8)) else {
            throw Problem.unavailable
        }
        return response.results.map { item in
            Result(
                url: item.url, title: item.title, content: item.content,
                published: item.time?.published.map { Date(timeIntervalSince1970: $0 / 1000) })
        }
    }

    private static let separator = "\n\n"

    /// The first results whose titles and addresses fit the limit.
    static func fitting(_ results: [Result], limit: Int) -> [Result] {
        var used = 0
        return Array(
            zip(results, heads(results)).prefix { _, head in
                used += head.count + separator.count
                return used <= limit
            }.map(\.0))
    }

    private static func heads(_ results: [Result]) -> [String] {
        results.enumerated().map { index, result in
            ["\(index + 1). \((result.title ?? "Untitled").prefix(200))", result.url]
                + (result.published.map { ["Published: " + $0.formatted(.iso8601.year().month().day())] } ?? [])
        }.map { $0.joined(separator: "\n") + "\n" }
    }

    /// What the model reads. Passages are shortened so that the text of results that fit stays within the limit.
    static func text(_ results: [Result], limit: Int) -> String {
        guard !results.isEmpty else { return "No results." }
        let heads = heads(results)
        let used = heads.reduce(0) { $0 + $1.count } + separator.count * (results.count - 1)
        let passage = min(4000, max(0, limit - used) / results.count)
        return zip(heads, results).map { $0 + ($1.content ?? "").prefix(passage) }.joined(separator: separator)
    }
}
