import CommandAPI
import Foundation

/// The chats saved on this Mac, one file for each.
public struct ChatFiles: Sendable {
    private struct Header: Decodable { let version: Int }

    private struct Record: Codable {
        var version = 1
        let value: Conversation
    }

    private let directory: URL
    private var deletions: URL { directory.appending(path: "deleted.json") }

    public init(directory: URL = .applicationSupportDirectory.appending(path: "Capeshift/Chats")) {
        self.directory = directory
    }

    /// Leaves out chats that can’t be read.
    func load() throws -> (conversations: [Conversation], deleted: Set<UUID>) {
        guard FileManager.default.fileExists(atPath: directory.path) else { return ([], []) }
        let deleted = try deleted()
        let conversations = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ).compactMap { file -> Conversation? in
            // Such as a copy that the user keeps.
            guard file.pathExtension == "json", let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent), !deleted.contains(id),
                var conversation = try? read(file), conversation.id == id
            else { return nil }
            for turn in conversation.turns where turn.state == .running {
                conversation.update(turn.id) {
                    $0.state = .failed
                    $0.problem = "Capeshift quit before the answer was complete."
                }
            }
            return conversation
        }
        return (conversations, deleted)
    }

    func save(_ conversation: Conversation) throws {
        let file = file(conversation.id)
        if FileManager.default.fileExists(atPath: file.path) {
            do { _ = try read(file) } catch {
                throw Failure.message("Couldn’t read the saved chat, so it wasn’t replaced.")
            }
        }
        try write(Record(value: conversation), to: file)
    }

    /// Remembers that the chat is deleted, so that it isn’t loaded again and can’t come back from another Mac.
    func markDeleted(_ id: UUID) throws {
        let deleted = try deleted()
        guard !deleted.contains(id) else { return }
        try write(deleted.union([id]).sorted { $0.uuidString < $1.uuidString }, to: deletions)
    }

    func removeFile(_ id: UUID) throws {
        let file = file(id)
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
    }

    private func file(_ id: UUID) -> URL { directory.appending(path: id.uuidString + ".json") }

    private func read(_ file: URL) throws -> Conversation {
        let data = try Data(contentsOf: file)
        guard try JSONDecoder().decode(Header.self, from: data).version == 1 else { throw Failure.invalid }
        return try JSONDecoder().decode(Record.self, from: data).value
    }

    /// The chats that were deleted here.
    func deleted() throws -> Set<UUID> {
        guard FileManager.default.fileExists(atPath: deletions.path) else { return [] }
        do { return try JSONDecoder().decode(Set<UUID>.self, from: Data(contentsOf: deletions)) } catch {
            throw Failure.message("Couldn’t read the list of deleted chats.")
        }
    }

    private func write(_ value: some Encodable, to file: URL) throws {
        let manager = FileManager.default
        let data = try JSONEncoder().encode(value)
        try manager.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try data.write(to: file, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
