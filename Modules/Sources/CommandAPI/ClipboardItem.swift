import Foundation

public enum ClipboardContent: Sendable, Equatable {
    case text(String)
    /// The dimensions are in pixels.
    case image(png: Data, width: Int, height: Int)
}

public struct ClipboardEntry: Identifiable, Sendable, Equatable {
    public let id: Int64
    public let title: String
    public let isImage: Bool
    public let isSingleLine: Bool
    /// The bundle identifier of the app the content was copied from.
    public let source: String?
    /// When the content was last copied or used.
    public let date: Date

    public init(id: Int64, title: String, isImage: Bool, source: String?, date: Date) {
        self.id = id
        let lines = title.components(separatedBy: .newlines)
        self.isSingleLine = lines.count == 1
        self.title = lines.joined(separator: " ")
        self.isImage = isImage
        self.source = source
        self.date = date
    }
}

public enum ClipboardPeriod: CaseIterable, Sendable {
    case fiveMinutes, fifteenMinutes, thirtyMinutes, hour, day, all

    public var title: String {
        switch self {
        case .fiveMinutes: "Last 5 Minutes"
        case .fifteenMinutes: "Last 15 Minutes"
        case .thirtyMinutes: "Last 30 Minutes"
        case .hour: "Last Hour"
        case .day: "Last 24 Hours"
        case .all: "All Entries"
        }
    }

    /// `nil` means the period has no start.
    public func start(from now: Date) -> Date? {
        switch self {
        case .fiveMinutes: now.addingTimeInterval(-5 * 60)
        case .fifteenMinutes: now.addingTimeInterval(-15 * 60)
        case .thirtyMinutes: now.addingTimeInterval(-30 * 60)
        case .hour: now.addingTimeInterval(-3_600)
        case .day: now.addingTimeInterval(-86_400)
        case .all: nil
        }
    }
}
