import CommandAPI
import Foundation

/// The settings that each Mac chooses to sync. A missing section is one that isn’t synced.
public struct SyncProfile: Codable, Equatable, Sendable {
    public enum Section: String, Codable, CodingKeyRepresentable, CaseIterable, Sendable {
        case search, shortcuts, snippets, quicklinks, remaps, browsers, assistant, colorPicker

        /// The ones without personal text, which the first version always synced.
        static let initial: Set<Section> = [.search, .shortcuts]
    }

    public struct Key: Codable, Hashable, Sendable {
        public let key: UInt32
        public let modifiers: UInt32

        public init(key: UInt32, modifiers: UInt32) {
            self.key = key
            self.modifiers = modifiers
        }
    }

    public struct Search: Codable, Equatable, Sendable {
        public let mode: String
        public let engine: String
        public let keywords: [String: String]
        public let startInEnglish: Bool

        public init(mode: String, engine: String, keywords: [String: String], startInEnglish: Bool) {
            self.mode = mode
            self.engine = engine
            self.keywords = keywords
            self.startInEnglish = startInEnglish
        }
    }

    public var search: Search?
    public var shortcuts: [String: Key]?
    /// The sections other than search and shortcuts.
    public var features: [Section: SyncValue]

    public init(search: Search? = nil, shortcuts: [String: Key]? = nil, features: [Section: SyncValue] = [:]) {
        self.search = search
        self.shortcuts = shortcuts
        self.features = features
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        search = try values.decodeIfPresent(Search.self, forKey: .search)
        shortcuts = try values.decodeIfPresent([String: Key].self, forKey: .shortcuts)
        // The first version had only the two above.
        features = try values.decodeIfPresent([Section: SyncValue].self, forKey: .features) ?? [:]
    }

    func has(_ section: Section) -> Bool {
        switch section {
        case .search: search != nil
        case .shortcuts: shortcuts != nil
        default: features[section] != nil
        }
    }

    public var sections: Set<Section> { Set(Section.allCases.filter(has)) }

    /// Copies the section, or removes it if the other profile doesn’t have it.
    mutating func take(_ section: Section, from other: SyncProfile) {
        switch section {
        case .search: search = other.search
        case .shortcuts: shortcuts = other.shortcuts
        default: features[section] = other.features[section]
        }
    }

    func only(_ sections: Set<Section>) -> SyncProfile {
        var result = SyncProfile()
        for section in sections { result.take(section, from: self) }
        return result
    }

    /// Replaces the sections that the other profile has.
    func overlaid(by other: SyncProfile) -> SyncProfile {
        var result = self
        for section in other.sections { result.take(section, from: other) }
        return result
    }

    func validate() throws {
        let shortcuts = shortcuts ?? [:]
        guard shortcuts.count <= 4096, search?.keywords.count ?? 0 <= 32 else {
            throw Failure.message("Too many entries in synced settings.")
        }
        guard Set(shortcuts.values).count == shortcuts.count else {
            throw Failure.message("Two actions use the same shortcut. Resolve the duplicate before syncing.")
        }
        for id in shortcuts.keys {
            let parts = id.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, ["app", "command"].contains(parts[0]), !parts[1].isEmpty,
                !id.contains("/"), !id.contains(where: { $0.isWhitespace || $0.isNewline })
            else { throw Failure.message("Invalid shortcut target in the sync folder.") }
        }
    }
}

struct Revision: Codable, Equatable, Sendable {
    let version: Int
    let group: UUID
    let writer: String
    let clock: [String: Int]
    /// What the writer syncs. It only passes on the rest of the profile.
    let sections: Set<SyncProfile.Section>
    /// The clock when each section last changed, which tells a newer copy from one that was only passed on.
    let changes: [SyncProfile.Section: [String: Int]]
    let profile: SyncProfile

    /// Version 1 has no `sections`, `changes` or `features`. Apps that only know version 1 would drop them, so they must refuse 2.
    static let versions = 1...2

    var shortcuts: [String: SyncProfile.Key] { profile.shortcuts ?? [:] }

    private enum CodingKeys: CodingKey { case version, group, writer, clock, sections, changes }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        group = try values.decode(UUID.self, forKey: .group)
        writer = try values.decode(String.self, forKey: .writer)
        clock = try values.decode([String: Int].self, forKey: .clock)
        sections = try values.decodeIfPresent(Set<SyncProfile.Section>.self, forKey: .sections)
            ?? SyncProfile.Section.initial
        let profile = try SyncProfile(from: decoder), clock = clock
        self.profile = profile
        changes = try values.decodeIfPresent([SyncProfile.Section: [String: Int]].self, forKey: .changes)
            ?? Dictionary(uniqueKeysWithValues: profile.sections.map { ($0, clock) })
    }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(version, forKey: .version)
        try values.encode(group, forKey: .group)
        try values.encode(writer, forKey: .writer)
        try values.encode(clock, forKey: .clock)
        try values.encode(sections, forKey: .sections)
        try values.encode(changes, forKey: .changes)
        try profile.encode(to: encoder)
    }

    init(group: UUID, writer: String, parents: [Revision], sections: Set<SyncProfile.Section>, profile: SyncProfile) {
        var base = [String: Int]()
        for parent in parents { base.merge(parent.clock, uniquingKeysWith: max) }
        var kept = [SyncProfile.Section: [String: Int]]()
        for section in profile.sections {
            let newest = Revision.newest(section, in: parents)
            guard !newest.isEmpty, newest.allSatisfy({ $0.profile.only([section]) == profile.only([section]) })
            else { continue }
            kept[section] = newest.reduce(into: [:]) { $0.merge($1.changes[section] ?? [:], uniquingKeysWith: max) }
        }
        self.init(group: group, writer: writer, base: base, sections: sections, profile: profile, changes: kept)
    }

    /// Sections missing from `changes` count as changed by this revision.
    init(
        group: UUID, writer: String, base: [String: Int], sections: Set<SyncProfile.Section>, profile: SyncProfile,
        changes: [SyncProfile.Section: [String: Int]]
    ) {
        version = 2
        self.group = group
        self.writer = writer
        var next = base
        next[writer, default: 0] += 1
        clock = next
        self.sections = sections
        self.profile = profile
        self.changes = Dictionary(uniqueKeysWithValues: profile.sections.map { ($0, changes[$0] ?? next) })
    }

    /// The revisions whose copy of the section isn’t older than another’s. More than one with different contents is a
    /// conflict.
    static func newest(_ section: SyncProfile.Section, in revisions: [Revision]) -> [Revision] {
        let changes = revisions.compactMap { $0.changes[section] }
        return revisions.filter { item in
            guard let own = item.changes[section] else { return false }
            return !changes.contains { other in
                other != own && own.allSatisfy { other[$0.key, default: 0] >= $0.value }
            }
        }
    }

    func includes(_ other: Revision) -> Bool {
        other.clock.allSatisfy { clock[$0.key, default: 0] >= $0.value }
    }

    static func latest(_ revisions: [Revision]) throws -> [Revision] {
        for (index, item) in revisions.enumerated() {
            if revisions.prefix(index).contains(where: { $0.clock == item.clock && $0 != item }) {
                throw Failure.message("Different settings share the same revision.")
            }
        }
        var heads = [Revision]()
        for item in revisions where !heads.contains(where: { $0.includes(item) }) {
            heads.removeAll { item.includes($0) }
            heads.append(item)
        }
        return heads
    }
}

struct WaitingForFiles: LocalizedError {
    var errorDescription: String? {
        "Waiting for the complete sync folder. Check for missing files or download the folder in Finder."
    }
}

struct SyncFolder: Sendable {
    struct Manifest: Codable {
        let version: Int
        let group: UUID
    }

    struct Scan: Equatable, Sendable {
        let group: UUID
        let revisions: [Revision]

        var counts: [String: Int] {
            Dictionary(uniqueKeysWithValues: revisions.map { ($0.writer, $0.clock[$0.writer]!) })
        }
    }

    private static let maxSize = 10_485_760

    let url: URL
    private var devices: URL { url.appending(path: "devices") }
    private var manifest: URL { url.appending(path: "manifest.json") }

    init(url: URL) { self.url = url }

    init(bookmark: Data) throws {
        var stale = false
        url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                      relativeTo: nil, bookmarkDataIsStale: &stale)
        guard !stale else { throw Failure.message("Folder moved. Reconnect the sync folder.") }
    }

    func bookmark() throws -> Data { try url.bookmarkData() }

    func create(_ first: Revision) throws {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: url.path) else {
            throw Failure.message("Capeshift already exists. Connect to it or choose another parent folder.")
        }
        let staging = SyncFolder(url: url.deletingLastPathComponent().appending(path: ".Capeshift-" + UUID().uuidString))
        try fm.createDirectory(at: staging.url, withIntermediateDirectories: false)
        do {
            try fm.createDirectory(at: staging.devices, withIntermediateDirectories: false)
            try staging.write(first)
            let data = try JSONEncoder().encode(Manifest(version: 1, group: first.group))
            try data.write(to: staging.manifest, options: .atomic)
            try fm.moveItem(at: staging.url, to: url)
        } catch {
            try? fm.removeItem(at: staging.url)
            throw error
        }
    }

    private func write(_ item: Revision) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let data = try encoder.encode(item)
        guard data.count <= Self.maxSize else { throw Failure.message("Sync settings exceed 10 MB.") }
        try data.write(to: devices.appending(path: item.writer + ".json"), options: .atomic)
    }

    private func check(_ file: URL, directory: Bool = false) throws {
        let info = try file.resourceValues(forKeys: [
            .isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .fileSizeKey,
            .ubiquitousItemDownloadingStatusKey, .ubiquitousItemHasUnresolvedConflictsKey,
        ])
        guard info.isSymbolicLink != true else { throw Failure.message("Unexpected link in sync folder.") }
        if let status = info.ubiquitousItemDownloadingStatus, status != .current {
            try FileManager.default.startDownloadingUbiquitousItem(at: file)
            throw WaitingForFiles()
        }
        guard directory ? info.isDirectory == true : info.isRegularFile == true && (info.fileSize ?? 0) <= Self.maxSize
        else { throw Failure.message("Unexpected item in the sync folder.") }
        if info.ubiquitousItemHasUnresolvedConflicts == true ||
            (!directory && NSFileVersion.unresolvedConflictVersionsOfItem(at: file)?.isEmpty == false) {
            throw Failure.message("Resolve the conflicting file versions in Finder, then check again.")
        }
    }

    private func read<T: Decodable>(_ type: T.Type, from file: URL) throws -> T {
        try check(file)
        do { return try JSONDecoder().decode(T.self, from: Data(contentsOf: file)) }
        catch is DecodingError { throw Failure.message("Cannot read \(file.lastPathComponent). Check the file in Finder.") }
    }

    private func children(_ folder: URL) throws -> [URL] {
        try check(folder, directory: true)
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        for file in files where file.lastPathComponent.hasPrefix(".") && file.lastPathComponent.hasSuffix(".icloud") {
            let name = String(file.deletingPathExtension().lastPathComponent.dropFirst())
            if !name.isEmpty && name != "." && name != ".." {
                try? FileManager.default.startDownloadingUbiquitousItem(at: folder.appending(path: name))
            }
            throw WaitingForFiles()
        }
        return files.filter { !$0.lastPathComponent.hasPrefix(".") }
    }

    private func header() throws -> Manifest {
        let header = try read(Manifest.self, from: manifest)
        guard header.version == 1 else { throw Failure.message("Unsupported sync folder version.") }
        return header
    }

    /// Where the chats of the group are. It doesn’t need the settings to be complete.
    func chats(in group: UUID) throws -> URL {
        guard try coordinate(writing: false, { try $0.header() }).group == group else {
            throw Failure.message("This is a different sync folder.")
        }
        return url.appending(path: "chats")
    }

    private func scan() throws -> Scan {
        let root = try children(url)
        let names = Set(root.map(\.lastPathComponent))
        // Two Macs may create the folder for chats at once, and the cloud service then keeps a copy.
        guard names.allSatisfy({ ["manifest.json", "devices", "chats"].contains($0) || $0.hasPrefix("chats ") }) else {
            throw Failure.message("Choose the complete Capeshift folder. Check for missing files or conflict copies.")
        }
        guard names.isSuperset(of: ["manifest.json", "devices"]) else { throw WaitingForFiles() }
        let header = try header()
        let files = try children(devices).sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !files.isEmpty else { throw WaitingForFiles() }
        guard files.count <= 128 else { throw Failure.message("Too many device files.") }
        var revisions = [Revision]()
        for file in files {
            let name = file.lastPathComponent
            guard name.hasSuffix(".json"), UUID(uuidString: String(name.dropLast(5))) != nil else {
                throw Failure.message("Unexpected file in devices. Check for a conflicted copy in Finder.")
            }
            let item = try read(Revision.self, from: file)
            guard Revision.versions.contains(item.version), item.group == header.group, item.writer + ".json" == name,
                  item.clock[item.writer] != nil, item.clock.allSatisfy({
                      UUID(uuidString: $0.key)?.uuidString == $0.key && (1...Int(UInt32.max)).contains($0.value)
                  }), Set(item.changes.keys) == item.profile.sections,
                  item.changes.values.allSatisfy({ change in
                      !change.isEmpty && change.allSatisfy { $0.value >= 1 && $0.value <= item.clock[$0.key, default: 0] }
                  }) else { throw Failure.message("Invalid or incompatible device settings.") }
            try item.profile.validate()
            revisions.append(item)
        }
        let result = Scan(group: header.group, revisions: revisions)
        let counts = result.counts
        guard revisions.allSatisfy({ item in item.clock.allSatisfy { counts[$0.key, default: 0] >= $0.value } })
        else { throw WaitingForFiles() }
        return result
    }

    // Recheck the entire folder inside the write coordination before replacing our own file.
    func coordinated(_ publish: Revision? = nil, expecting expected: Scan? = nil) throws -> Scan {
        try coordinate(writing: publish != nil) { folder in
            let scan = try folder.scan()
            if let publish {
                guard expected == scan, publish.group == scan.group else {
                    throw Failure.message("Settings changed during sync. Check again.")
                }
                try folder.write(publish)
            }
            return scan
        }
    }

    private func coordinate<T>(writing: Bool, _ work: (SyncFolder) throws -> T) throws -> T {
        let coordinator = NSFileCoordinator()
        var error: NSError?
        var result: Result<T, Error>?
        let access: (URL) -> Void = { location in result = Result { try work(SyncFolder(url: location)) } }
        if writing {
            coordinator.coordinate(writingItemAt: url, options: [], error: &error, byAccessor: access)
        } else {
            coordinator.coordinate(readingItemAt: url, options: [], error: &error, byAccessor: access)
        }
        if let error { throw error }
        guard let result else { throw Failure.message("The sync folder is unavailable.") }
        return try result.get()
    }
}

final class FolderObserver: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue = OperationQueue()
    private let changed: @Sendable () -> Void

    init(url: URL, changed: @escaping @Sendable () -> Void) {
        presentedItemURL = url
        self.changed = changed
        presentedItemOperationQueue.maxConcurrentOperationCount = 1
    }

    func presentedItemDidChange() { changed() }
    func presentedSubitemDidChange(at url: URL) { changed() }
    func presentedSubitemDidAppear(at url: URL) { changed() }
}
