import Foundation

struct MeetingLink: Equatable, Sendable {
    enum Service: String, Sendable { case zoom = "Zoom", meet = "Google Meet", teams = "Teams" }

    let service: Service
    let url: URL

    /// Fails unless the URL joins a meeting. Zoom invitations also link to phone numbers and help pages.
    init?(_ url: URL) {
        guard url.scheme?.lowercased() == "https", let host = url.host()?.lowercased() else { return nil }
        let path = url.pathComponents.dropFirst()
        guard let first = path.first, let second = path.dropFirst().first ?? path.first else { return nil }
        if ["zoom.us", "zoom.com", "zoomgov.com"].contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            guard ["j", "w", "s", "my"].contains(first), path.count > 1 else { return nil }
            service = .zoom
        } else if host == "meet.google.com" {
            let code = first.range(of: "^[a-z]{3}-[a-z]{4}-[a-z]{3}$", options: .regularExpression) != nil
            guard code || (first == "lookup" && path.count > 1) else { return nil }
            service = .meet
        } else if ["teams.microsoft.com", "teams.microsoft.us", "teams.live.com"]
            .contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            guard (first == "meet" && path.count > 1) || (first == "l" && second == "meetup-join" && path.count > 2)
            else { return nil }
            service = .teams
        } else {
            return nil
        }
        self.url = url
    }

    /// Checks the texts in order and returns the first meeting link.
    static func first(in texts: [String?]) -> MeetingLink? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
        for case let text? in texts {
            // Some calendars store notes as HTML.
            let text = text.replacingOccurrences(of: "&amp;", with: "&")
                .replacingOccurrences(of: "[<>]|&nbsp;", with: " ", options: .regularExpression)
            for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let url = match.url, let link = MeetingLink(unwrapped(url)) { return link }
            }
        }
        return nil
    }

    /// The URL that opens the service’s app, or `nil` when the browser has to join.
    var appURL: URL? {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        switch service {
        case .meet: return nil
        case .teams: parts.scheme = "msteams"
        case .zoom:
            // Personal links and webinars have no number to pass to the app.
            let path = url.pathComponents
            guard path.count == 3, path[1] == "j", path[2].allSatisfy({ $0.isASCII && $0.isNumber }) else {
                return nil
            }
            parts.scheme = "zoommtg"
            parts.path = "/join"
            parts.percentEncodedQuery = ["action=join", "confno=" + path[2], parts.percentEncodedQuery]
                .compactMap { $0 }.joined(separator: "&")
        }
        return parts.url
    }

    /// Mail and calendar services wrap links in redirects, sometimes more than once.
    private static func unwrapped(_ url: URL) -> URL {
        var url = url
        for _ in 0..<5 {
            let names: [String]
            if url.host()?.lowercased().hasSuffix(".safelinks.protection.outlook.com") == true {
                names = ["url"]
            } else if url.host()?.lowercased() == "www.google.com", url.path() == "/url" {
                names = ["q", "url"]
            } else {
                return url
            }
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            guard let target = names.lazy.compactMap({ name in items.first { $0.name == name }?.value }).first,
                  let next = URL(string: target) else { return url }
            url = next
        }
        return url
    }
}
