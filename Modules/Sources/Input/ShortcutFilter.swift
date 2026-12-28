import CommandAPI

enum ShortcutCategory: String, CaseIterable, Identifiable {
    case applications = "Applications"
    case shortcuts = "Shortcuts"
    case ai = "AI Commands"
    case capeshift = "Capeshift"
    case window = "Window"
    case audio = "Audio"
    case system = "System"

    /// The window commands have a page of their own.
    static let commandsPage: [Self] = [.applications, .shortcuts, .ai, .capeshift, .audio, .system]

    var id: Self { self }

    init(_ item: Candidate) {
        self = item.icon != nil ? .applications : item.info.group.flatMap(Self.init) ?? .capeshift
    }
}

/// Which apps and commands the Apps & Commands page shows.
struct ShortcutFilter: Equatable {
    var query = ""
    var category: ShortcutCategory?
    var assignedOnly = false

    private var term: String { query.trimmingCharacters(in: .whitespaces) }

    /// Whether some items of a shown category can be hidden.
    var isNarrowed: Bool { assignedOnly || !term.isEmpty }

    /// What to try when nothing is shown.
    var emptyMessage: String {
        if term.isEmpty { return "Turn off Assigned Only to see everything." }
        return (assignedOnly ? "Try another name or turn off Assigned Only." : "Try another name.")
            + " Window commands are on the Windows page."
    }

    func matches(_ names: [String]) -> Bool {
        term.isEmpty || names.contains { $0.localizedCaseInsensitiveContains(term) }
    }

    func items(_ targets: [Candidate], assigned: (String) -> Bool) -> [Candidate] {
        targets.filter { item in
            (category == nil || category == ShortcutCategory(item)) && (!assignedOnly || assigned(item.id))
                && matches([item.info.title] + item.info.aliases)
        }
    }
}
