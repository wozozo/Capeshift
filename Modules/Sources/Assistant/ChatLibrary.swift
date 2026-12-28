import CommandAPI
import Foundation

/// The chats of the user, and the answers that are arriving.
@MainActor public final class ChatLibrary: ObservableObject {
    /// Newest first.
    @Published private(set) var conversations = [Conversation]()
    /// Nil is a new chat, which is saved with its first question.
    @Published var selected: UUID? { didSet { if selected != oldValue { issue = nil } } }
    @Published private(set) var running = Set<UUID>()
    /// The text that isn’t sent yet, by chat.
    @Published var drafts = [UUID?: String]()
    /// The questions that wait for the user, by chat.
    @Published private(set) var questions = [UUID: ChatQuestion]()
    /// The answers that the user is typing to them, by chat.
    @Published var replies = [UUID: String]()
    /// Goes up when the user is about to type, so that the composer takes the keyboard.
    @Published private(set) var focus = 0
    /// Why the last action failed.
    @Published private(set) var issue: String?
    /// What was chosen for the next question, by chat.
    @Published private var choices = [UUID?: Choice]()
    /// Called after an answer is complete or a chat is deleted.
    public var changed: () -> Void = {}

    private struct Choice {
        var model: ModelChoice?
        var options: ChatOptions?
    }

    private let assistant: Assistant
    private let files: ChatFiles
    private var tasks = [UUID: Task<Void, Never>]()
    /// Where the answers to the questions go.
    private var waits = [UUID: AsyncStream<String?>.Continuation]()
    /// Why the chats couldn’t be read. Nothing is changed then.
    private var unreadable: String?

    public init(_ assistant: Assistant, files: ChatFiles) {
        self.assistant = assistant
        self.files = files
        do {
            conversations = try files.load().conversations
            sort()
            selected = conversations.first?.id
        } catch {
            unreadable = error.localizedDescription
            issue = unreadable
        }
    }

    func newChat() {
        selected = nil
        focusComposer()
    }

    func focusComposer() { focus += 1 }

    func conversation(_ id: UUID?) -> Conversation? { conversations.first { $0.id == id } }

    func model(for id: UUID?) -> ModelChoice {
        choices[id]?.model ?? conversation(id)?.turns.last?.model ?? assistant.preferences.defaultModel
    }

    func options(for id: UUID?) -> ChatOptions {
        choices[id]?.options ?? conversation(id)?.turns.last?.options ?? ChatOptions()
    }

    /// The last three models that chats used.
    var recentModels: [ModelChoice] {
        var result = [ModelChoice]()
        for turn in conversations.flatMap(\.turns).sorted(by: { $0.date > $1.date }) where !result.contains(where: { $0.id == turn.model.id }) {
            result.append(turn.model)
            if result.count == 3 { break }
        }
        return result
    }

    func choose(_ model: ModelChoice, for id: UUID?) { choices[id, default: Choice()].model = model }

    func set(_ options: ChatOptions, for id: UUID?) { choices[id, default: Choice()].options = options }

    /// Sends the draft of the selected chat. It stays if it can’t be sent.
    func send() {
        let id = selected
        let text = (drafts[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let conversation = conversation(id)
        // The clock of a Mac that added the last turn may be ahead.
        let date = max(.now, (conversation?.updated ?? .distantPast).addingTimeInterval(0.001))
        let turn = ChatTurn(id: UUID(), date: date, model: model(for: id), options: savedOptions(for: id), text: text)
        guard let sent = ask(turn, in: conversation ?? Conversation(turns: [])) else { return }
        drafts[id] = nil
        choices[id] = nil
        selected = sent
    }

    /// Asks the last question again if it has no complete answer.
    func retry(_ id: UUID) {
        guard let conversation = conversation(id), let last = conversation.turns.last, last.state != .done else { return }
        let turn = ChatTurn(
            id: last.id, date: last.date, model: model(for: id), options: savedOptions(for: id),
            command: last.command, text: last.text, source: last.source)
        if ask(turn, in: conversation) != nil { choices[id] = nil }
    }

    private func savedOptions(for id: UUID?) -> ChatOptions? {
        var options = options(for: id)
        if options.instructions?.allSatisfy(\.isWhitespace) == true { options.instructions = nil }
        return options == ChatOptions() ? nil : options
    }

    func stop(_ id: UUID) { tasks[id]?.cancel() }

    /// Nil closes the question without an answer. Does nothing if it isn’t waiting anymore or if the answer is blank.
    func answer(_ question: ChatQuestion.ID, in chat: UUID, with text: String?) {
        let text = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard questions[chat]?.id == question, text != "" else { return }
        waits[chat]?.yield(text)
        endQuestion(in: chat)
    }

    private func wait(for question: ChatQuestion, in chat: UUID) async throws -> String? {
        // A stream also ends when the task is cancelled.
        let (stream, continuation) = AsyncStream.makeStream(of: String?.self)
        waits[chat] = continuation
        questions[chat] = question
        defer { endQuestion(in: chat) }
        var answers = stream.makeAsyncIterator()
        let answer = await answers.next()
        try Task.checkCancellation()
        return answer ?? nil
    }

    private func endQuestion(in chat: UUID) {
        waits.removeValue(forKey: chat)?.finish()
        questions[chat] = nil
        replies[chat] = nil
    }

    func delete(_ id: UUID) {
        do {
            try checkReadable()
            try erase(id)
        } catch { issue = error.localizedDescription }
        changed()
    }

    /// Continues the answer of a command in a new chat.
    public func start(from answer: AssistantAnswer) throws {
        try checkReadable()
        let turn = ChatTurn(
            id: UUID(), date: .now, model: answer.model, command: answer.command, text: answer.request,
            source: answer.source, answer: answer.text, state: .done)
        let conversation = Conversation(turns: [turn])
        try files.save(conversation)
        put(conversation)
        selected = conversation.id
        focus += 1
        changed()
    }

    /// Exchanges complete turns and deletions with the chats folder that Macs share. Returns a note about files that
    /// couldn’t be used.
    public func sync(with url: URL) async throws -> String? {
        try checkReadable()
        let conversations = conversations, deleted = try files.deleted()
        let changes = try await Task.detached {
            try ChatFolder(url: url).exchange(conversations, deleted: deleted)
        }.value
        try apply(changes)
        return note(changes)
    }

    /// One chat that can’t be saved doesn’t hold back the others.
    private func apply(_ changes: ChatFolder.Changes) throws {
        // The user may have deleted chats meanwhile.
        let deleted = try files.deleted()
        var problem: Error?
        // A chat that is getting an answer goes the next time.
        for id in changes.deleted where conversation(id) != nil && !running.contains(id) {
            do {
                try erase(id)
            } catch { problem = error }
        }
        for (id, turns) in changes.turns where !deleted.contains(id) {
            var next = conversation(id) ?? Conversation(id: id, turns: [])
            next.add(turns)
            do {
                try files.save(next)
                put(next)
            } catch { problem = error }
        }
        if let problem { throw problem }
    }

    private func note(_ changes: ChatFolder.Changes) -> String? {
        func files(_ count: Int) -> String { count == 1 ? "1 chat file" : "\(count) chat files" }
        var notes = [String]()
        if changes.unreadable > 0 { notes.append("\(files(changes.unreadable)) can’t be read.") }
        if changes.waiting > 0 { notes.append("Waiting for \(files(changes.waiting)) to download.") }
        if let problem = changes.problem { notes.append(problem) }
        return notes.isEmpty ? nil : notes.joined(separator: " ")
    }

    /// Saves the question before it is sent. Returns the ID of the chat, or nil if nothing was sent.
    private func ask(_ turn: ChatTurn, in conversation: Conversation) -> UUID? {
        let id = conversation.id
        guard !running.contains(id) else { return nil }
        let earlier = conversation.turns.filter { $0.id != turn.id }
        var next = conversation
        next.add([turn])
        do {
            try checkReadable()
            try assistant.checkReply(to: turn, after: earlier)
            try files.save(next)
        } catch {
            issue = error.localizedDescription
            return nil
        }
        issue = nil
        put(next)
        running.insert(id)
        tasks[id] = Task {
            let result: Result<String, Error>
            do {
                result = .success(
                    try await assistant.reply(to: turn, after: earlier, session: id,
                        ask: { try await self.wait(for: $0, in: id) },
                        progress: { text, steps in
                            self.update(turn.id, in: id) {
                                $0.answer = text
                                $0.steps = steps.isEmpty ? nil : steps
                            }
                        }))
            } catch { result = .failure(error) }
            finish(turn.id, in: id, result)
        }
        return id
    }

    private func finish(_ turn: UUID, in id: UUID, _ result: Result<String, Error>) {
        // Deleted meanwhile.
        guard tasks[id] != nil else { return }
        update(turn, in: id) {
            switch result {
            case .success(let text):
                $0.answer = text
                $0.state = .done
            case .failure(is CancellationError):
                $0.state = .stopped
                $0.problem = "Stopped."
            case .failure(let error):
                $0.state = .failed
                $0.problem = error.localizedDescription
            }
        }
        tasks[id] = nil
        running.remove(id)
        if let conversation = conversation(id) {
            do { try files.save(conversation) } catch {
                issue = "Couldn’t save “\(conversation.title)”. \(error.localizedDescription)"
            }
        }
        if case .success = result { changed() }
    }

    private func update(_ turn: UUID, in id: UUID, _ change: (inout ChatTurn) -> Void) {
        guard let index = conversations.firstIndex(where: { $0.id == id }) else { return }
        conversations[index].update(turn, change)
    }

    private func put(_ conversation: Conversation) {
        if let index = conversations.firstIndex(where: { $0.id == conversation.id }) {
            conversations[index] = conversation
        } else {
            conversations.append(conversation)
        }
        sort()
    }

    private func remove(_ id: UUID) {
        tasks.removeValue(forKey: id)?.cancel()
        endQuestion(in: id)
        running.remove(id)
        drafts[id] = nil
        choices[id] = nil
        conversations.removeAll { $0.id == id }
        if selected == id { selected = nil }
    }

    /// The chat is gone once the deletion is saved, even if its file can’t be removed.
    private func erase(_ id: UUID) throws {
        try files.markDeleted(id)
        remove(id)
        try files.removeFile(id)
    }

    private func sort() { conversations.sort { ($0.updated, $0.id.uuidString) > ($1.updated, $1.id.uuidString) } }

    private func checkReadable() throws {
        if let unreadable { throw Failure.message(unreadable) }
    }
}
