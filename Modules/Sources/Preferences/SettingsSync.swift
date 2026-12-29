import AppKit
import CommandAPI
import Combine

struct SyncState: Codable {
    struct Connection: Codable {
        let bookmark: Data
        let path: String
        let group: UUID
    }

    struct History: Codable, Equatable {
        var revision: Revision
        /// What the folder had when it was last used. The first version didn’t keep it.
        var folder: Folder?
        var local: SyncProfile
        var pending: Bool
        var observed: [String: Int]
        // Local only. An empty path marks an app that was unavailable at the last check.
        var paths: [String: String]?

        struct Folder: Codable, Equatable {
            var profile = SyncProfile()
            var changes = [SyncProfile.Section: [String: Int]]()

            init(_ revisions: [Revision]) {
                for section in SyncProfile.Section.allCases {
                    guard let newest = Revision.newest(section, in: revisions).first else { continue }
                    profile.take(section, from: newest.profile)
                    changes[section] = newest.changes[section]
                }
            }
        }

        /// Takes back what this Mac hasn’t written yet, so that the section keeps what the folder has.
        mutating func withdraw(_ section: SyncProfile.Section, writer: String, sections: Set<SyncProfile.Section>) {
            // Without a record, the folder is from the first version, which had only the initial sections.
            guard pending, folder != nil || !SyncProfile.Section.initial.contains(section) else { return }
            let folder = folder ?? Folder([])
            var profile = revision.profile
            profile.take(section, from: folder.profile)
            guard profile != revision.profile else { return }
            var changes = revision.changes
            changes[section] = folder.changes[section]
            revision = Revision(group: revision.group, writer: writer, base: revision.clock, sections: sections,
                                profile: profile, changes: changes)
        }

        mutating func capture(_ current: SyncProfile, writer: String, resolve: (String) -> Bool) throws {
            guard local != current else { return }
            var next = revision.profile
            var known = current
            for section in current.sections {
                if !local.has(section) {
                    // Turned on here. What the folder already has needs a decision, so it stays unknown.
                    if next.has(section) { known.take(section, from: local) } else { next.take(section, from: current) }
                } else if section == .shortcuts {
                    // Only edit keys that changed here. An uninstalled app is not a deletion.
                    let old = local.shortcuts ?? [:], new = current.shortcuts ?? [:]
                    for id in Set(new.keys).union(old.keys) where resolve(id) && old[id] != new[id] {
                        next.shortcuts?[id] = new[id]
                    }
                } else if local.only([section]) != current.only([section]) {
                    next.take(section, from: current)
                }
            }
            try next.validate()
            if next != revision.profile {
                revision = Revision(group: revision.group, writer: writer, parents: [revision],
                                    sections: current.sections, profile: next)
                pending = true
            }
            local = known
        }

        func verify(_ scan: SyncFolder.Scan) throws {
            let counts = scan.counts
            guard scan.group == revision.group else { throw Failure.message("This is a different sync folder.") }
            guard observed.allSatisfy({ counts[$0.key, default: 0] >= $0.value }) else {
                throw Failure.message("A device file is missing or outdated. Restore it in Finder or wait for sync.")
            }
        }
    }

    var writer = UUID().uuidString
    var volume: String?

    mutating func identifyVolume(_ id: String?) {
        guard let id else { return }
        if let volume, volume != id {
            let previous = writer
            writer = UUID().uuidString
            // A migrated pending revision must not publish under the original Mac’s ID.
            for (group, history) in groups where history.pending {
                let revision = history.revision
                var base = revision.clock
                base[previous] = history.observed[previous]
                // The same goes for the changes that only the pending revision had.
                let changes = revision.changes.filter { $0.value[previous, default: 0] <= base[previous, default: 0] }
                groups[group]?.revision = Revision(group: revision.group, writer: writer, base: base,
                                                    sections: revision.sections, profile: revision.profile, changes: changes)
            }
        }
        volume = id
    }

    /// What this Mac syncs. The first version had no choice.
    var selected: Set<SyncProfile.Section>?
    /// Whether this Mac syncs chats. They have files of their own.
    var chats: Bool?
    var connection: Connection?
    var groups = [String: History]()

    var current: History? {
        get { connection.flatMap { groups[$0.group.uuidString] } }
        set { if let connection { groups[connection.group.uuidString] = newValue } }
    }
}

@MainActor public final class SettingsSync: ObservableObject {
    struct Review {
        let connection: SyncState.Connection
        let scan: SyncFolder.Scan
        let local: SyncProfile
        let choices: [Revision]
    }

    private let store: Store
    private var state = SyncState()
    private var observer: FolderObserver?
    private var timer: AnyCancellable?
    private var wake: AnyCancellable?
    private var scheduled: Task<Void, Never>?
    private var needsCheck = false
    var automaticCheckDelay = Duration.milliseconds(500)
    @Published private(set) var waiting: URL?
    private let label: (SyncProfile.Key) -> String
    @Published private var editing = false
    @Published private var postponed = false
    private let readLocal: (Set<SyncProfile.Section>) throws -> SyncProfile
    private let validate: (SyncProfile) throws -> Void
    private let route: (String) -> String?
    private func resolve(_ id: String) -> Bool { route(id) != nil }
    private let apply: (SyncProfile, ((Store) throws -> Void) throws -> Void) throws -> Void
    private let occupied: () -> Bool

    @Published private(set) var status = "Sync is off"
    @Published private(set) var problem: String?
    @Published private(set) var busy = false
    @Published private(set) var lastCheck: Date?
    @Published private(set) var review: Review?
    @Published private(set) var backups = [Store.Backup]()
    @Published private(set) var pending = false
    @Published private(set) var path: String?
    @Published private(set) var available = false
    @Published private(set) var selected = SyncProfile.Section.initial
    @Published public private(set) var generation = 0

    /// Exchanges the chats with the folder at the URL, and returns a note to show with the settings.
    public var exchangeChats: @MainActor (URL) async throws -> String? = { _ in nil }
    @Published private(set) var syncsChats = false
    @Published private(set) var chatNote: String?
    @Published private(set) var exchangingChats = false
    private var needsChats = false

    var connected: Bool { path != nil }
    /// Whether chats reach other Macs now.
    public var sharesChats: Bool { connected && syncsChats }
    var selectedTitles: String {
        (SyncProfile.Section.allCases.filter(selected.contains).map(\.title) + (syncsChats ? ["Chats"] : [])).formatted(.list(type: .and).locale(Locale(identifier: "en_US")))
    }
    /// The review to show now. Editing has to finish before settings can be replaced.
    var decision: Review? { editing || postponed ? nil : review }
    var unresolved: [String] {
        guard let history = state.current, history.local.shortcuts != nil else { return [] }
        return history.revision.shortcuts.keys.filter { !resolve($0) }.sorted()
    }

    public func reservedBy(_ key: SyncProfile.Key) -> String? {
        unresolved.first { state.current?.revision.shortcuts[$0] == key }
    }

    func reservationLabel(_ id: String) -> String {
        state.current?.revision.shortcuts[id].map(label) ?? ""
    }

    public var retiredBindings: [String: SyncProfile.Key] {
        guard let history = state.current else { return [:] }
        var result = [String: SyncProfile.Key]()
        for (id, path) in history.paths ?? [:] where !path.isEmpty && route(id) != path {
            result[path] = history.local.shortcuts?[id]
        }
        return result
    }

    private func paths(for profile: SyncProfile) -> [String: String] {
        var paths = [String: String]()
        for id in (profile.shortcuts ?? [:]).keys where id.hasPrefix("app:") { paths[id] = route(id) ?? "" }
        return paths
    }

    // Reconcile a change in the app index before comparing local edits with the shared revision.
    private func reconcilePaths() throws {
        guard var history = state.current, history.local.shortcuts != nil, selected.contains(.shortcuts) else { return }
        let paths = paths(for: history.revision.profile)
        guard history.paths != paths else { return }
        let previous = try local()
        var target = previous
        for (id, path) in paths where history.paths?[id] != path {
            let key = path.isEmpty ? nil : history.revision.shortcuts[id]
            target.shortcuts?[id] = key
            history.local.shortcuts?[id] = key
        }
        var next = state
        history.paths = paths
        next.current = history
        if target != previous || !retiredBindings.isEmpty {
            try target.validate()
            try install(target, previous: previous, next: next)
        } else {
            try persist(next)
        }
    }

    /// The settings to replace, and what the folder has for them.
    func differences(_ local: SyncProfile, _ incoming: SyncProfile) -> [String] {
        var lines = [String]()
        func change(_ title: String, _ old: String, _ new: String) {
            if old != new { lines.append("\(title)   \(old) → \(new)") }
        }
        if let old = local.search, let new = incoming.search {
            change("Web Search", old.mode, new.mode)
            change("Engine", old.engine, new.engine)
            change("English on Open", old.startInEnglish ? "On" : "Off", new.startInEnglish ? "On" : "Off")
            for (key, value) in new.keywords.sorted(by: { $0.key < $1.key }) {
                change(key, old.keywords[key] ?? "None", value)
            }
        }
        if let old = local.shortcuts, let new = incoming.shortcuts {
            for id in Set(old.keys).union(new.keys).sorted() {
                change(id, old[id].map(label) ?? "None", new[id].map(label) ?? "Remove")
            }
        }
        for section in SyncProfile.Section.allCases {
            guard let old = local.features[section], let new = incoming.features[section],
                let changes = old.changes(to: new)
            else { continue }
            lines.append("\(section.title)   \(changes)")
        }
        return lines
    }

    public init(
        store: Store, read: @escaping (Set<SyncProfile.Section>) throws -> SyncProfile,
        validate: @escaping (SyncProfile) throws -> Void, route: @escaping (String) -> String?,
        label: @escaping (SyncProfile.Key) -> String, occupied: @escaping () -> Bool,
        apply: @escaping (SyncProfile, ((Store) throws -> Void) throws -> Void) throws -> Void
    ) {
        self.label = label
        self.store = store
        readLocal = read
        self.validate = validate
        self.route = route
        self.occupied = occupied
        self.apply = apply
    }

    deinit {
        if let observer { NSFileCoordinator.removeFilePresenter(observer) }
    }

    public func start() {
        do {
            state = try store.load("sync-state", default: SyncState())
            guard UUID(uuidString: state.writer)?.uuidString == state.writer,
                  state.connection == nil || state.current != nil,
                  state.groups.allSatisfy({ group, history in
                      history.revision.group.uuidString == group && Revision.versions.contains(history.revision.version)
                          && history.revision.clock.values.allSatisfy { (1...Int(UInt32.max)).contains($0) }
                  }) else {
                throw Failure.message("Invalid local sync state.")
            }
            selected = state.selected ?? SyncProfile.Section.initial
            syncsChats = state.chats ?? false
            let volume = try? URL.homeDirectory.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
            let previousVolume = state.volume
            state.identifyVolume(volume)
            if !state.groups.isEmpty && previousVolume != state.volume { try persist(state) }
            backups = try store.history()
            available = true
            updateConnection()
        } catch { problem = error.localizedDescription }
    }

    private func updateConnection() {
        if let observer { NSFileCoordinator.removeFilePresenter(observer) }
        observer = nil
        timer = nil
        wake = nil
        scheduled?.cancel()
        path = state.connection?.path
        pending = state.current?.pending ?? false
        lastCheck = nil
        status = connected ? "Checking folder…" : "Sync is off"
        guard connected else { return }
        timer = Timer.publish(every: 60, on: .main, in: .common).autoconnect().sink { [weak self] _ in self?.check() }
        wake = NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: RunLoop.main).sink { [weak self] _ in self?.check() }
        schedule()
    }

    private func watch(_ url: URL) {
        guard observer?.presentedItemURL != url else { return }
        if let observer { NSFileCoordinator.removeFilePresenter(observer) }
        let next = FolderObserver(url: url) { [weak self] in
            Task { @MainActor in self?.schedule() }
        }
        NSFileCoordinator.addFilePresenter(next)
        observer = next
        path = url.path
    }

    private func schedule() {
        guard connected else { return }
        scheduled?.cancel()
        scheduled = Task { [weak self] in
            guard let delay = self?.automaticCheckDelay else { return }
            try? await Task.sleep(for: delay)
            if !Task.isCancelled { self?.check() }
        }
    }

    public func changed(_ section: SyncProfile.Section? = nil) {
        if let section, !selected.contains(section) { return }
        if review != nil { cancelReview() }
        guard connected else { return }
        pending = true
        schedule()
    }

    public func setEditing(_ value: Bool) {
        editing = value
        if !value { schedule() }
    }

    private func perform(_ work: @escaping () async throws -> Void) {
        guard available, !busy else { return }
        busy = true
        problem = nil
        Task {
            defer {
                busy = false
                if needsCheck { needsCheck = false; schedule() }
            }
            do { try await work() }
            catch {
                status = connected ? "Sync paused" : "Sync is off"
                problem = error.localizedDescription
            }
        }
    }

    private func local() throws -> SyncProfile {
        let profile = try readLocal(selected)
        try profile.validate()
        try validate(profile)
        return profile
    }

    func preview() throws -> SyncProfile { try local() }

    private func persist(_ next: SyncState) throws {
        try store.save(next, as: "sync-state")
        state = next
        pending = next.current?.pending ?? false
    }

    func create(at url: URL, preview: SyncProfile) {
        perform { [self] in
            guard !connected, try local() == preview else { throw Failure.message("Settings changed. Try again.") }
            let group = UUID()
            let first = Revision(group: group, writer: state.writer, parents: [], sections: selected, profile: preview)
            let bookmark = try await Task.detached {
                let folder = SyncFolder(url: url)
                try folder.create(first)
                return try folder.bookmark()
            }.value
            var next = state
            next.connection = .init(bookmark: bookmark, path: url.path, group: group)
            next.current = .init(revision: first, folder: .init([first]), local: preview, pending: false, observed: first.clock, paths: paths(for: preview))
            try persist(next)
            updateConnection()
        }
    }

    func connect(_ url: URL) {
        guard !connected, !busy else { return }
        scheduled?.cancel()
        waiting = nil
        perform { [self] in
            let bookmark: Data
            let scan: SyncFolder.Scan
            do {
                (bookmark, scan) = try await Task.detached {
                    let folder = SyncFolder(url: url)
                    return try (folder.bookmark(), folder.coordinated())
                }.value
            } catch is WaitingForFiles {
                waiting = url
                status = "Waiting for settings"
                scheduled = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(15))
                    if !Task.isCancelled { self?.connect(url) }
                }
                return
            }
            guard !connected else { return }
            let connection = SyncState.Connection(bookmark: bookmark, path: url.path, group: scan.group)
            review = try firstReview(connection, scan)
            postponed = false
            status = "Review folder settings"
        }
    }

    private func firstReview(_ connection: SyncState.Connection, _ scan: SyncFolder.Scan) throws -> Review {
        try state.groups[scan.group.uuidString]?.verify(scan)
        for item in scan.revisions { try validate(item.profile.only(selected)) }
        return try Review(connection: connection, scan: scan, local: local(), choices: Revision.latest(scan.revisions))
    }

    /// Before the first connection this cancels it. Later the conflict stays until settings are opened again.
    func postponeReview() {
        if connected { postponed = true } else { cancelReview() }
    }

    func resumeReview() { postponed = false }

    public func settingsOpened() {
        resumeReview()
        check()
    }

    func cancelReview() {
        if waiting != nil { scheduled?.cancel(); waiting = nil }
        review = nil
        status = connected ? "Changes need review" : "Sync is off"
    }

    /// Chooses whether this Mac syncs the section. Settings that differ from the folder’s are reviewed at the next check.
    func select(_ section: SyncProfile.Section, _ on: Bool) {
        guard available, !busy else { return }
        var next = state
        var sections = selected
        if on { sections.insert(section) } else { sections.remove(section) }
        next.selected = sections
        if var history = next.current {
            history.local = history.local.only(sections)
            if !on { history.withdraw(section, writer: state.writer, sections: sections) }
            next.current = history
        }
        do { try persist(next) } catch {
            problem = error.localizedDescription
            return
        }
        selected = sections
        postponed = false
        if review != nil { cancelReview() }
        schedule()
    }

    func disconnect() {
        guard !busy else { return }
        do {
            var next = state
            next.connection = nil
            try persist(next)
            problem = nil
            review = nil
            chatNote = nil
            updateConnection()
        } catch { problem = error.localizedDescription }
    }

    /// Chats have no conflicts to review, so they don’t wait for the settings.
    public func chatsChanged() {
        guard available, sharesChats else { return }
        needsChats = true
        guard !exchangingChats else { return }
        exchangingChats = true
        Task {
            while needsChats, syncsChats, let connection = state.connection {
                needsChats = false
                let note: String?
                do {
                    let url = try await Task.detached {
                        try SyncFolder(bookmark: connection.bookmark).chats(in: connection.group)
                    }.value
                    guard syncsChats, state.connection?.group == connection.group else { continue }
                    note = try await exchangeChats(url)
                } catch { note = error.localizedDescription }
                // Sync may have been turned off meanwhile.
                if sharesChats { chatNote = note }
            }
            exchangingChats = false
        }
    }

    /// Chooses whether this Mac syncs chats. The ones that are in the folder stay there.
    func setSyncsChats(_ on: Bool) {
        guard available, !busy else { return }
        var next = state
        next.chats = on
        do { try persist(next) } catch {
            problem = error.localizedDescription
            return
        }
        syncsChats = on
        chatNote = nil
        chatsChanged()
    }

    public func check() {
        chatsChanged()
        guard let connection = state.connection, available, review == nil else { return }
        if busy { needsCheck = true; return }
        perform { [self] in
            try reconcilePaths()
            let current = try local()
            var next = state
            try next.current?.capture(current, writer: state.writer, resolve: resolve)
            guard var history = next.current else { return }
            if history.local != state.current?.local {
                history.paths = paths(for: history.revision.profile)
                next.current = history
                try persist(next)
            }
            pending = history.pending
            var (folder, scan) = try await Task.detached {
                let folder = try SyncFolder(bookmark: connection.bookmark)
                return try (folder, folder.coordinated())
            }.value
            try history.verify(scan)
            watch(folder.url)
            for item in scan.revisions { try validate(item.profile.only(selected)) }
            lastCheck = Date()
            guard try current == local() else { schedule(); return }
            let heads = try Revision.latest(scan.revisions + [history.revision])
            guard heads.count == 1, let head = heads.first else {
                review = Review(connection: connection, scan: scan, local: current,
                                choices: heads.filter { $0 != history.revision })
                status = "Changes need review"
                return
            }
            if head == history.revision && history.pending && !scan.revisions.contains(head) {
                scan = try await Task.detached { [folder, scan] in
                    _ = try folder.coordinated(head, expecting: scan)
                    return try folder.coordinated()
                }.value
                // Later checks must not take this for a change that is still to be written.
                history.pending = false
                history.folder = .init(scan.revisions)
                next.current = history
                try persist(next)
                guard try Revision.latest(scan.revisions) == [head], try current == local() else { schedule(); return }
            }
            var observed = scan.counts
            observed.merge(head.clock, uniquingKeysWith: max)
            let target = projected(head.profile)
            guard !target.sections.contains(where: {
                !history.local.has($0) && target.only([$0]) != current.only([$0])
            }) else {
                review = Review(connection: connection, scan: scan, local: current, choices: [head])
                status = "Changes need review"
                return
            }
            history = .init(revision: head, folder: .init(scan.revisions), local: target, pending: false, observed: observed, paths: paths(for: head.profile))
            next.current = history
            if current.overlaid(by: target) != current {
                try install(head.profile, previous: current, next: next)
            } else if state.current != history {
                try persist(next)
            }
            status = "Folder checked"
        }
    }

    private func projected(_ profile: SyncProfile) -> SyncProfile {
        var result = profile.only(selected)
        result.shortcuts = result.shortcuts?.filter { resolve($0.key) }
        return result
    }

    /// The synced settings to use when choosing the revision under review. A Mac that doesn’t sync a section may pass on
    /// an outdated one, so that comes from the newest copy, or stays as it is here while others disagree about it.
    func incoming(_ item: Revision) -> SyncProfile {
        let own = state.current?.revision
        let revisions = (review?.scan.revisions ?? []) + [own].compactMap { $0 }
        var result = item.profile.only(selected)
        for section in selected.subtracting(item.sections) {
            let newest = Revision.newest(section, in: revisions)
            if let copy = Self.agreed(section, newest) {
                result.take(section, from: copy)
            } else if let own, own.profile.has(section) {
                result.take(section, from: own.profile)
            }
        }
        return result
    }

    private static func agreed(_ section: SyncProfile.Section, _ revisions: [Revision]) -> SyncProfile? {
        guard let first = revisions.first?.profile.only([section]) else { return nil }
        return revisions.allSatisfy { $0.profile.only([section]) == first } ? first : nil
    }

    /// The chosen settings, with the newest copy of each section that this Mac doesn’t sync. `keepsReserved` also keeps
    /// the shortcuts of apps that this Mac doesn’t have.
    private func combined(_ chosen: SyncProfile, _ revisions: [Revision], keepsReserved: Bool) throws -> SyncProfile {
        var result = SyncProfile()
        for section in SyncProfile.Section.allCases where !selected.contains(section) {
            let newest = Revision.newest(section, in: revisions)
            guard !newest.isEmpty else { continue }
            guard let copy = Self.agreed(section, newest) else {
                throw Failure.message("Other Macs have different changes to \(section.title). Choose on a Mac that syncs it, or turn it on here.")
            }
            result.take(section, from: copy)
        }
        result = result.overlaid(by: chosen)
        guard keepsReserved, chosen.shortcuts != nil else { return result }
        for item in try Revision.latest(revisions) {
            for (id, key) in item.shortcuts where !resolve(id) && result.shortcuts?[id] == nil {
                result.shortcuts?[id] = key
            }
        }
        return result
    }

    func choose(_ selection: Revision?) {
        guard let review else { return }
        perform { [self] in
            let scan = try await Task.detached {
                try SyncFolder(bookmark: review.connection.bookmark).coordinated()
            }.value
            guard scan == review.scan, try local() == review.local else {
                self.review = nil
                if connected { schedule() } else { self.review = try firstReview(review.connection, scan) }
                throw Failure.message("Settings changed. Review the latest settings before choosing.")
            }
            var next = state
            next.connection = review.connection
            let old = next.current
            let parents = scan.revisions + [old?.revision].compactMap { $0 }
            let chosen = try combined(selection.map(incoming) ?? review.local, parents, keepsReserved: selection == nil)
            try chosen.validate()
            try validate(chosen.only(selected))
            let revision: Revision
            if let selection, chosen == selection.profile, parents.allSatisfy({ selection.includes($0) }) {
                revision = selection
            } else {
                revision = Revision(group: scan.group, writer: state.writer, parents: parents,
                                    sections: selected, profile: chosen)
            }
            next.current = .init(revision: revision, folder: .init(scan.revisions), local: projected(chosen),
                                 pending: revision != selection, observed: scan.counts, paths: paths(for: chosen))
            let connecting = !connected
            try install(chosen, previous: review.local, next: next)
            self.review = nil
            if connecting { updateConnection() } else { schedule() }
        }
    }

    private func install(_ profile: SyncProfile, previous: SyncProfile, next: SyncState) throws {
        guard !editing, !occupied() else {
            throw Failure.message("Finish editing settings to apply changes.")
        }
        try apply(profile.only(selected)) { saveLocal in
            var backup = previous
            for (id, key) in state.current?.revision.shortcuts ?? [:] where !resolve(id) {
                backup.shortcuts?[id] = key
            }
            try store.transaction(before: backup) { store in
                try saveLocal(store)
                try store.save(next, as: "sync-state")
            }
        }
        state = next
        pending = next.current?.pending ?? false
        generation += 1
        backups = try store.history()
        status = connected ? (pending ? "Waiting to write changes" : "Folder settings applied") : "Sync is off"
    }

    func restoredProfile(_ backup: Store.Backup) -> SyncProfile {
        var profile = (state.current?.revision.profile ?? SyncProfile()).overlaid(by: backup.profile.only(selected))
        for id in unresolved { profile.shortcuts?[id] = state.current?.revision.shortcuts[id] }
        return profile
    }

    func removeReservation(_ id: String) {
        perform { [self] in
            guard var history = state.current, !resolve(id), review == nil else { return }
            var profile = history.revision.profile
            guard profile.shortcuts?.removeValue(forKey: id) != nil else { return }
            history.revision = Revision(group: history.revision.group, writer: state.writer,
                                        parents: [history.revision], sections: selected, profile: profile)
            history.paths?[id] = nil
            history.pending = true
            var next = state
            next.current = history
            try persist(next)
            schedule()
        }
    }

    func restore(_ backup: Store.Backup, expecting preview: SyncProfile) {
        perform { [self] in
            let current = try local()
            guard current == preview, review == nil else { throw Failure.message("Settings changed. Review again.") }
            let profile = restoredProfile(backup)
            try profile.validate()
            try validate(profile.only(selected))
            var next = state
            if let old = state.current {
                let revision = Revision(group: old.revision.group, writer: state.writer,
                                        parents: [old.revision], sections: selected, profile: profile)
                next.current = .init(revision: revision, folder: old.folder, local: projected(profile),
                                     pending: true, observed: old.observed, paths: paths(for: profile))
            }
            try install(profile, previous: current, next: next)
            schedule()
        }
    }
}
