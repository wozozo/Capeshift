import CommandAPI
import Foundation

public actor Runtime {
    public nonisolated let catalog: [Descriptor]
    public nonisolated let issues: [String]
    private let actions: [String: Action]
    private let authorize: @Sendable () async -> Bool
    private var running: [UUID: Task<Value, Error>] = [:]

    public init(
        _ steps: [Action], workflows: [(Descriptor, [String])],
        authorize: @escaping @Sendable () async -> Bool
    ) {
        var table = [String: Action]()
        var errors = [String]()
        let ids = steps.map(\.info.id) + workflows.map { $0.0.id }
        let duplicates = Set(Dictionary(grouping: ids, by: { $0 }).filter { $1.count > 1 }.keys)
        errors.append(contentsOf: duplicates.sorted())
        for step in steps where !duplicates.contains(step.info.id) { table[step.info.id] = step }
        let primitives = table
        for (info, ids) in workflows where !duplicates.contains(info.id) {
            let chain = ids.compactMap { primitives[$0] }
            guard !chain.isEmpty, chain.count == ids.count,
                chain.first?.info.input == info.input, chain.last?.info.output == info.output,
                zip(chain, chain.dropFirst()).allSatisfy({ $0.info.output == $1.info.input }),
                info.needsScreen || !chain.contains(where: { $0.info.needsScreen })
            else {
                errors.append(info.id)
                continue
            }
            table[info.id] = Action(info) { input, context in
                var value = input
                for action in chain {
                    try Task.checkCancellation()
                    value = try await action.run(value, context)
                    guard value.kind == action.info.output else { throw Failure.invalid }
                }
                return value
            }
        }
        actions = table
        catalog = (workflows.map { $0.0 } + steps.map(\.info)).filter { $0.visible && table[$0.id] != nil }
        issues = errors
        self.authorize = authorize
    }

    public func execute(
        _ command: String, value: Value = .none, context: Invocation,
        id: UUID = UUID()
    ) async throws -> Value {
        guard let action = actions[command], action.info.input == value.kind else { throw Failure.invalid }
        var invocation = context
        invocation.executionID = id
        let task = Task {
            try Task.checkCancellation()
            if action.info.needsScreen {
                guard await authorize() else { throw Failure.permission }
            }
            try Task.checkCancellation()
            let result = try await action.run(value, invocation)
            guard result.kind == action.info.output else { throw Failure.invalid }
            return result
        }
        running[id] = task
        defer { running[id] = nil }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    public func cancel(_ id: UUID) { running[id]?.cancel() }
}
