import CommandAPI
import Foundation

public struct Store {
    private let directory: URL
    private var committing = false
    public init(directory: URL = URL.applicationSupportDirectory.appending(path: "Capeshift")) {
        self.directory = directory
    }

    private struct Header: Decodable { let version: Int }

    private struct Record<T: Codable>: Codable {
        let version: Int
        let value: T
    }

    public func load<T: Codable>(_ name: String, default fallback: T) throws -> T {
        let file = directory.appending(path: name + ".json")
        let data: Data
        do { data = try Data(contentsOf: file) } catch CocoaError.fileReadNoSuchFile { return fallback }
        let decoder = JSONDecoder()
        do {
            let header = try decoder.decode(Header.self, from: data)
            guard header.version == 1 else {
                throw Failure.message("\(name).json uses an unsupported version. Saving is disabled.")
            }
            return try decoder.decode(Record<T>.self, from: data).value
        } catch is DecodingError {
            throw Failure.message("Couldn’t read \(name).json. Restore the file before saving changes.")
        }
    }

    /// Quarantine only a malformed, rebuildable cache. Leave unknown versions and unreadable files alone.
    public func loadAudioLabels<T: Codable>(default fallback: T) throws -> T {
        let url = directory.appending(path: "audio-bindings.json")
        do { return try load("audio-bindings", default: fallback) }
        catch {
            let data = try Data(contentsOf: url)
            if let header = try? JSONDecoder().decode(Header.self, from: data), header.version != 1 { throw error }
            guard !FileManager.default.fileExists(atPath: journalURL.path),
                (try? JSONDecoder().decode(Record<T>.self, from: data)) == nil else { throw error }
            try FileManager.default.moveItem(at: url, to: url.appendingPathExtension("invalid-" + UUID().uuidString))
            return fallback
        }
    }

    public func save<T: Codable>(_ value: T, as name: String) throws {
        // Hardware restoration must stay durable even while a separate sync transaction is open.
        guard name == "mouse-recovery" || committing || !FileManager.default.fileExists(atPath: journalURL.path) else {
            throw Failure.message("Restart Capeshift to recover the interrupted settings change.")
        }
        // A fallback after a failed load must never replace unreadable or newer settings.
        _ = try load(name, default: value)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(Record(version: 1, value: value))
        try data.write(to: directory.appending(path: name + ".json"), options: .atomic)
    }
}

extension Store {
    struct Backup: Codable, Identifiable {
        let id: Date
        let profile: SyncProfile
    }

    private struct Journal: Codable {
        let files: [String: Data]
        /// The settings the change covers. One without a file didn’t exist. The first version left this out.
        let names: [String]?
    }

    private static let firstNames = ["search", "shortcuts", "sync-state"]
    private var localNames: [String] { Self.firstNames + ["snippets", "quicklinks", "remaps", "browsers", "assistant", "ai-commands", "disabled"] }
    private var journalURL: URL { directory.appending(path: "sync-transaction.json") }

    public func recoverSync() throws {
        guard FileManager.default.fileExists(atPath: journalURL.path) else { return }
        let journal = try JSONDecoder().decode(Journal.self, from: Data(contentsOf: journalURL))
        let names = journal.names ?? Self.firstNames
        guard Set(names).isSubset(of: localNames + ["audio"]) else { throw Failure.invalid }
        for name in names {
            let url = directory.appending(path: name + ".json")
            if let data = journal.files[name] {
                try data.write(to: url, options: .atomic)
            } else if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        }
        try FileManager.default.removeItem(at: journalURL)
    }

    private var backups: Store { Store(directory: directory.appending(path: "Backups")) }

    func history() throws -> [Backup] { try backups.load("settings", default: [Backup]()) }

    func transaction(before profile: SyncProfile, _ commit: (Store) throws -> Void) throws {
        guard !FileManager.default.fileExists(atPath: journalURL.path) else {
            throw Failure.message("Restart Capeshift to recover the interrupted settings change.")
        }
        let history = try history()
        if history.first?.profile != profile {
            try backups.save([Backup(id: Date(), profile: profile)] + history.prefix(4), as: "settings")
        }
        try transaction(names: localNames, commit)
    }

    public func saveAudio<A: Codable, B: Codable>(_ audio: A, shortcuts: B) throws {
        try transaction(names: ["audio", "shortcuts"]) { writer in
            try writer.save(audio, as: "audio")
            try writer.save(shortcuts, as: "shortcuts")
        }
    }

    private func transaction(names: [String], _ commit: (Store) throws -> Void) throws {
        guard !FileManager.default.fileExists(atPath: journalURL.path) else {
            throw Failure.message("Restart Capeshift to recover the interrupted settings change.")
        }
        var files = [String: Data]()
        for name in names {
            do { files[name] = try Data(contentsOf: directory.appending(path: name + ".json")) }
            catch CocoaError.fileReadNoSuchFile { continue }
        }
        try JSONEncoder().encode(Journal(files: files, names: names)).write(to: journalURL, options: .atomic)
        do {
            var writer = self
            writer.committing = true
            try commit(writer)
            try FileManager.default.removeItem(at: journalURL)
        } catch {
            try recoverSync()
            throw error
        }
    }
}
