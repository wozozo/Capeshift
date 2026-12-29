import Combine

/// The page on screen, and the ones to go back and forward to.
@MainActor final class SettingsNavigation: ObservableObject {
    @Published private(set) var page: SettingsPage
    /// The ID of a row to scroll to once.
    @Published var target: String?
    private var past = [SettingsPage]()
    private var future = [SettingsPage]()

    @Published private(set) var shortcuts = [SettingsMatch]()

    init(_ page: SettingsPage, shortcuts: AnyPublisher<[SettingsMatch], Never>? = nil) {
        self.page = page
        shortcuts?.removeDuplicates().assign(to: &$shortcuts)
    }

    var canGoBack: Bool { !past.isEmpty }
    var canGoForward: Bool { !future.isEmpty }

    func open(_ next: SettingsPage) {
        guard next != page else { return }
        past.append(page)
        future = []
        page = next
    }

    func goBack() {
        guard let next = past.popLast() else { return }
        future.append(page)
        page = next
    }

    func goForward() {
        guard let next = future.popLast() else { return }
        past.append(page)
        page = next
    }
}
