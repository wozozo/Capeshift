import CommandAPI
import CommandRuntime
import XCTest

@testable import Clipboard

final class RuntimeTests: XCTestCase {
    private let context = Invocation(display: 1, frontPID: nil)

    func testWorkflowValidationAndCancellation() async throws {
        let board = Board()
        let screen = Action(Descriptor("screen", "", "", output: .image, needsScreen: true)) { _, _ in
            .image(Fixture())
        }
        let read = Action(Descriptor("read", "", "", input: .image, output: .text)) { _, _ in .text("結果") }
        let started = expectation(description: "recognition started")
        let id = UUID()
        let stop = Action(Descriptor("stop", "", "", input: .image, output: .text)) { _, context in
            XCTAssertEqual(context.executionID, id)
            started.fulfill()
            try? await Task.sleep(for: .seconds(3))
            return .text("late")
        }
        let write = Action(Descriptor("write", "", "", input: .text)) { value, _ in
            if case .text(let text) = value { await board.append(text) }
            return .none
        }
        let flows = [
            ("copy", ["screen", "read", "write"]), ("cancel", ["screen", "stop", "write"]),
            ("broken", ["screen", "write"]),
        ].map { (Descriptor($0.0, "", "", needsScreen: true), $0.1) }
        for granted in [true, false] {
            let runtime = Runtime([screen, read, stop, write], workflows: flows, authorize: { granted })
            XCTAssertEqual(runtime.issues, ["broken"])
            do {
                _ = try await runtime.execute("copy", context: context)
                XCTAssertTrue(granted)
                let task = Task { try await runtime.execute("cancel", context: context, id: id) }
                await fulfillment(of: [started], timeout: 2)
                await runtime.cancel(id)
                _ = try await task.value
                XCTFail("Expected cancellation")
            } catch Failure.permission { XCTAssertFalse(granted) } catch is CancellationError {
                XCTAssertTrue(granted)
            }
        }
        let values = await board.values
        XCTAssertEqual(values, ["結果"])
    }
}

private final class Fixture: ImageReference {}

private actor Board {
    var values = [String]()
    func append(_ text: String) { values.append(text) }
}
