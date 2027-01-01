import CommandAPI
import Foundation

public struct AssistantPreferences: Codable, Equatable, Sendable {
    public var enabled = false
    /// Whether models may search the web in chats. Like `enabled`, each Mac decides.
    var searches = false
    var defaultModel = ModelChoice.standard
    /// The models of the built-in commands that don’t follow the default, by command ID.
    var models = [String: ModelChoice]()

    public init() {}

    // Files from before models could be chosen have only `enabled`.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? enabled
        searches = try values.decodeIfPresent(Bool.self, forKey: .searches) ?? searches
        defaultModel = try values.decodeIfPresent(ModelChoice.self, forKey: .defaultModel) ?? defaultModel
        models = try values.decodeIfPresent([String: ModelChoice].self, forKey: .models) ?? models
    }

    func model(for command: AssistantCommand) -> ModelChoice { models[command.rawValue] ?? defaultModel }
}

/// The answer of a command, with what a chat needs to continue it.
public struct AssistantAnswer: Equatable, Sendable {
    public let text: String
    /// The name of the command.
    let command: String
    /// What the command asks for, without the part of its prompt that forbids questions about the text.
    let request: String
    /// The text as it was sent.
    let source: String
    let model: ModelChoice

    fileprivate func with(_ text: String) -> AssistantAnswer {
        AssistantAnswer(text: text, command: command, request: request, source: source, model: model)
    }

    /// Puts the whitespace around the source also around the answer.
    fileprivate func keepingWhitespace() -> AssistantAnswer {
        with(
            source.prefix(while: \.isWhitespace) + text
                + String(source.reversed().prefix(while: \.isWhitespace).reversed()))
    }
}

/// Translates and summarizes text, or runs the user’s own prompts on it, with models of OpenCode Go.
@MainActor public final class Assistant: ObservableObject {
    /// Called with all the text so far, each time more of it arrives.
    public typealias Partial = @MainActor (String) -> Void
    /// Shows a question to the user and waits. Nil if the user closed it.
    typealias Ask = @MainActor (ChatQuestion) async throws -> String?
    /// Called with all the text and the steps so far, each time more arrives.
    typealias Progress = @MainActor (_ answer: String, _ steps: [ChatStep]) -> Void
    /// The lines of the response and its HTTP status.
    typealias Send = (URLRequest) async throws -> (AsyncThrowingStream<String, Error>, Int)

    @Published public private(set) var preferences: AssistantPreferences
    /// The models to choose from. Nil until they are read.
    @Published private(set) var catalog: [ModelInfo]?
    /// Why the last attempt to read the models failed.
    @Published private(set) var catalogIssue: String?
    private var readingModels = false
    private let issue: String?
    private let key: APIKey
    private let send: Send
    private let save: (AssistantPreferences) throws -> Void

    /// Pass nil and the reason if the settings can’t be read, so they are never overwritten.
    public convenience init(
        _ preferences: AssistantPreferences?, issue: String? = nil,
        save: @escaping (AssistantPreferences) throws -> Void
    ) {
        // Keeps neither a cache nor cookies.
        let configuration = URLSessionConfiguration.ephemeral
        // Without any data for a minute. A model that thinks for long still sends data meanwhile.
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 300
        let session = URLSession(configuration: configuration)
        self.init(
            preferences, issue: issue, key: .saved,
            send: { try await Self.stream($0, in: session) }, save: save)
    }

    init(
        _ preferences: AssistantPreferences?, issue: String?, key: APIKey,
        send: @escaping Send,
        save: @escaping (AssistantPreferences) throws -> Void
    ) {
        self.preferences = preferences ?? AssistantPreferences()
        self.issue = preferences == nil ? issue ?? "Couldn’t read the settings." : nil
        self.key = key
        self.send = send
        self.save = save
    }

    static func stream(
        _ request: URLRequest, in session: URLSession
    ) async throws -> (AsyncThrowingStream<String, Error>, Int) {
        let (bytes, response) = try await session.bytes(for: request)
        return (lines(of: bytes), (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    private static func body(_ lines: AsyncThrowingStream<String, Error>) async throws -> String {
        var body = ""
        for try await line in lines { body += line + "\n" }
        // A cancelled stream ends without an error.
        try Task.checkCancellation()
        return body
    }

    /// Splits at line feeds only. `AsyncLineSequence` also splits at characters that JSON may contain, such as U+2028.
    nonisolated static func lines<Bytes: AsyncSequence & Sendable>(
        of bytes: Bytes
    ) -> AsyncThrowingStream<String, Error> where Bytes.Element == UInt8 {
        AsyncThrowingStream { stream in
            let task = Task {
                do {
                    var line = [UInt8]()
                    func end() {
                        if line.last == UInt8(ascii: "\r") { line.removeLast() }
                        stream.yield(String(decoding: line, as: UTF8.self))
                        line = []
                    }
                    for try await byte in bytes {
                        if byte == UInt8(ascii: "\n") { end() } else { line.append(byte) }
                    }
                    if !line.isEmpty { end() }
                    stream.finish()
                } catch { stream.finish(throwing: error) }
            }
            stream.onTermination = { _ in task.cancel() }
        }
    }

    public func update(_ preferences: AssistantPreferences) throws {
        if let issue { throw Failure.message(issue) }
        try save(preferences)
        self.preferences = preferences
    }

    /// Takes settings that `commit` saves, possibly together with others.
    public func replace(_ next: AssistantPreferences, commit: () throws -> Void) throws {
        if let issue { throw Failure.message(issue) }
        try commit()
        preferences = next
    }

    func hasKey() throws -> Bool { try key.read() != nil }

    /// Whether the key comes from the user's file, so it can't be changed here.
    var keyInFile: Bool { key.inFile() }

    func setKey(_ value: String) throws {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw Failure.message("Enter an API key.") }
        try key.write(value)
    }

    func removeKey() throws { try key.write(nil) }

    /// Keeps the previous models if they can’t be read. Does nothing while another refresh is running.
    public func refreshModels() async {
        guard !readingModels else { return }
        readingModels = true
        defer { readingModels = false }
        do {
            let (lines, status) = try await send(ModelRequest.models())
            guard status == 200 else { throw Failure.message("OpenCode Go didn’t return the list of models.") }
            catalog = try ModelInfo.parse(Data(await Self.body(lines).utf8))
            catalogIssue = nil
        } catch is CancellationError {
        } catch URLError.cancelled {
        } catch { catalogIssue = error.localizedDescription }
    }

    /// Keeps the whitespace around the text, so that the translation can take its place.
    public func translate(_ text: String, partial: Partial = { _ in }) async throws -> AssistantAnswer {
        try await answer(
            text, limit: 10_000, prompt: translationPrompt(languages: Locale.preferredLanguages), for: job(.translate),
            partial: partial
        ).keepingWhitespace()
    }

    public func summarize(_ text: String, partial: Partial = { _ in }) async throws -> AssistantAnswer {
        try await answer(
            text, limit: 50_000, prompt: summaryPrompt(languages: Locale.preferredLanguages), for: job(.summarize),
            partial: partial)
    }

    public func summarizePage(_ page: String, partial: Partial = { _ in }) async throws -> AssistantAnswer {
        try await answerPage(
            page, prompt: pagePrompt(languages: Locale.preferredLanguages), for: job(.summarizePage),
            partial: partial)
    }

    /// `page` is the text of the video's page, in which Raycast Companion includes the transcript.
    public func summarizeVideo(_ page: String, partial: Partial = { _ in }) async throws -> AssistantAnswer {
        guard hasTranscript(page) else {
            throw Failure.message("No transcript found. Open a YouTube video that has captions.")
        }
        return try await answerPage(
            page, prompt: videoPrompt(languages: Locale.preferredLanguages), for: job(.summarizeVideo),
            partial: partial)
    }

    /// `text` is the selected text or the text of the page, as the command asks for.
    public func run(
        _ command: AICommand, on text: String, partial: Partial = { _ in }
    ) async throws -> AssistantAnswer {
        let prompt = commandPrompt(command.prompt)
        let job = Job(
            command: command.name, request: command.prompt, model: command.model ?? preferences.defaultModel)
        guard command.input == .selection else {
            return try await answerPage(text, prompt: prompt, for: job, partial: partial)
        }
        let reply = try await answer(text, limit: 50_000, prompt: prompt, for: job, partial: partial)
        return command.output == .replace ? reply.keepingWhitespace() : reply
    }

    /// Throws if the question can’t be sent, so that the user can change it first.
    func checkReply(to asking: ChatTurn, after turns: [ChatTurn]) throws {
        _ = try savedKey()
        let tools = tools(for: asking)
        try checkLength(messages(asking, after: turns, tools: tools), tools: tools, model: asking.model)
    }

    /// What the model may do while it answers. Models that aren’t known to accept tools get none.
    func tools(for asking: ChatTurn) -> [ChatTool] {
        guard catalog?.first(where: { $0.id == asking.model.id })?.tools == true else { return [] }
        return preferences.searches && asking.options?.search != false ? [.search, .question] : [.question]
    }

    /// Answers the last question of a chat, given the turns before it. Runs the tools that the model calls meanwhile.
    func reply(
        to asking: ChatTurn, after turns: [ChatTurn], session: UUID, ask: @escaping Ask = { _ in nil },
        progress: @escaping Progress = { _, _ in }
    ) async throws -> String {
        // Models may stop calling tools when told to, so the last requests only give them the chance.
        let maxRequests = 20, maxRuns = 15
        // The model may have changed since the user set it, and one that doesn’t accept it could refuse the question.
        let accepts = catalog?.first { $0.id == asking.model.id }?.temperature == true
        let tools = tools(for: asking)
        var messages = messages(asking, after: turns, tools: tools)
        /// What the model wrote before it called tools.
        var text = ""
        let run = ChatToolRun(tools, search: search, ask: ask) { progress(text, $0) }
        for request in 1...maxRequests {
            try checkLength(messages, tools: tools, model: asking.model)
            let reply = try await receive(
                messages, session: session, model: asking.model, temperature: accepts ? asking.options?.temperature : nil,
                tools: tools
            ) { progress(joined(text, $0), run.steps) }
            let calls = try reply.calls()
            guard !calls.isEmpty else {
                text = joined(text, try reply.finished(allowingEmpty: !text.isEmpty))
                progress(text, run.steps)
                return text
            }
            text = joined(text, reply.text)
            messages.append(
                .init(
                    role: "assistant", content: reply.text, toolCalls: calls,
                    reasoningContent: reply.reasoning.isEmpty ? nil : reply.reasoning))
            for call in calls {
                let room = limit(of: asking.model) - length(messages, tools: tools)
                let result = request <= maxRuns
                    ? try await run.result(of: call, room: room) : "Tool limit reached. Answer with what you have."
                messages.append(.init(role: "tool", content: result, toolCallId: call.id))
            }
        }
        throw Failure.message("The answer needed too many steps.")
    }

    private func messages(_ asking: ChatTurn, after turns: [ChatTurn], tools: [ChatTool]) -> [ModelRequest.Message] {
        chatMessages(turns, asking: asking, languages: Locale.preferredLanguages, tools: tools)
    }

    private func checkLength(_ messages: [ModelRequest.Message], tools: [ChatTool], model: ModelChoice) throws {
        // Leaving out old messages would change the answers without a word.
        guard length(messages, tools: tools) <= limit(of: model) else {
            throw Failure.message("This chat is too long for \(model.name). Start a new chat or choose another model.")
        }
    }

    /// How many characters the model gets.
    private func length(_ messages: [ModelRequest.Message], tools: [ChatTool]) -> Int {
        let definitions = tools.reduce(0) { $0 + ((try? JSONEncoder().encode($1.definition).count) ?? 0) }
        return messages.reduce(definitions) { sum, message in
            sum + message.content.count + (message.reasoningContent?.count ?? 0)
                + (message.toolCalls ?? []).reduce(0) { $0 + $1.name.count + $1.arguments.count }
        }
    }

    private func savedKey() throws -> String {
        guard let key = try key.read() else { throw Failure.message("Enter your OpenCode Go API key in Settings.") }
        return key
    }

    /// Searches the web, which costs money. Throws a `ChatSearch.Problem` if it doesn’t work.
    func search(_ query: String) async throws -> [ChatSearch.Result] {
        guard preferences.searches else { throw ChatSearch.Problem.turnedOff }
        return try ChatSearch.results(await askSearch { try ChatSearch.request(query, key: $0) })
    }

    /// Why searches wouldn’t work, without running one.
    func searchProblem() async -> ChatSearch.Problem? {
        do {
            _ = try await askSearch(ChatSearch.availability)
            return nil
        } catch { return error as? ChatSearch.Problem }
    }

    /// Throws a `ChatSearch.Problem` or a `CancellationError`.
    private func askSearch(_ request: (String) throws -> URLRequest) async throws -> String {
        guard let key = try? savedKey() else { throw ChatSearch.Problem.key }
        do {
            let (lines, status) = try await send(request(key))
            if let problem = ChatSearch.Problem(status: status) { throw problem }
            return try await Self.body(lines)
        } catch let problem as ChatSearch.Problem {
            throw problem
        } catch URLError.cancelled {
            throw CancellationError()
        } catch is CancellationError {
            throw CancellationError()
        } catch { throw ChatSearch.Problem.unavailable }
    }

    /// How many characters a chat can have. Counts each one as a token, which is more than most text needs.
    func limit(of model: ModelChoice) -> Int { catalog?.first { $0.id == model.id }?.limit ?? 200_000 }

    private func job(_ command: AssistantCommand) -> Job {
        Job(command: command.title, request: command.request, model: preferences.model(for: command))
    }

    /// Uses only the start of a page that is too long, and says so.
    private func answerPage(
        _ page: String, prompt: String, for job: Job, partial: Partial
    ) async throws -> AssistantAnswer {
        let limit = 100_000
        let start = String(page.prefix(limit))
        let reply = try await answer(start, limit: limit, prompt: prompt, for: job, partial: partial)
        return start.count < page.count ? reply.with(reply.text + "\n\n(First 100,000 characters only)") : reply
    }

    private func answer(
        _ text: String, limit: Int, prompt: String, for job: Job, partial: Partial
    ) async throws -> AssistantAnswer {
        guard !text.allSatisfy(\.isWhitespace) else { throw Failure.message("Select some text first.") }
        guard text.count <= limit else {
            let limit = limit.formatted(.number.locale(Locale(identifier: "en_US")))
            throw Failure.message("Select up to \(limit) characters.")
        }
        let reply = try await complete(
            [.init(role: "system", content: prompt), .init(role: "user", content: text)], session: UUID(),
            model: job.model, partial: partial)
        return AssistantAnswer(
            text: reply, command: job.command, request: job.request, source: text, model: job.model)
    }

    private func complete(
        _ messages: [ModelRequest.Message], session: UUID, model: ModelChoice, temperature: Double? = nil,
        partial: Partial
    ) async throws -> String {
        try await receive(messages, session: session, model: model, temperature: temperature, tools: [], partial: partial)
            .finished()
    }

    /// Sends one request and reads its response to the end.
    private func receive(
        _ messages: [ModelRequest.Message], session: UUID, model: ModelChoice, temperature: Double?, tools: [ChatTool],
        partial: Partial
    ) async throws -> ModelReply {
        let key = try savedKey()
        do {
            let (lines, status) = try await send(
                ModelRequest.make(messages, session: session, key: key, model: model, temperature: temperature, tools: tools))
            guard status == 200 else {
                throw ModelRequest.failure(try await Self.body(lines), status: status)
            }
            var reply = ModelReply()
            for try await line in lines where try reply.add(line) { partial(reply.text) }
            // A cancelled stream ends without an error.
            try Task.checkCancellation()
            return reply
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .timedOut: throw Failure.message("The answer took too long.")
            default: throw error
            }
        }
    }
}

/// Raycast Companion puts the transcript under this heading, after the description. Each part is a time, a dot and the text.
private func hasTranscript(_ page: String) -> Bool {
    guard let heading = page.range(of: "\n## Transcript\n") else { return false }
    return page[heading.upperBound...].contains(#/\n\*\*[\d:]+\*\* · \S/#)
}

/// What a command asks for, and the model it uses.
private struct Job {
    let command: String
    let request: String
    let model: ModelChoice
}

/// Puts an empty line between two parts of an answer.
private func joined(_ first: String, _ second: String) -> String {
    [first, second].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        .joined(separator: "\n\n")
}
