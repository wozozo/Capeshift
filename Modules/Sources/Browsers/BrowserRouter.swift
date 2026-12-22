import AppKit
import CommandAPI

/// Opens links according to the user’s rules.
@MainActor public final class BrowserRouter: ObservableObject {
    @Published public private(set) var preferences: BrowserPreferences
    /// Why Chrome’s profiles couldn’t be read the last time.
    @Published private(set) var problem: ChromeProfiles.Problem?
    /// Whether a rule is open in the editor. Replacing the rules then could undo a change when it is saved.
    public internal(set) var editing = false
    public var notice: (String) -> Void = { _ in }
    /// Called with `true` before macOS asks the user something, and with `false` after the answer.
    public var asking: (Bool) -> Void = { _ in }

    var open: ([URL], Destination) async throws -> Void = InstalledBrowsers.open
    var options: ([ChromeProfile]) -> [BrowserOption] = InstalledBrowsers.options
    var ask: ([BrowserOption]) async -> PromptResult = BrowserPrompt().ask
    var copy: (String) -> Void = {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString($0, forType: .string)
    }

    private struct Request {
        var urls: [URL]
        let source: String?
        let choosing: Bool
        var arrived = ContinuousClock.now
    }

    /// macOS delivers links opened together one at a time, within this interval.
    private static let burst = Duration.milliseconds(50)

    private let save: (BrowserPreferences) throws -> Void
    private var waiting = [Request]()
    private var latest: Task<Void, Never>?

    public init(_ preferences: BrowserPreferences, save: @escaping (BrowserPreferences) throws -> Void) {
        self.preferences = preferences
        self.save = save
    }

    /// Opens the links after the ones that arrived earlier. `choosing` is whether the user asked for the prompt.
    @discardableResult public func receive(_ urls: [URL], source: String?, choosing: Bool) -> Task<Void, Never> {
        let urls = urls.filter { ["http", "https"].contains($0.scheme?.lowercased()) }
        if !urls.isEmpty { waiting.append(Request(urls: urls, source: source, choosing: choosing)) }
        let previous = latest
        let task = Task {
            await previous?.value
            if !waiting.isEmpty { await handle(waiting.removeFirst()) }
        }
        latest = task
        return task
    }

    /// Changes the preferences only if they were saved.
    func update(_ next: BrowserPreferences) throws {
        guard next != preferences else { return }
        try replace(next) { try save(next) }
    }

    /// Takes settings that `commit` saves, possibly together with others.
    public func replace(_ next: BrowserPreferences, commit: () throws -> Void) throws {
        try commit()
        preferences = next
    }

    /// Keeps the known profiles when Chrome’s can’t be read, so links still reach them. Forgets them when Chrome has
    /// none, because it would create them again.
    func refreshProfiles(read: () throws -> [ChromeProfile] = ChromeProfiles.read) {
        var next = preferences
        do {
            next.setProfiles(try read())
            problem = nil
        } catch {
            problem = error as? ChromeProfiles.Problem ?? .unreadable
            guard problem == .missing else { return }
            next.setProfiles([])
        }
        do { try update(next) } catch {
            notice(error.localizedDescription)
        }
    }

    private func handle(_ request: Request) async {
        var request = request
        if groups(request).contains(where: { $0.destination == .prompt }) {
            // Ask once about links opened together.
            repeat {
                try? await Task.sleep(until: request.arrived + Self.burst, clock: .continuous)
                guard let next = waiting.first, next.source == request.source, next.choosing == request.choosing,
                    next.arrived - request.arrived <= Self.burst
                else { break }
                request.urls += next.urls
                request.arrived = next.arrived
                waiting.removeFirst()
            } while true
        }
        for group in groups(request) {
            if group.destination == .prompt {
                await prompt(group.urls)
            } else {
                await open(group.urls, preferring: group.destination)
            }
        }
    }

    /// The links by destination, in the order they arrived.
    private func groups(_ request: Request) -> [(destination: Destination, urls: [URL])] {
        request.urls.reduce(into: []) { result, url in
            let destination = preferences.destination(for: url, source: request.source, choosing: request.choosing)
            if let index = result.firstIndex(where: { $0.destination == destination }) {
                result[index].urls.append(url)
            } else {
                result.append((destination, [url]))
            }
        }
    }

    private func prompt(_ urls: [URL]) async {
        let available = options(preferences.profiles)
        let shown = (preferences.shown ?? []).compactMap { item in available.first { $0.destination == item } }
        let choices = shown.isEmpty ? available : shown
        guard !choices.isEmpty else { return await open(urls, preferring: .prompt) }
        switch await ask(choices) {
        case .open(let destination): await open(urls, preferring: destination)
        case .copy: copy(urls.map(\.absoluteString).joined(separator: "\n"))
        case .cancel: break
        }
    }

    private func open(_ urls: [URL], preferring preferred: Destination) async {
        for destination in preferences.attempts(preferred) {
            do { try await open(urls, destination) } catch { continue }
            if destination != preferred && preferred != .prompt {
                notice("Couldn’t open \(name(preferred)). Opened the link in \(name(destination)) instead.")
            }
            return
        }
        notice("Couldn’t open the link.")
    }

    private func name(_ destination: Destination) -> String {
        options(preferences.profiles).first { $0.destination == destination }?.name ?? destination.missingName ?? "the selected browser"
    }
}
