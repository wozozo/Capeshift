import CommandAPI
import Foundation

struct OpenFiles {
    struct Entry {
        let pid: pid_t
        let descriptor: String
        var type = ""
        var name = ""
        var state = ""
    }

    let entries: [Entry]

    /// -F0 puts a newline between records, but a filename itself can contain newlines.
    init(_ text: String) throws {
        var pid: pid_t?
        var files = [Entry]()
        for field in text.split(separator: "\0") {
            let token = field.drop(while: { $0 == "\n" })
            guard let tag = token.first else { continue }
            let value = String(token.dropFirst())
            switch tag {
            case "p": pid = pid_t(value)
            case "f":
                guard let pid, pid > 0 else { throw Failure.invalid }
                files.append(Entry(pid: pid, descriptor: value))
            case "n", "t", "T":
                guard !files.isEmpty, files.last?.pid == pid else { throw Failure.invalid }
                let index = files.count - 1
                if tag == "n" { files[index].name = value }
                if tag == "t" { files[index].type = value }
                if tag == "T", value.hasPrefix("ST=") { files[index].state = String(value.dropFirst(3)) }
            default: throw Failure.invalid
            }
        }
        entries = files
    }

    func bindings() throws -> [pid_t: [Int: [String]]] {
        var result = [pid_t: [Int: [String]]]()
        for entry in entries {
            guard entry.state == "LISTEN", let suffix = entry.name.split(separator: ":").last,
                let port = Int(suffix), (1...65535).contains(port) else { throw Failure.invalid }
            let address = "\(entry.name) (\(entry.type))"
            if result[entry.pid]?[port]?.contains(address) != true {
                result[entry.pid, default: [:]][port, default: []].append(address)
                result[entry.pid]?[port]?.sort()
            }
        }
        return result
    }

    func values(connections: Bool) -> [String] {
        Set(entries.compactMap { entry -> String? in
            guard !entry.name.isEmpty else { return nil }
            if connections { return entry.state == "ESTABLISHED" ? entry.name : nil }
            return entry.type == "REG" && Int(entry.descriptor) != nil ? entry.name : nil
        }).sorted()
    }

    static func listeners(pid: pid_t? = nil, port: Int? = nil) async throws -> [pid_t: [Int: [String]]] {
        let owner = pid.map { ["-a", "-p", String($0)] } ?? []
        let socket = port.map { "-iTCP:\($0)" } ?? "-iTCP"
        return try await read(owner + [socket, "-sTCP:LISTEN"]).bindings()
    }

    static func directories(_ pids: [pid_t]) async throws -> [pid_t: String] {
        guard !pids.isEmpty else { return [:] }
        // One PID can disappear during a batch. Keep the remaining working directories.
        let files = try await read(
            ["-a", "-p", pids.map(String.init).joined(separator: ","), "-d", "cwd"], allowPartial: pids.count > 1)
        var paths = [pid_t: String]()
        for entry in files.entries where entry.descriptor == "cwd" && entry.name.hasPrefix("/") {
            paths[entry.pid] = entry.name
        }
        return paths
    }

    static func details(_ pid: pid_t) async throws -> Self {
        try await read(["-p", String(pid)])
    }

    private static func read(_ selection: [String], allowPartial: Bool = false) async throws -> Self {
        let output = try await processOutput(
            "/usr/sbin/lsof", ["-nP", "-w"] + selection + ["-F0pftnT"], allowPartial: allowPartial)
        return try Self(output.text)
    }
}

/// Drain on a worker queue. An empty lsof selection exits 1 without diagnostics.
func processOutput(
    _ path: String, _ arguments: [String], allowPartial: Bool = false
) async throws -> (pid: pid_t, text: String) {
    try Task.checkCancellation()
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.environment = ["LC_ALL": "en_US.UTF-8"]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try process.run()
                    let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
                    DispatchQueue.global().asyncAfter(deadline: .now() + 4, execute: timeout)
                    defer { timeout.cancel() }
                    var data = Data()
                    while let chunk = try pipe.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
                        guard data.count + chunk.count <= 8 * 1024 * 1024 else {
                            throw Failure.message("Too many open files to display.")
                        }
                        data.append(chunk)
                    }
                    process.waitUntilExit()
                    guard process.terminationStatus == 0 ||
                        (path == "/usr/sbin/lsof" && process.terminationStatus == 1 && (data.isEmpty || allowPartial))
                    else { throw Failure.message("Couldn’t read process information. Try reloading.") }
                    continuation.resume(returning: (process.processIdentifier, String(decoding: data, as: UTF8.self)))
                } catch {
                    if process.isRunning { process.terminate() }
                    continuation.resume(throwing: error)
                }
            }
        }
    } onCancel: {
        if process.isRunning { process.terminate() }
    }
}
