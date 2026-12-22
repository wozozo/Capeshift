import Foundation

public struct SavedRates: Codable, Sendable {
    let rates: Rates
    let fetched: Date
}

/// Keeps the latest rates. The request is always the same and says nothing about what the user typed.
@MainActor public final class ExchangeRates {
    private static let lifetime: TimeInterval = 6 * 3600
    private static let retryDelay: TimeInterval = 60

    /// Called after a request ends.
    public var changed: () -> Void = {}
    private var saved: SavedRates?
    private var failed: Date?
    private var task: Task<Void, Never>?
    private let save: (SavedRates) throws -> Void
    private let fetch: @Sendable () async throws -> Data

    public init(
        _ saved: SavedRates?, save: @escaping (SavedRates) throws -> Void,
        fetch: @escaping @Sendable () async throws -> Data = { try await ExchangeRates.download() }
    ) {
        self.saved = saved
        self.save = save
        self.fetch = fetch
    }

    public var rates: Rates? { saved?.rates }

    /// What to show while there are no rates.
    public var status: String {
        task == nil && failed != nil ? "Exchange rates are unavailable" : "Getting exchange rates…"
    }

    /// Requests new rates if the current ones are old, and returns the request it started.
    @discardableResult public func refresh(now: Date = .now) -> Task<Void, Never>? {
        func recent(_ date: Date?, _ limit: TimeInterval) -> Bool {
            date.map { (0..<limit).contains(now.timeIntervalSince($0)) } ?? false
        }
        guard task == nil, !recent(saved?.fetched, Self.lifetime), !recent(failed, Self.retryDelay) else { return nil }
        let request = Task {
            if let data = try? await fetch(), let rates = Rates(xml: data) {
                let latest = SavedRates(rates: rates, fetched: now)
                saved = latest
                failed = nil
                // If saving fails, the rates still last until Capeshift quits.
                try? save(latest)
            } else {
                failed = now
            }
            task = nil
            changed()
        }
        task = request
        return request
    }

    public nonisolated static func download() async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 10
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let address = URL(string: "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml")!
        let (data, response) = try await session.data(from: address)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return data
    }
}
