import EventKit

struct CalendarInfo: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let account: String
}

/// Reads the calendars of this Mac. EventKit queries block, so they stay off the main thread.
actor EventReader {
    private let store = EKEventStore()

    static var allowed: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }
    static var undecided: Bool { EKEventStore.authorizationStatus(for: .event) == .notDetermined }

    func requestAccess() async throws -> Bool {
        let granted = try await store.requestFullAccessToEvents()
        if granted { reset() }
        return granted
    }

    /// A store created before the user allowed access can keep returning nothing.
    func reset() { store.reset() }

    func calendars() -> [CalendarInfo] {
        store.calendars(for: .event)
            .map { CalendarInfo(id: $0.calendarIdentifier, title: $0.title, account: $0.source?.title ?? "Other") }
            .sorted { ($0.account, $0.title, $0.id) < ($1.account, $1.title, $1.id) }
    }

    func meetings(from: Date, to: Date, excluding: Set<String>) -> [Meeting] {
        let events = store.events(matching: store.predicateForEvents(withStart: from, end: to, calendars: nil))
        // A shared calendar can hold a copy that doesn’t show the user’s answer, so check every calendar.
        let declined = Set(events.filter(Self.declined).compactMap(Self.id))
        return events.compactMap { event in
            guard !excluding.contains(event.calendar?.calendarIdentifier ?? ""), !event.isAllDay,
                  event.status != .canceled, let id = Self.id(event), !declined.contains(id),
                  let start = event.startDate, let end = event.endDate else { return nil }
            return Meeting(
                id: id, title: event.title ?? "", start: start, end: end,
                link: MeetingLink.first(in: [event.url?.absoluteString, event.location, event.notes]))
        }
    }

    private static func declined(_ event: EKEvent) -> Bool {
        event.attendees?.contains { $0.isCurrentUser && $0.participantStatus == .declined } == true
    }

    private static func id(_ event: EKEvent) -> String? {
        guard let start = event.startDate else { return nil }
        let item = event.calendarItemExternalIdentifier ?? event.calendarItemIdentifier
        return "\(item) \(start.timeIntervalSinceReferenceDate)"
    }
}
