import CommandAPI
import Foundation

/// The chats in the sync folder. Each complete turn is a file that never changes, so two Macs can’t disagree about one.
struct ChatFolder: Sendable {
    /// What this Mac lacks.
    struct Changes: Equatable, Sendable {
        var turns = [UUID: [ChatTurn]]()
        var deleted = Set<UUID>()
        var unreadable = 0
        /// Files that the cloud service hasn’t downloaded yet.
        var waiting = 0
        /// Why something couldn’t be written.
        var problem: String?
    }

    /// The files of a chat. A cloud service may have made copies of them or of their folder.
    private struct Listing {
        var turns = [UUID: [URL]]()
        var marked = false
    }

    private struct Work {
        var marks = [UUID]()
        var turns = [(chat: UUID, turn: ChatTurn)]()
        var removals = [(chat: UUID, file: URL)]()
        var isEmpty: Bool { marks.isEmpty && turns.isEmpty && removals.isEmpty }
    }

    private enum Reading { case turn(ChatTurn), waiting, unreadable }

    private static let maxSize = 10_485_760

    private let url: URL

    init(url: URL) { self.url = url }

    /// Writes what the folder lacks and returns what this Mac lacks. A failure to write doesn’t hold back the rest.
    func exchange(_ conversations: [Conversation], deleted: Set<UUID>) throws -> Changes {
        var (changes, work) = try coordinate(writing: false) { folder in
            let (chats, unreadable) = try folder.list()
            var changes = folder.changes(chats, conversations, deleted: deleted)
            changes.unreadable += unreadable.count
            return (changes, Self.work(chats, conversations, deleted: deleted, skipping: unreadable))
        }
        // Writing without need would wake every Mac that watches the folder.
        if !work.isEmpty {
            do {
                try coordinate(writing: true) { folder in
                    // Another Mac may have changed the folder since.
                    let (chats, unreadable) = try folder.list()
                    try folder.perform(Self.work(chats, conversations, deleted: deleted, skipping: unreadable))
                }
            } catch { changes.problem = error.localizedDescription }
        }
        return changes
    }

    private func coordinate<T>(writing: Bool, _ work: (ChatFolder) throws -> T) throws -> T {
        let coordinator = NSFileCoordinator()
        var error: NSError?
        var result: Result<T, Error>?
        let access: (URL) -> Void = { location in result = Result { try work(ChatFolder(url: location)) } }
        if writing {
            coordinator.coordinate(writingItemAt: url, options: [], error: &error, byAccessor: access)
        } else {
            coordinator.coordinate(readingItemAt: url, options: [], error: &error, byAccessor: access)
        }
        if let error { throw error }
        guard let result else { throw Failure.message("The sync folder is unavailable.") }
        return try result.get()
    }

    /// Names are enough to tell what is there. `unreadable` has the chats whose folder can’t be listed.
    private func list() throws -> (chats: [UUID: Listing], unreadable: Set<UUID>) {
        let manager = FileManager.default
        guard manager.fileExists(atPath: url.path) else { return ([:], []) }
        guard try isFolder(url) else { throw Failure.message("Unexpected item in the sync folder.") }
        var chats = [UUID: Listing](), unreadable = Set<UUID>()
        for folder in try manager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
            guard let chat = Self.id(folder.lastPathComponent) else { continue }
            guard (try? isFolder(folder)) == true,
                let files = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            else {
                unreadable.insert(chat)
                continue
            }
            for file in files where file.pathExtension == "json" {
                let name = file.deletingPathExtension().lastPathComponent
                if name == "deleted" || name.hasPrefix("deleted ") {
                    chats[chat, default: Listing()].marked = true
                } else if let turn = Self.id(name) {
                    chats[chat, default: Listing()].turns[turn, default: []].append(file)
                }
            }
        }
        return (chats, unreadable)
    }

    /// The ID at the start of a name, because copies have more after it.
    private static func id(_ name: String) -> UUID? { UUID(uuidString: String(name.prefix(36))) }

    private func isFolder(_ url: URL) throws -> Bool {
        let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return info.isDirectory == true && info.isSymbolicLink != true
    }

    private func changes(_ chats: [UUID: Listing], _ conversations: [Conversation], deleted: Set<UUID>) -> Changes {
        let known = Dictionary(uniqueKeysWithValues: conversations.map { ($0.id, Self.complete($0)) })
        var changes = Changes()
        for (chat, listing) in chats {
            if listing.marked {
                changes.deleted.insert(chat)
                continue
            }
            guard !deleted.contains(chat) else { continue }
            for (id, files) in listing.turns where known[chat]?[id] == nil {
                switch read(id, from: files) {
                case .turn(let turn): changes.turns[chat, default: []].append(turn)
                case .waiting: changes.waiting += 1
                case .unreadable: changes.unreadable += 1
                }
            }
        }
        return changes
    }

    private static func complete(_ conversation: Conversation) -> [UUID: ChatTurn] {
        Dictionary(uniqueKeysWithValues: conversation.turns.filter { $0.state == .done }.map { ($0.id, $0) })
    }

    /// Takes the first copy that can be read.
    private func read(_ id: UUID, from files: [URL]) -> Reading {
        var result = Reading.unreadable
        for file in files {
            guard let info = try? file.resourceValues(forKeys: [
                .isRegularFileKey, .fileSizeKey, .ubiquitousItemDownloadingStatusKey,
            ]), info.isRegularFile == true, (info.fileSize ?? 0) <= Self.maxSize else { continue }
            if let status = info.ubiquitousItemDownloadingStatus, status != .current {
                try? FileManager.default.startDownloadingUbiquitousItem(at: file)
                result = .waiting
                continue
            }
            if let data = try? Data(contentsOf: file), let turn = try? JSONDecoder().decode(ChatTurn.self, from: data),
                turn.version == ChatTurn.version, turn.id == id, turn.state == .done
            {
                return .turn(turn)
            }
        }
        return result
    }

    private static func work(
        _ chats: [UUID: Listing], _ conversations: [Conversation], deleted: Set<UUID>, skipping unreadable: Set<UUID>
    ) -> Work {
        var work = Work()
        work.marks = deleted.filter { chats[$0]?.marked != true && !unreadable.contains($0) }
        // The mark wins over turns that another Mac added at the same time.
        for (chat, listing) in chats where listing.marked || deleted.contains(chat) {
            work.removals += listing.turns.values.joined().map { (chat, $0) }
        }
        for conversation in conversations
        where !deleted.contains(conversation.id) && chats[conversation.id]?.marked != true
            && !unreadable.contains(conversation.id)
        {
            for (id, turn) in complete(conversation) where chats[conversation.id]?.turns[id] == nil {
                work.turns.append((conversation.id, turn))
            }
        }
        return work
    }

    /// Does all that it can, and then throws the first error.
    private func perform(_ work: Work) throws {
        var problem: Error?
        func attempt(_ action: () throws -> Void) -> Bool {
            do { try action() } catch {
                problem = problem ?? error
                return false
            }
            return true
        }
        // Every Mac writes the same bytes. Without its mark, a chat keeps its turns.
        let unmarked = Set(work.marks.filter { chat in !attempt { try write(["version": 1], named: "deleted", in: chat) } })
        for (chat, file) in work.removals where !unmarked.contains(chat) {
            _ = attempt { try FileManager.default.removeItem(at: file) }
        }
        for (chat, turn) in work.turns { _ = attempt { try write(turn, named: turn.id.uuidString, in: chat) } }
        if let problem { throw problem }
    }

    private func write(_ value: some Encodable, named name: String, in chat: UUID) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(value)
        let folder = url.appending(path: chat.uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appending(path: name + ".json"), options: .atomic)
    }
}
