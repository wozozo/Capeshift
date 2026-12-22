import Foundation

struct Meeting: Identifiable, Equatable, Sendable {
    /// Identifies the invitation and its start, so a rescheduled event counts as a new one.
    let id: String
    let title: String
    let start: Date
    let end: Date
    let link: MeetingLink?

    /// How long after the start a meeting is still announced and stays in the menu bar.
    static let grace: TimeInterval = 300

    var name: String {
        let words = title.split(whereSeparator: \.isWhitespace)
        return words.isEmpty ? "Untitled Event" : words.joined(separator: " ")
    }

    var time: String {
        let style = Date.FormatStyle(date: .omitted, time: .shortened)
        return start.formatted(style) + "–" + end.formatted(style)
    }

    func label(at now: Date) -> String {
        let short = name.count > 24 ? name.prefix(24) + "…" : name
        let minutes = Int((start.timeIntervalSince(now) / 60).rounded(.up))
        let wait: String
        switch (minutes / 60, minutes % 60) {
        case _ where minutes <= 0: wait = "now"
        case (0, let rest): wait = "in \(rest) min"
        case (let hours, 0): wait = "in \(hours) h"
        case (let hours, let rest): wait = "in \(hours) h \(rest) min"
        }
        return short + " · " + wait
    }
}

/// Decides which meetings to show at a given time.
struct Agenda {
    static let horizon: TimeInterval = 86_400

    /// Meetings that started and still wait for an answer, in order of their start.
    private(set) var alerts = [Meeting]()
    private var meetings = [Meeting]()
    private var shown = Set<String>()
    private var joined = Set<String>()
    private var dismissed = Set<String>()

    mutating func replace(_ meetings: [Meeting], at now: Date) {
        // The same invitation can be in several calendars.
        self.meetings = Dictionary(meetings.map { ($0.id, $0) }, uniquingKeysWith: { $0.link == nil ? $1 : $0 })
            .values.sorted { ($0.start, $0.name, $0.id) < ($1.start, $1.name, $1.id) }
        advance(to: now)
    }

    mutating func advance(to now: Date) {
        alerts = meetings.filter {
            $0.link != nil && !joined.contains($0.id) && !dismissed.contains($0.id)
                // Some events end when they start.
                && $0.start <= now && now < max($0.end, $0.start.addingTimeInterval(Meeting.grace))
                && (now < $0.start.addingTimeInterval(Meeting.grace) || shown.contains($0.id))
        }
        shown.formUnion(alerts.map(\.id))
    }

    mutating func join(_ id: String) {
        joined.insert(id)
        alerts.removeAll { $0.id == id }
    }

    mutating func dismiss(_ id: String) {
        dismissed.insert(id)
        alerts.removeAll { $0.id == id }
    }

    /// The meeting for the menu bar. `lead` is in minutes; `nil` shows meetings as early as possible.
    func next(at now: Date, lead: Int?) -> Meeting? {
        let latest = now.addingTimeInterval(lead.map { Double($0) * 60 } ?? Self.horizon)
        return meetings.first {
            !dismissed.contains($0.id) && now < $0.start.addingTimeInterval(Meeting.grace) && $0.start <= latest
        }
    }
}
