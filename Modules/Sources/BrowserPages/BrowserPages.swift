import CommandAPI
import Foundation
import Network

public struct PagePreferences: Codable, Equatable, Sendable {
    public var enabled = false
    public init() {}
}

/// Reads the page open in the browser through the Raycast Companion extension, which connects to this Mac by itself.
@MainActor public final class BrowserPages: ObservableObject {
    enum Status: Equatable { case off, waiting, connected, failed(String) }

    /// One for each browser, and for each of its profiles.
    private struct Client {
        let connection: NWConnection
        let browser: Browser
        /// Higher for the one used later, or nil if the user hasn’t switched to it since it connected.
        var used: Int?
    }

    private struct Read {
        let client: NWConnection
        let continuation: CheckedContinuation<String, Error>
    }

    /// Names the browser in the response to an accepted connection. A refused one becomes ready all the same, without it.
    private static let accepted = "X-Capeshift-Accepted"

    @Published public private(set) var preferences: PagePreferences
    @Published private(set) var status = Status.off
    /// The port in use, once connections are accepted.
    private(set) var port: UInt16?
    private let requestedPort: UInt16
    private let limit: Duration
    private let issue: String?
    private let save: (PagePreferences) throws -> Void
    private var listener: NWListener?
    private var clients = [Client]()
    private var uses = 0
    private var lastBrowser: Browser?
    /// Connections that haven’t finished the handshake.
    private var pending = [NWConnection]()
    private var reads = [String: Read]()

    /// Pass nil and the reason if the settings can’t be read, so they are never overwritten.
    /// The extension tries the port 7266 besides the one of Raycast, so both apps can run.
    public init(
        _ preferences: PagePreferences?, issue: String? = nil, port: UInt16 = 7266, limit: Duration = .seconds(12),
        save: @escaping (PagePreferences) throws -> Void
    ) {
        self.preferences = preferences ?? PagePreferences()
        self.issue = preferences == nil ? issue ?? "Couldn’t read the settings." : nil
        self.requestedPort = port
        self.limit = limit
        self.save = save
        if self.preferences.enabled { listen() }
    }

    public func update(_ preferences: PagePreferences) throws {
        if let issue { throw Failure.message(issue) }
        try save(preferences)
        self.preferences = preferences
        if !preferences.enabled { stop() } else if listener == nil { listen() }
    }

    /// Listens again after a failure.
    func retry() {
        guard preferences.enabled, listener == nil else { return }
        listen()
    }

    /// The text of the active tab as Markdown. If `app`, the bundle identifier of the app in front, is a known browser,
    /// only that one is read. Otherwise, the browser used last is.
    public func readPage(in app: String?) async throws -> String {
        if case .failed(let message) = status { throw Failure.message(message) }
        let browser = app.flatMap(Browser.init(app:)) ?? lastBrowser
        let candidates = clients.filter { browser == nil || $0.browser == browser }
        guard !candidates.isEmpty else {
            throw Failure.message(
                browser.map { "Raycast Companion isn’t connected in \($0.rawValue). Install it, or switch tabs there once." }
                    ?? "Raycast Companion isn’t connected. Install it, or switch tabs in your browser once.")
        }
        let last = candidates.filter { $0.used != nil }.max { ($0.used ?? 0) < ($1.used ?? 0) }
        guard let client = (last ?? (candidates.count == 1 ? candidates[0] : nil))?.connection else {
            throw Failure.message("Switch tabs once in the browser you want to read.")
        }
        let id = UUID().uuidString
        let request = try CompanionMessage.readPage(id: id)
        let timeout = Task { [limit] in
            try await Task.sleep(for: limit)
            finish(id, .failure(.message("The browser took too long to read the page.")))
        }
        defer { timeout.cancel() }
        return try await withCheckedThrowingContinuation { continuation in
            reads[id] = Read(client: client, continuation: continuation)
            send(request, to: client)
        }
    }

    private func finish(_ id: String, _ result: Result<String, Failure>) {
        reads.removeValue(forKey: id)?.continuation.resume(with: result.mapError { $0 })
    }

    private func listen() {
        let options = NWProtocolWebSocket.Options()
        options.autoReplyPing = true
        options.maximumMessageSize = 16 * 1_024 * 1_024
        options.setClientRequestHandler(.main) { [mark = Self.accepted] _, headers in
            let origin = headers.first { $0.name.lowercased() == "origin" }?.value
            guard let browser = origin.flatMap(Browser.init(origin:)) else {
                return NWProtocolWebSocket.Response(status: .reject, subprotocol: nil)
            }
            return NWProtocolWebSocket.Response(
                status: .accept, subprotocol: nil, additionalHeaders: [(name: mark, value: browser.rawValue)])
        }
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        // Other devices on the network can’t connect.
        parameters.requiredLocalEndpoint = .hostPort(
            host: "127.0.0.1", port: NWEndpoint.Port(rawValue: requestedPort) ?? .any)
        do {
            let listener = try NWListener(using: parameters)
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                MainActor.assumeIsolated {
                    guard let self, let listener, self.listener === listener else { return }
                    self.changed(state, of: listener)
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated { self?.accept(connection) }
            }
            self.listener = listener
            status = .waiting
            listener.start(queue: .main)
        } catch { fail(error) }
    }

    private func changed(_ state: NWListener.State, of listener: NWListener) {
        switch state {
        case .ready: port = listener.port?.rawValue
        case .waiting(let error), .failed(let error): fail(error)
        default: break
        }
    }

    private func fail(_ error: Error) {
        stop()
        status = .failed(
            error as? NWError == .posix(.EADDRINUSE)
                ? "Another app is using port \(requestedPort)." : error.localizedDescription)
    }

    private func stop() {
        listener?.cancel()
        listener = nil
        port = nil
        for client in pending + clients.map(\.connection) { remove(client) }
        lastBrowser = nil
        status = .off
    }

    private func accept(_ client: NWConnection) {
        pending.append(client)
        Task { [weak self, weak client] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, let client, self.pending.contains(where: { $0 === client }) else { return }
            self.remove(client)
        }
        client.stateUpdateHandler = { [weak self, weak client] state in
            MainActor.assumeIsolated {
                guard let self, let client else { return }
                switch state {
                case .ready:
                    let metadata = client.metadata(definition: NWProtocolWebSocket.definition)
                    let headers = (metadata as? NWProtocolWebSocket.Metadata)?.additionalServerHeaders ?? []
                    guard self.listener != nil,
                        let browser = headers.first(where: { $0.0 == Self.accepted }).flatMap({ Browser(rawValue: $0.1) })
                    else { return self.remove(client) }
                    self.pending.removeAll { $0 === client }
                    self.clients.append(Client(connection: client, browser: browser))
                    self.status = .connected
                    self.receive(from: client)
                case .failed, .cancelled: self.remove(client)
                default: break
                }
            }
        }
        client.start(queue: .main)
    }

    private func remove(_ client: NWConnection) {
        client.stateUpdateHandler = nil
        client.cancel()
        pending.removeAll { $0 === client }
        if let index = clients.firstIndex(where: { $0.connection === client }) {
            let removed = clients.remove(at: index)
            let others = clients.indices.filter { clients[$0].browser == removed.browser }
            // The profile used last may connect again. Until the user switches tabs, no other one may take its place.
            if let used = removed.used, others.allSatisfy({ (clients[$0].used ?? 0) < used }) {
                for index in others { clients[index].used = nil }
            }
        }
        if status == .connected, clients.isEmpty { status = .waiting }
        for (id, read) in reads where read.client === client {
            finish(id, .failure(.message("The browser disconnected.")))
        }
    }

    private func receive(from client: NWConnection) {
        client.receiveMessage { [weak self, weak client] data, context, _, error in
            MainActor.assumeIsolated {
                guard let self, let client, self.clients.contains(where: { $0.connection === client }) else { return }
                let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
                let closed = (metadata as? NWProtocolWebSocket.Metadata)?.opcode == .close
                guard error == nil, !closed, context != nil else { return self.remove(client) }
                if let message = data.flatMap(CompanionMessage.init) { self.handle(message, from: client) }
                self.receive(from: client)
            }
        }
    }

    private func handle(_ message: CompanionMessage, from client: NWConnection) {
        switch message {
        case .request(let id, let method):
            if let answer = try? CompanionMessage.answer(id: id, method: method) { send(answer, to: client) }
        case .focused:
            guard let index = clients.firstIndex(where: { $0.connection === client }) else { return }
            uses += 1
            clients[index].used = uses
            lastBrowser = clients[index].browser
        case .reply(let id, let result):
            // Another profile can’t answer in place of the one that was asked.
            if reads[id]?.client === client { finish(id, result) }
        }
    }

    private func send(_ data: Data, to client: NWConnection) {
        let context = NWConnection.ContentContext(
            identifier: "message", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
        // A broken connection also reports its state, which ends the reads.
        client.send(content: data, contentContext: context, completion: .idempotent)
    }
}
