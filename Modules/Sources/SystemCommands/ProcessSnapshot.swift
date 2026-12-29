import AppKit
import CommandAPI

/// One row per owner and port. A process list row has no port.
public struct ProcessSnapshot: Sendable, Identifiable {
    public let pid: pid_t
    public let path: String
    public let cpu: Double
    public let memory: Int64
    public let port: Int?
    public private(set) var directory: String?
    public private(set) var listeners: [Int: [String]]
    private let started: UInt64?
    private let app: NSRunningApplication?
    public let restriction: String?

    public var id: String { "\(pid)/\(started ?? 0)/\(port ?? 0)" }
    public var name: String { app?.localizedName ?? (path as NSString).lastPathComponent }
    public var isApp: Bool { app != nil }

    private struct Identity: Equatable {
        let started: UInt64
        let path: String

        init?(_ pid: pid_t) {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout.size(ofValue: info))
            guard pid > 1, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
                info.pbi_uid == getuid(), info.pbi_ruid == getuid(), info.pbi_start_tvsec > 0
            else { return nil }
            var bytes = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            guard proc_pidpath(pid, &bytes, UInt32(bytes.count)) > 0 else { return nil }
            path = String(cString: bytes)
            started = info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
        }
    }

    private struct Sample {
        let pid: pid_t
        let path: String
        let cpu: Double
        let memory: Int64
        let identity: Identity?

        init?(_ line: Substring) {
            let fields = line.split(maxSplits: 4, whereSeparator: { $0.isWhitespace })
            guard fields.count == 5, let pid = pid_t(fields[0]), pid > 0, let cpu = Double(fields[2]),
                let rss = Int64(fields[3]) else { return nil }
            self.pid = pid
            self.cpu = cpu
            memory = rss * 1024
            identity = uid_t(fields[1]) == getuid() ? Identity(pid) : nil
            // ps may report just "node", or an argv[0] chosen by the process.
            path = identity?.path ?? String(fields[4])
        }
    }

    private init(_ sample: Sample, port: Int?, sockets: [Int: [String]], directory: String?) {
        pid = sample.pid
        path = sample.path
        cpu = sample.cpu
        memory = sample.memory
        self.port = port
        listeners = sockets
        self.directory = directory
        started = sample.identity?.started
        let running = NSRunningApplication(processIdentifier: sample.pid)
        app = running?.activationPolicy == .regular ? running : nil
        if pid <= 1 || pid == getpid() || running?.bundleIdentifier == "com.apple.finder"
            || ["loginwindow", "WindowServer", "launchd", "Finder"].contains((path as NSString).lastPathComponent) {
            restriction = "Protected process"
        } else if sample.identity == nil {
            restriction = "Can’t verify ownership or executable"
        } else {
            restriction = nil
        }
    }

    public static func load(ports: Bool, port: Int?) async throws -> [Self] {
        let sockets = ports ? try await OpenFiles.listeners(port: port) : [:]
        if ports && sockets.isEmpty { return [] }
        let selection = ports ? ["-p", sockets.keys.map(String.init).joined(separator: ",")] : ["-A"]
        let output = try await processOutput("/bin/ps", selection + ["-ww", "-o", "pid=,uid=,pcpu=,rss=,comm="])
        let samples = output.text.split(separator: "\n").compactMap(Sample.init).filter { $0.pid != output.pid }
        guard !samples.isEmpty, Set(samples.map(\.pid)).count == samples.count else { throw Self.changed }
        let directories = ports ? try await OpenFiles.directories(samples.filter { $0.identity != nil }.map(\.pid)) : [:]
        var rows = [Self]()
        for sample in samples {
            if ports {
                guard let bindings = sockets[sample.pid] else { continue }
                for number in bindings.keys {
                    rows.append(Self(sample, port: number, sockets: bindings, directory: directories[sample.pid]))
                }
            } else {
                rows.append(Self(sample, port: nil, sockets: [:], directory: nil))
            }
        }
        if ports && rows.isEmpty { throw changed }
        return rows
    }

    private static var changed: Failure { .message("Process or ports changed. Reload and review the owner.") }

    private func checkIdentity() throws {
        if let restriction { throw Failure.message(restriction) }
        if Darwin.kill(pid, 0) == -1, errno == ESRCH { throw Failure.message("PID \(pid) already exited.") }
        guard let current = Identity(pid), current.started == started, current.path == path else {
            throw Self.changed
        }
        let running = NSRunningApplication(processIdentifier: pid)
        guard (running?.activationPolicy == .regular ? running : nil) == app, app?.isTerminated != true else {
            throw Self.changed
        }
    }

    /// Capture all affected ports even when the first lookup was restricted to a single port.
    public func reviewed() async throws -> Self {
        try checkIdentity()
        let sockets = try await OpenFiles.listeners(pid: pid)[pid] ?? [:]
        let cwd = try await OpenFiles.directories([pid])[pid]
        if let port {
            guard sockets[port] == listeners[port], sockets[port] != nil, directory == cwd else { throw Self.changed }
        }
        try checkIdentity()
        var copy = self
        copy.listeners = sockets
        copy.directory = cwd
        return copy
    }

    public func inspect(connections: Bool) async throws -> [String] {
        try checkIdentity()
        let files = try await OpenFiles.details(pid)
        try checkIdentity()
        return files.values(connections: connections)
    }

    public func stop(force: Bool) async throws -> (message: String, close: Bool) {
        let current = try await reviewed()
        guard current.listeners == listeners, current.directory == directory else { throw Self.changed }
        try Task.checkCancellation()
        try checkIdentity()
        if let app {
            guard force ? app.forceTerminate() : app.terminate() else { throw Failure.message("Quit request refused.") }
        } else if Darwin.kill(pid, force ? SIGKILL : SIGTERM) != 0 {
            throw Failure.message(errno == EPERM ? "Permission denied." : "Couldn’t stop PID \(pid).")
        }
        for _ in 0..<20 {
            if exited { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let gone = exited
        let status = gone ? "PID \(pid) exited." : "PID \(pid) may still be running."
        guard let port else { return (status, gone) }
        guard let owners = try? await OpenFiles.listeners(port: port) else {
            return ("\(status) Couldn’t verify TCP \(port).", false)
        }
        if owners.isEmpty { return ("\(status) No visible listener on \(port). Retry your command.", gone) }
        let pids = owners.keys.sorted().map(String.init).joined(separator: ", ")
        return ("\(status) TCP \(port) still in use by PID \(pids).", false)
    }

    private var exited: Bool {
        if let current = Identity(pid) { return current.started != started }
        if Darwin.kill(pid, 0) == -1 && errno == ESRCH { return true }
        // A zombie still owns its PID until its parent collects the exit status.
        var info = kinfo_proc()
        var size = MemoryLayout.size(ofValue: info)
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        return sysctl(&mib, 4, &info, &size, nil, 0) == 0 && size > 0 && info.kp_proc.p_stat == SZOMB
    }
}
