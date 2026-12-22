import Browsers
import Input
import Preferences
import Quicklinks
import Snippets

/// The settings of the features behind the synced sections, converted to and from what Macs share.
struct SyncedFeatures {
    var snippets = SnippetPreferences()
    var quicklinks = QuicklinkPreferences()
    var remaps = RemapPreferences()
    var browsers = BrowserPreferences()
}

extension SyncedFeatures {
    /// Reads the saved settings of the sections.
    init(_ store: Store, _ sections: Set<SyncProfile.Section>) throws {
        self.init()
        if sections.contains(.snippets) { snippets = try store.load("snippets", default: snippets) }
        if sections.contains(.quicklinks) { quicklinks = try store.load("quicklinks", default: quicklinks) }
        if sections.contains(.remaps) { remaps = try store.load("remaps", default: remaps) }
        if sections.contains(.browsers) { browsers = try store.load("browsers", default: browsers) }
    }

    /// Replaces what the profile has and keeps the rest, such as whether a feature is on.
    init(_ profile: SyncProfile, over current: SyncedFeatures) throws {
        self = current
        let values = profile.features
        if let value = values[.snippets] {
            snippets = try snippets.applying(value.decode(SnippetPreferences.Shared.self))
        }
        if let value = values[.quicklinks] { quicklinks = try value.decode(QuicklinkPreferences.self) }
        if let value = values[.remaps] { remaps = try remaps.applying(value.decode(RemapPreferences.Shared.self)) }
        if let value = values[.browsers] {
            browsers = try browsers.applying(value.decode(BrowserPreferences.Shared.self))
        }
    }

    func shared(_ sections: Set<SyncProfile.Section>) throws -> SyncProfile {
        var profile = SyncProfile()
        if sections.contains(.snippets) { profile.features[.snippets] = try SyncValue(snippets.shared) }
        if sections.contains(.quicklinks) { profile.features[.quicklinks] = try SyncValue(quicklinks) }
        if sections.contains(.remaps) { profile.features[.remaps] = try SyncValue(remaps.shared) }
        if sections.contains(.browsers) { profile.features[.browsers] = try SyncValue(browsers.shared) }
        return profile
    }

    func save(_ sections: Set<SyncProfile.Section>, to store: Store) throws {
        if sections.contains(.snippets) { try store.save(snippets, as: "snippets") }
        if sections.contains(.quicklinks) { try store.save(quicklinks, as: "quicklinks") }
        if sections.contains(.remaps) { try store.save(remaps, as: "remaps") }
        if sections.contains(.browsers) { try store.save(browsers, as: "browsers") }
    }
}
