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

    private struct Contents {
        var chats = [UUID: Listing]()
        /// Chats whose folder or mark can’t be used. They are left alone.
        var unreadable = Set<UUID>()
        var waiting = Set<UUID>()
        var skipped: Set<UUID> { unreadable.union(waiting) }
    }

    /// Says that the chat was deleted.
    private struct Mark: Codable, Equatable { var version = 1 }

    private struct Work {
        var marks = [UUID]()
        var turns = [(chat: UUID, turn: ChatTurn)]()
        var removals = [(chat: UUID, file: URL)]()
        var isEmpty: Bool { marks.isEmpty && turns.isEmpty && removals.isEmpty }
    }

    private enum Reading<T> { case value(T), waiting, unreadable }

    private static let maxSize = 10_485_760

    private let url: URL

    init(url: URL) { self.url = url }

    /// Writes what the folder lacks and returns what this Mac lacks. A failure to write doesn’t hold back the rest.
    func exchange(_ conversations: [Conversation], deleted: Set<UUID>) throws -> Changes {
        var (changes, work) = try coordinate(writing: false) { folder in
            let contents = try folder.contents()
            return (
                folder.changes(contents, conversations, deleted: deleted),
                folder.work(contents, conversations, deleted: deleted)
            )
        }
        // Writing without need would wake every Mac that watches the folder.
        if !work.isEmpty {
            do {
                try coordinate(writing: true) { folder in
                    // Another Mac may have changed the folder since.
                    try folder.perform(folder.work(folder.contents(), conversations, deleted: deleted))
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

    private func contents() throws -> Contents {
        let manager = FileManager.default
        var contents = Contents()
        guard manager.fileExists(atPath: url.path) else { return contents }
        guard try isFolder(url) else { throw Failure.message("Unexpected item in the sync folder.") }
        var marks = [UUID: [URL]]()
        for folder in try manager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil) {
            guard let chat = Self.id(folder.lastPathComponent) else { continue }
            guard (try? isFolder(folder)) == true,
                let files = try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            else {
                contents.unreadable.insert(chat)
                continue
            }
            for file in files where file.pathExtension == "json" {
                let name = file.deletingPathExtension().lastPathComponent
                if name == "deleted" || name.hasPrefix("deleted ") {
                    marks[chat, default: []].append(file)
                } else if let turn = Self.id(name) {
                    contents.chats[chat, default: Listing()].turns[turn, default: []].append(file)
                }
            }
        }
        // A deletion can’t be undone, so the name of the mark isn’t enough.
        for (chat, files) in marks {
            switch read(Mark.self, from: files, where: { $0 == Mark() }) {
            case .value: contents.chats[chat, default: Listing()].marked = true
            case .waiting: contents.waiting.insert(chat)
            case .unreadable: contents.unreadable.insert(chat)
            }
        }
        for chat in contents.skipped { contents.chats[chat] = nil }
        return contents
    }

    /// The ID at the start of a name, because copies have more after it.
    private static func id(_ name: String) -> UUID? { UUID(uuidString: String(name.prefix(36))) }

    private func isFolder(_ url: URL) throws -> Bool {
        let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        return info.isDirectory == true && info.isSymbolicLink != true
    }

    private func changes(_ contents: Contents, _ conversations: [Conversation], deleted: Set<UUID>) -> Changes {
        let known = Dictionary(uniqueKeysWithValues: conversations.map { ($0.id, Self.complete($0)) })
        var changes = Changes()
        changes.unreadable = contents.unreadable.count
        changes.waiting = contents.waiting.subtracting(contents.unreadable).count
        for (chat, listing) in contents.chats {
            if listing.marked {
                changes.deleted.insert(chat)
                continue
            }
            guard !deleted.contains(chat) else { continue }
            for (id, files) in listing.turns where known[chat]?[id] == nil {
                switch read(ChatTurn.self, from: files, where: { Self.isValid($0, id) }) {
                case .value(let turn): changes.turns[chat, default: []].append(turn)
                case .waiting: changes.waiting += 1
                case .unreadable: changes.unreadable += 1
                }
            }
        }
        return changes
    }

    private static func complete(_ conversation: Conversation) -> [UUID: ChatTurn] {
        Dictionary(conversation.turns.filter { $0.state == .done }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private static func isValid(_ turn: ChatTurn, _ id: UUID) -> Bool {
        turn.version == ChatTurn.version && turn.id == id && turn.state == .done
    }

    /// Takes the first copy that can be read.
    private func read<T: Decodable>(_ type: T.Type, from files: [URL], where valid: (T) -> Bool) -> Reading<T> {
        var result = Reading<T>.unreadable
        for file in files {
            guard let info = try? file.resourceValues(forKeys: [
                .isRegularFileKey, .fileSizeKey, .ubiquitousItemDownloadingStatusKey,
            ]), info.isRegularFile == true, (info.fileSize ?? 0) <= Self.maxSize else { continue }
            if let status = info.ubiquitousItemDownloadingStatus, status != .current {
                try? FileManager.default.startDownloadingUbiquitousItem(at: file)
                result = .waiting
                continue
            }
            if let data = try? Data(contentsOf: file), let value = try? JSONDecoder().decode(type, from: data), valid(value) {
                return .value(value)
            }
        }
        return result
    }

    private func work(_ contents: Contents, _ conversations: [Conversation], deleted: Set<UUID>) -> Work {
        let chats = contents.chats, skipped = contents.skipped
        var work = Work()
        work.marks = deleted.filter { chats[$0]?.marked != true && !skipped.contains($0) }
        // The mark wins over turns that another Mac added at the same time.
        for (chat, listing) in chats where listing.marked || deleted.contains(chat) {
            // Removing a folder would take everything in it.
            let files = listing.turns.values.joined().filter {
                (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
            }
            work.removals += files.map { (chat, $0) }
        }
        for conversation in conversations
        where !deleted.contains(conversation.id) && chats[conversation.id]?.marked != true
            && !skipped.contains(conversation.id)
        {
            for (id, turn) in Self.complete(conversation) where chats[conversation.id]?.turns[id] == nil {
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
        let unmarked = Set(work.marks.filter { chat in !attempt { try write(Mark(), named: "deleted", in: chat) } })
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
