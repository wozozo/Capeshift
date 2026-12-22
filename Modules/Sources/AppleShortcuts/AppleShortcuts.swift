import CommandAPI
import Foundation

/// A shortcut from the Shortcuts app.
struct AppleShortcut: Equatable, Sendable {
    let id: UUID
    let name: String

    /// Reads lines such as “Resize Image (8AB3CAC1-…)”.
    static func parse(_ output: String) -> [AppleShortcut] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            // The name can contain parentheses too.
            guard line.last == ")", let start = line.range(of: " (", options: .backwards),
                let id = UUID(uuidString: String(line[start.upperBound...].dropLast()))
            else { return nil }
            return AppleShortcut(id: id, name: String(line[..<start.lowerBound]))
        }
    }

    var candidate: Candidate {
        let info = Descriptor(
            runAppleShortcut.info.id, name, "square.stack.3d.up", input: .text, visible: false, allowsShortcut: true,
            group: "Shortcuts")
        return Candidate(info, value: .text(id.uuidString), id: "shortcut:\(id)")
    }
}

public let runAppleShortcut = Action(
    Descriptor("shortcut.run", "Run Shortcut", "square.stack.3d.up", input: .text, visible: false)
) { value, _ in
    guard case .text(let id) = value, UUID(uuidString: id) != nil else { throw Failure.invalid }
    _ = try await execute(["run", id], reading: .errors)
    return .none
}

/// The shortcuts of the user, as last read.
@MainActor public final class AppleShortcutLibrary {
    private var shortcuts = [AppleShortcut]()
    private var refreshing = false
    private let list: @Sendable () async throws -> String
    public var candidates: [Candidate] { shortcuts.map(\.candidate) }
    /// Called only when the shortcuts differ from the previous ones.
    public var changed: () -> Void = {}

    public convenience init() {
        self.init { try await execute(["list", "--show-identifiers"], reading: .output) }
    }

    init(list: @escaping @Sendable () async throws -> String) { self.list = list }

    /// Does nothing while another refresh is running. Keeps the previous shortcuts if they can’t be read.
    public func refresh() async {
        guard !refreshing else { return }
        refreshing = true
        defer { refreshing = false }
        guard let output = try? await list() else { return }
        let next = AppleShortcut.parse(output)
        guard next != shortcuts else { return }
        shortcuts = next
        changed()
    }
}

func shortcutError(_ output: String) -> Failure {
    let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
    let prefix = "Error: "
    let reason = text.hasPrefix(prefix) ? String(text.dropFirst(prefix.count)) : text
    return .message(reason.isEmpty ? "Couldn’t run the shortcut." : reason)
}

private enum Stream { case output, errors }

/// Runs the command line tool of the Shortcuts app and returns what it wrote to the stream.
private func execute(_ arguments: [String], reading stream: Stream) async throws -> String {
    try await withCheckedThrowingContinuation { done in
        // A shortcut can run for minutes, which would hold up other tasks on their shared threads.
        DispatchQueue.global(qos: .userInitiated).async {
            done.resume(with: Result {
                let process = Process()
                let pipe = Pipe()
                process.executableURL = URL(filePath: "/usr/bin/shortcuts")
                process.arguments = arguments
                process.standardInput = FileHandle.nullDevice
                process.standardOutput = stream == .output ? pipe : FileHandle.nullDevice
                process.standardError = stream == .errors ? pipe : FileHandle.nullDevice
                try process.run()
                // Read before waiting, because a full pipe would block the tool.
                let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                guard process.terminationStatus == 0 else { throw shortcutError(stream == .errors ? text : "") }
                return text
            })
        }
    }
}
