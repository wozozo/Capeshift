import Assistant
import Browsers
import Input
import Preferences
import Quicklinks
import Snippets

extension SyncProfile.Section {
    /// The names in `Store` of the settings that the section covers.
    public var files: [String] {
        switch self {
        case .search: ["search"]
        case .shortcuts: ["shortcuts"]
        case .snippets: ["snippets"]
        case .quicklinks: ["quicklinks"]
        case .remaps: ["remaps"]
        case .browsers: ["browsers"]
        case .assistant: ["assistant", "ai-commands"]
        case .colorPicker: ["disabled"]
        }
    }
}

/// How the settings of a feature become what Macs share, and back.
@MainActor struct SyncedSection {
    let id: SyncProfile.Section
    let read: (Store) throws -> SyncValue
    /// Whether the user has changes that replacing the settings would undo.
    let editing: () -> Bool
    /// Checks the value without changing anything.
    let prepare: (SyncValue) throws -> PreparedSection
}

/// Checked settings that wait to replace the current ones.
@MainActor struct PreparedSection {
    let save: (Store) throws -> Void
    /// Calls `commit` once, then updates the feature only if it succeeded.
    let install: (_ commit: () throws -> Void) throws -> Void
}

extension SyncedSection {
    /// A feature with one file. `applying` keeps what each Mac decides for itself, such as whether the feature is on.
    private init<Settings: Codable, Shared: Codable>(
        _ id: SyncProfile.Section, default initial: Settings, current: @escaping () -> Settings,
        editing: @escaping () -> Bool, share: @escaping (Settings) -> Shared,
        applying: @escaping (Shared, Settings) throws -> Settings,
        replace: @escaping (Settings, () throws -> Void) throws -> Void
    ) {
        let file = id.files[0]
        self.init(
            id: id, read: { try SyncValue(share($0.load(file, default: initial))) }, editing: editing,
            prepare: { value in
                let next = try applying(value.decode(Shared.self), current())
                return PreparedSection(save: { try $0.save(next, as: file) }, install: { try replace(next, $0) })
            })
    }

    static func snippets(_ library: SnippetLibrary) -> Self {
        Self(
            .snippets, default: SnippetPreferences(), current: { library.preferences }, editing: { library.editing },
            share: \.shared, applying: { try $1.applying($0) }, replace: { try library.replace($0, commit: $1) })
    }

    static func quicklinks(_ library: QuicklinkLibrary) -> Self {
        Self(
            .quicklinks, default: QuicklinkPreferences(), current: { library.preferences },
            editing: { library.editing }, share: { $0 }, applying: { next, _ in next },
            replace: { try library.replace($0, commit: $1) })
    }

    static func remaps(_ remapper: Remapper) -> Self {
        Self(
            .remaps, default: RemapPreferences(), current: { remapper.preferences }, editing: { remapper.recording },
            share: \.shared, applying: { try $1.applying($0) }, replace: { try remapper.replace($0, commit: $1) })
    }

    static func browsers(_ router: BrowserRouter) -> Self {
        Self(
            .browsers, default: BrowserPreferences(), current: { router.preferences }, editing: { router.editing },
            share: \.shared, applying: { try $1.applying($0) }, replace: { try router.replace($0, commit: $1) })
    }

    static func assistant(_ assistant: Assistant, _ commands: AICommandLibrary) -> Self {
        let id = SyncProfile.Section.assistant, files = id.files
        return Self(
            id: id,
            read: { store in
                try SyncValue(
                    SharedAssistant(
                        store.load(files[0], default: AssistantPreferences()),
                        store.load(files[1], default: AICommandPreferences())))
            }, editing: { commands.editing },
            prepare: { value in
                let next = try value.decode(SharedAssistant.self).applying(to: assistant.preferences)
                return PreparedSection(
                    save: {
                        try $0.save(next.assistant, as: files[0])
                        try $0.save(next.commands, as: files[1])
                    },
                    install: { commit in
                        try assistant.replace(next.assistant) { try commands.replace(next.commands, commit: commit) }
                    })
            })
    }
}
