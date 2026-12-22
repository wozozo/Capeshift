import AppKit
import CommandAPI

/// Something a link can open in.
struct BrowserOption: Identifiable, Equatable {
    let destination: Destination
    let name: String
    /// Tells profiles of the same browser apart.
    let badge: String?
    /// Shown instead of the badge.
    var picture: Data?
    let app: URL

    var id: Destination { destination }
}

extension Destination {
    /// Tells which profile to add or rename when this Mac doesn’t have it.
    var missingName: String? {
        if case .named(let name) = self { "\(name) (Chrome, not on this Mac)" } else { nil }
    }
}

@MainActor enum InstalledBrowsers {
    private static let chrome = "com.google.Chrome"
    private static let sample = URL(string: "https://example.com")!

    static var isDefault: Bool {
        NSWorkspace.shared.urlForApplication(toOpen: sample).flatMap { Bundle(url: $0)?.bundleIdentifier }
            == Bundle.main.bundleIdentifier
    }

    static func makeDefault() async throws {
        for scheme in ["http", "https"] where !isDefault {
            try await NSWorkspace.shared.setDefaultApplication(
                at: Bundle.main.bundleURL, toOpenURLsWithScheme: scheme)
        }
    }

    /// Leaves out Capeshift, which would send the link back to itself.
    static func options(_ profiles: [ChromeProfile]) -> [BrowserOption] {
        var seen = Set([Bundle.main.bundleIdentifier])
        return NSWorkspace.shared.urlsForApplications(toOpen: sample).flatMap { app -> [BrowserOption] in
            guard let id = Bundle(url: app)?.bundleIdentifier, seen.insert(id).inserted else { return [] }
            let name = FileManager.default.displayName(atPath: app.path)
            let browser = BrowserOption(destination: .app(id), name: name, badge: nil, app: app)
            guard id == chrome else { return [browser] }
            return profiles.map {
                BrowserOption(
                    destination: .profile($0.directory), name: "\($0.name) (Chrome)",
                    badge: $0.name.first.map { String($0).uppercased() }, picture: $0.picture, app: app)
            } + [browser]
        }
    }

    static func open(_ urls: [URL], in destination: Destination) async throws {
        let workspace = NSWorkspace.shared
        let configuration = NSWorkspace.OpenConfiguration()
        switch destination {
        case .prompt, .named: throw Failure.invalid
        case .app(let id):
            guard let app = workspace.urlForApplication(withBundleIdentifier: id) else { throw Failure.invalid }
            _ = try await workspace.open(urls, withApplicationAt: app, configuration: configuration)
        case .profile(let directory):
            guard let app = workspace.urlForApplication(withBundleIdentifier: chrome) else { throw Failure.invalid }
            // A running Chrome ignores arguments, but a new instance hands them over to it and quits.
            configuration.createsNewApplicationInstance = true
            configuration.arguments = ["--profile-directory=\(directory)"] + urls.map(\.absoluteString)
            _ = try await workspace.openApplication(at: app, configuration: configuration)
        }
    }
}
