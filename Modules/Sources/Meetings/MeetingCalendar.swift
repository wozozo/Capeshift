import AppKit
import CommandAPI
import EventKit

public struct MeetingPreferences: Codable, Equatable, Sendable {
    static let leads: [Int?] = [nil, 5, 10, 15, 30, 60]

    public var enabled = false
    /// How many minutes before the start an event appears in the menu bar. `nil` always shows the next event.
    public var lead: Int?
    /// Calendars the user turned off. New calendars are included.
    public var excluded = Set<String>()

    public init() {}
}

@MainActor public final class MeetingCalendar: ObservableObject {
    @Published public private(set) var preferences: MeetingPreferences
    @Published private(set) var calendars = [CalendarInfo]()
    /// Whether events are on but macOS doesn’t allow reading them.
    @Published private(set) var blocked = false
    public var applyShadow: (NSPanel, CGFloat) -> Void {
        get { panel.applyShadow }
        set { panel.applyShadow = newValue }
    }
    public var notice: (String) -> Void = { _ in }
    public var openSettings: () -> Void = {}
    /// Called with `true` before macOS asks the user something, and with `false` after the answer.
    public var asking: (Bool) -> Void = { _ in }

    private let save: (MeetingPreferences) throws -> Void
    private let reader = EventReader()
    private let menu = MeetingMenu()
    private let panel = MeetingPanel()
    private var agenda = Agenda()
    private var timer: Timer?
    private var observers = [(NotificationCenter, NSObjectProtocol)]()
    private var latestRead = 0

    public init(_ preferences: MeetingPreferences, save: @escaping (MeetingPreferences) throws -> Void) {
        self.preferences = preferences
        self.save = save
        menu.join = { [weak self] in self?.join($0) }
        menu.dismiss = { [weak self] in self?.dismiss($0) }
        menu.openSettings = { [weak self] in self?.openSettings() }
        panel.join = menu.join
        panel.dismiss = menu.dismiss
    }

    public func start() {
        guard preferences.enabled else { return }
        activate()
        // macOS forgets the user’s choice when permissions are reset.
        guard EventReader.undecided else { return }
        Task {
            _ = try? await reader.requestAccess()
            if preferences.enabled { refresh() }
        }
    }

    /// Asks for calendar access when events are turned on, and saves only if the user allows it.
    func update(_ next: MeetingPreferences) async throws {
        var next = next
        if next.enabled && !preferences.enabled {
            asking(true)
            defer { asking(false) }
            guard try await reader.requestAccess() else {
                throw Failure.message("Allow full access to Calendars in System Settings.")
            }
            // Other settings may have changed while macOS was asking.
            next = preferences
            next.enabled = true
        }
        try save(next)
        preferences = next
        if next.enabled { activate() } else { deactivate() }
    }

    func join(_ meeting: Meeting) {
        guard let link = meeting.link else { return }
        let workspace = NSWorkspace.shared
        let app = link.appURL.flatMap { workspace.urlForApplication(toOpen: $0) == nil ? nil : $0 }
        guard app.map(workspace.open) == true || workspace.open(link.url) else {
            notice("Couldn’t open the meeting link.")
            return
        }
        agenda.join(meeting.id)
        render()
    }

    func dismiss(_ meeting: Meeting) {
        agenda.dismiss(meeting.id)
        render()
    }

    private func activate() {
        if observers.isEmpty {
            observe(.default, .EKEventStoreChanged)
            observe(.default, .NSSystemClockDidChange)
            observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didWakeNotification)
        }
        refresh()
    }

    private func deactivate() {
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
        timer?.invalidate()
        timer = nil
        latestRead += 1
        blocked = false
        agenda.replace([], at: .now)
        render()
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name) {
        let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.preferences.enabled else { return }
                self.refresh()
            }
        }
        observers.append((center, observer))
    }

    /// Shows what is due from the known events first, since reading them again can take a while.
    private func refresh() {
        scheduleRefresh()
        let wasBlocked = blocked
        blocked = !EventReader.allowed
        if !blocked { agenda.advance(to: .now) }
        render()
        guard !blocked else { return }
        latestRead += 1
        let read = latestRead
        let excluded = preferences.excluded
        Task {
            if wasBlocked { await reader.reset() }
            let now = Date.now
            let calendars = await reader.calendars()
            let meetings = await reader.meetings(
                from: now.addingTimeInterval(-Meeting.grace), to: now.addingTimeInterval(Agenda.horizon),
                excluding: excluded)
            // Settings or events may have changed in the meantime.
            guard read == latestRead else { return }
            if self.calendars != calendars { self.calendars = calendars }
            agenda.replace(meetings, at: .now)
            render()
        }
    }

    /// Events start on the minute, and so does the countdown in the menu bar.
    private func scheduleRefresh() {
        timer?.invalidate()
        let minute = (Date.now.timeIntervalSinceReferenceDate / 60).rounded(.down) + 1
        let timer = Timer(fire: Date(timeIntervalSinceReferenceDate: minute * 60), interval: 0, repeats: false) {
            [weak self] _ in
            Task { @MainActor in
                guard let self, self.preferences.enabled else { return }
                self.refresh()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func render() {
        let now = Date.now
        let active = preferences.enabled && !blocked
        menu.show(active ? agenda.next(at: now, lead: preferences.lead) : nil, at: now)
        panel.show(active ? agenda.alerts : [])
    }
}
