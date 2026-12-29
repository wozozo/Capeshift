import Assistant
import Browsers
import Input
import Launcher
import Preferences
import Quicklinks
import Snippets
import SystemCommands

extension SyncProfile.Key {
    @MainActor public func shortcut() throws -> Shortcut { try Shortcut.synced(key: key, modifiers: modifiers) }
}

/// Everything that Macs can share, converted from and to the settings of this Mac.
@MainActor public struct SyncedSections {
    private let store: Store
    private let keys: HotKeys
    private let launcher: Launcher
    private let features: [SyncedSection]
    private let routes: () -> [String: String]
    private let retired: () -> [String: SyncProfile.Key]

    /// `routes` gives the item on this Mac for each shared ID. `retired` gives the keys of items that `routes` lost.
    public init(
        _ store: Store, keys: HotKeys, launcher: Launcher, snippets: SnippetLibrary, quicklinks: QuicklinkLibrary,
        remapper: Remapper, browsers: BrowserRouter, assistant: Assistant, aiCommands: AICommandLibrary,
        routes: @escaping () -> [String: String], retired: @escaping () -> [String: SyncProfile.Key]
    ) {
        self.store = store
        self.keys = keys
        self.launcher = launcher
        features = [
            .snippets(snippets), .quicklinks(quicklinks), .remaps(remapper), .browsers(browsers),
            .assistant(assistant, aiCommands),
        ]
        self.routes = routes
        self.retired = retired
    }

    /// Whether the user has changes that replacing the settings would undo.
    public var editing: Bool { keys.recording != nil || features.contains { $0.editing() } }

    /// The item on this Mac that has the shared ID.
    public func route(_ id: String) -> String? { AICommand.candidateID(forSyncedKey: id) ?? routes()[id] }

    /// Reads only the files of the sections, so that another unreadable file doesn’t stop them.
    public func read(_ sections: Set<SyncProfile.Section>) throws -> SyncProfile {
        var profile = SyncProfile()
        if sections.contains(.search) {
            let search = try store.load("search", default: SearchPreferences())
            try search.validate()
            profile.search = search.shared
        }
        if sections.contains(.shortcuts) { profile.shortcuts = try readShortcuts() }
        if sections.contains(.colorPicker) {
            profile.features[.colorPicker] = try SyncValue(
                PickerSettings(disabled: store.load("disabled", default: Set<String>())))
        }
        for feature in features where sections.contains(feature.id) {
            profile.features[feature.id] = try feature.read(store)
        }
        return profile
    }

    private func readShortcuts() throws -> [String: SyncProfile.Key] {
        let bindings = try store.load("shortcuts", default: HotKeys.defaults)
        // The keys of AI commands are shared even if a command isn’t here, so that deleting one frees its key.
        var paths = routes()
        for path in bindings.keys { if let id = AICommand.syncedKeyID(for: path) { paths[id] = path } }
        return paths.compactMapValues { path in
            bindings[path].map { SyncProfile.Key(key: $0.key, modifiers: $0.modifiers) }
        }
    }

    /// Checks the profile without changing anything.
    public func validate(_ profile: SyncProfile) throws { _ = try prepare(profile) }

    /// Replaces the settings that the profile has. `commit` gets a function that saves all of them. Each feature
    /// updates only after that, so a failure leaves all of them unchanged.
    public func apply(_ profile: SyncProfile, commit: ((Store) throws -> Void) throws -> Void) throws {
        let next = try prepare(profile)
        let bindings = try profile.shortcuts.map(merge)

        func install(_ rest: ArraySlice<PreparedSection>) throws {
            if let feature = rest.first { return try feature.install { try install(rest.dropFirst()) } }
            try commit { store in
                if let search = next.search { try store.save(search, as: "search") }
                if let bindings { try store.save(bindings, as: "shortcuts") }
                if let disabled = next.disabled { try store.save(disabled, as: "disabled") }
                for feature in next.features { try feature.save(store) }
            }
        }
        if bindings != nil || next.disabled != nil {
            // Together, because the keys of disabled items aren’t registered.
            try keys.replaceBindings(bindings, disabled: next.disabled) { try install(next.features[...]) }
        } else {
            try install(next.features[...])
        }
        if let disabled = next.disabled { launcher.disabled = disabled }
        if let search = next.search { launcher.preferences = search }
    }

    private struct Prepared {
        let search: SearchPreferences?
        let disabled: Set<String>?
        let features: [PreparedSection]
    }

    private func prepare(_ profile: SyncProfile) throws -> Prepared {
        for key in (profile.shortcuts ?? [:]).values { _ = try key.shortcut() }
        return Prepared(
            search: try profile.search.map { try SearchPreferences($0) },
            disabled: try profile.features[.colorPicker]?.decode(PickerSettings.self).applying(to: keys.disabled),
            features: try features.compactMap { try profile.features[$0.id].map($0.prepare) })
    }

    /// The saved keys with the shared ones replaced. Keys that Macs don’t share stay.
    private func merge(_ shortcuts: [String: SyncProfile.Key]) throws -> HotKeys.Bindings {
        var bindings = try store.load("shortcuts", default: HotKeys.defaults)
        for (path, old) in retired() where keys.target(path) == nil {
            if bindings[path]?.key == old.key && bindings[path]?.modifiers == old.modifiers { bindings[path] = nil }
        }
        for (id, path) in routes() { bindings[path] = try shortcuts[id]?.shortcut() }
        for path in bindings.keys where AICommand.syncedKeyID(for: path) != nil { bindings[path] = nil }
        for (id, key) in shortcuts {
            if let path = AICommand.candidateID(forSyncedKey: id) { bindings[path] = try key.shortcut() }
        }
        return bindings
    }
}
