import CommandAPI
import Foundation

/// A question of the model that waits for the user. The ID is that of the step.
struct ChatQuestion: Equatable, Identifiable, Sendable {
    let id: UUID
    let text: String
    let options: [String]
}

/// Runs the tools that the model calls during one answer, and keeps what they did.
@MainActor final class ChatToolRun {
    static let maxSearches = 5
    /// Enough for the titles and addresses of all results, and for what the model writes after them.
    private static let minRoom = 3000
    private static let reserve = 1000

    private(set) var steps = [ChatStep]()
    private let tools: [ChatTool]
    private let search: (String) async throws -> [ChatSearch.Result]
    private let ask: Assistant.Ask
    /// Called after each change of the steps.
    private let changed: ([ChatStep]) -> Void
    /// Failed ones count too, because they may have cost money.
    private var searches = 0
    /// Why further searches would fail.
    private var problem: ChatSearch.Problem?

    init(
        _ tools: [ChatTool], search: @escaping (String) async throws -> [ChatSearch.Result],
        ask: @escaping Assistant.Ask, changed: @escaping ([ChatStep]) -> Void
    ) {
        self.tools = tools
        self.search = search
        self.ask = ask
        self.changed = changed
    }

    /// The result for the model, which also learns why a call failed. `room` is how many characters fit in the chat.
    func result(of call: ModelToolCall, room: Int) async throws -> String {
        guard let tool = ChatTool(rawValue: call.name), tools.contains(tool) else { return "There is no such tool." }
        do {
            switch tool {
            case .search: return try await runSearch(ChatTool.query(call.arguments), room: room)
            case .question:
                let (text, options) = try ChatTool.question(call.arguments)
                return try await runQuestion(text, options)
            }
        } catch let failure as Failure { return failure.localizedDescription }
    }

    private func runSearch(_ query: String, room: Int) async throws -> String {
        guard problem != nil || searches < Self.maxSearches else {
            return "Search limit reached. Answer with what you have."
        }
        // The search would cost money, and the answer would fail anyway.
        guard room >= Self.minRoom else { return "No room for more results. Answer with what you have." }
        let index = add(ChatStep(id: UUID(), kind: ChatStep.search, text: query))
        do {
            if let problem { throw problem }
            searches += 1
            let limit = room - Self.reserve
            let results = ChatSearch.fitting(try await search(query), limit: limit)
            update(index) { $0.sources = results.map { ChatSource(title: $0.title, url: $0.url) } }
            return ChatSearch.text(results, limit: limit)
        } catch let failure as ChatSearch.Problem {
            if failure.isFinal { problem = failure }
            update(index) { $0.problem = failure.message }
            return failure.message
        }
    }

    private func runQuestion(_ text: String, _ options: [String]) async throws -> String {
        let id = UUID()
        let index = add(ChatStep(id: id, kind: ChatStep.question, text: text, options: options))
        guard let answer = try await ask(ChatQuestion(id: id, text: text, options: options)) else {
            update(index) { $0.dismissed = true }
            return "The user dismissed the question."
        }
        update(index) { $0.answer = answer }
        return "The user answered: " + answer
    }

    private func add(_ step: ChatStep) -> Int {
        steps.append(step)
        changed(steps)
        return steps.count - 1
    }

    private func update(_ index: Int, _ change: (inout ChatStep) -> Void) {
        change(&steps[index])
        changed(steps)
    }
}
