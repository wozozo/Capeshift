import CommandAPI
import Foundation
import History
import Input
import Launcher
import Quicklinks
import RaycastImport
import Snippets

/// Adds settings from a Raycast export through each feature's own saving. Existing settings are kept.
@MainActor struct RaycastSettings {
    let library: SnippetLibrary
    let quicklinks: QuicklinkLibrary
    let expander: Expander
    let keys: HotKeys
    let history: ClipboardHistory
    let launcher: Launcher
    let saveSearch: (SearchPreferences) throws -> Void

    /// A section that fails doesn’t stop the others.
    func add(_ export: RaycastExport, _ sections: Set<RaycastSection>) async -> [RaycastOutcome] {
        var outcomes = [RaycastOutcome]()
        for section in RaycastSection.allCases where sections.contains(section) {
            do {
                outcomes.append(try await add(section, from: export))
            } catch {
                outcomes.append(RaycastOutcome(section, error.localizedDescription, failed: true))
            }
        }
        return outcomes
    }

    private func add(_ section: RaycastSection, from export: RaycastExport) async throws -> RaycastOutcome {
        switch section {
        case .snippets:
            let items = export.snippets.map { Snippet(name: $0.name, text: $0.text, keyword: $0.keyword) }
            return RaycastOutcome(section, try library.merge(items).summary)
        case .quicklinks:
            let items = export.quicklinks.map {
                ImportedQuicklink(name: $0.name, link: $0.link, keyword: $0.alias, opensWith: $0.opensWith)
            }
            let result = try quicklinks.merge(items)
            return RaycastOutcome(section, result.summary, details: result.details)
        case .shortcuts: return try addShortcuts(export.shortcuts)
        case .expansion:
            try expander.turnOn()
            return RaycastOutcome(section, "On.")
        case .english:
            var search = launcher.preferences
            if !search.startInEnglish {
                search.startInEnglish = true
                try saveSearch(search)
            }
            return RaycastOutcome(section, "On.")
        case .exclusions: return try await addExclusions(export)
        }
    }

    private func addShortcuts(_ shortcuts: [String: RaycastExport.Key]) throws -> RaycastOutcome {
        var preset = HotKeys.Bindings()
        var skipped = [String]()
        for (path, key) in shortcuts.sorted(by: { $0.key < $1.key }) {
            // Safari has several paths. The app index has the one that the others link to.
            let id = keys.target(path) == nil ? URL(filePath: path).resolvingSymlinksInPath().path : path
            let name = keys.target(id)?.info.title ?? URL(filePath: path).deletingPathExtension().lastPathComponent
            if keys.target(id) == nil {
                skipped.append("\(name): Not on this Mac.")
            } else if let shortcut = try? Shortcut.synced(key: key.key, modifiers: key.modifiers) {
                if let other = preset[id], other != shortcut {
                    skipped.append("\(name): The export has another key for it.")
                } else {
                    preset[id] = shortcut
                }
            } else {
                skipped.append("\(name): Capeshift can’t use this key.")
            }
        }
        let result = try keys.assign(preset)
        let unchanged = preset.count - result.added - result.skipped.count
        skipped += result.skipped
        return RaycastOutcome(
            .shortcuts, "Added \(result.added), already set \(unchanged), skipped \(skipped.count).",
            details: skipped.sorted())
    }

    private func addExclusions(_ export: RaycastExport) async throws -> RaycastOutcome {
        var absent = Set<String>()
        func missing(_ paths: [String], in current: [String]) -> [String] {
            var ids = [String]()
            for path in paths {
                guard let id = Bundle(path: path)?.bundleIdentifier else {
                    absent.insert(URL(filePath: path).deletingPathExtension().lastPathComponent)
                    continue
                }
                if !(current + ids).contains(id) { ids.append(id) }
            }
            return ids
        }
        let snippets = missing(export.snippetExclusions, in: library.preferences.excluded)
        var preferences = history.preferences
        let copies = missing(export.historyExclusions, in: preferences.excluded)
        preferences.excluded += copies
        let details = absent.sorted().map { "\($0): Not on this Mac." }
        if !snippets.isEmpty { try library.setExcluded(library.preferences.excluded + snippets) }
        do { if !copies.isEmpty { try await history.update(preferences) } } catch {
            // The apps for Snippets are saved by now.
            return RaycastOutcome(
                .exclusions, "Added \(snippets.count) to Snippets. Clipboard: \(error.localizedDescription)",
                failed: true, details: details)
        }
        return RaycastOutcome(
            .exclusions, "Added \(copies.count) to Clipboard and \(snippets.count) to Snippets.", details: details)
    }
}
