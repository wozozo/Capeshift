import CommandAPI
import Input
import Preferences
import SettingsBridge

/// The saved settings, and the problems with reading them.
@MainActor final class SavedSettings {
    /// Audio is changed together with shortcuts, but never synced.
    let store = Store(journaled: Set(SyncProfile.Section.allCases.flatMap(\.files)).union(["audio"]))
    private(set) var issues = [String]()

    /// Undoes an interrupted change. Call it before anything is read. Returns whether the files can be trusted.
    func recover() -> Bool {
        do {
            try store.recoverSync()
            return true
        } catch {
            report("Settings recovery failed: " + error.localizedDescription)
            return false
        }
    }

    func report(_ issue: String) { issues.append(issue) }

    /// Returns the fallback if the file is missing or can’t be read. `Store` never saves over an unreadable file.
    func load<T: Codable>(_ name: String, default fallback: T) -> T {
        loadOptional(name, default: fallback).value ?? fallback
    }

    /// Returns no value and the reason if the file can’t be read.
    func loadOptional<T: Codable>(_ name: String, default fallback: T) -> (value: T?, issue: String?) {
        do { return (try store.load(name, default: fallback), nil) } catch {
            report(error.localizedDescription)
            return (nil, error.localizedDescription)
        }
    }

    /// Saves settings without an item, together with the shortcuts without the item’s key.
    func save<T: Codable>(_ value: T, as name: String, releasing id: String, from keys: HotKeys) throws {
        try keys.release(id) { shortcuts in
            guard let shortcuts else { return try store.save(value, as: name) }
            try store.saveTogether([name, "shortcuts"]) {
                try $0.save(value, as: name)
                try $0.save(shortcuts, as: "shortcuts")
            }
        }
    }
}
