import AppKit

@MainActor final class MeetingMenu: NSObject {
    var join: (Meeting) -> Void = { _ in }
    var dismiss: (Meeting) -> Void = { _ in }
    var openSettings: () -> Void = {}

    private var status: NSStatusItem?
    private var meeting: Meeting?

    /// Hides the item when there is nothing to show.
    func show(_ meeting: Meeting?, at now: Date) {
        let changed = meeting != self.meeting
        self.meeting = meeting
        guard let meeting else {
            status?.isVisible = false
            return
        }
        let status = status ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.autosaveName = "meetings"
        self.status = status
        status.button?.title = meeting.label(at: now)
        if changed { status.menu = menu(for: meeting) }
        status.isVisible = true
    }

    private func menu(for meeting: Meeting) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "\(meeting.name)  \(meeting.time)", action: nil, keyEquivalent: "")
        menu.addItem(.separator())
        if let link = meeting.link {
            let suffix = link.service == .meet ? "" : " Meeting"
            add("Join \(link.service.rawValue)\(suffix)", "video", #selector(joinMeeting), to: menu)
        }
        add("Open Calendar", "calendar", #selector(openCalendar), to: menu)
        add("Dismiss Event", "xmark", #selector(dismissMeeting), to: menu)
        menu.addItem(.separator())
        add("Calendar Settings…", "slider.horizontal.3", #selector(showSettings), to: menu)
        // The menu acts on the event it was opened for, even if the menu bar moves on to the next one.
        for item in menu.items { item.representedObject = meeting }
        return menu
    }

    private func add(_ title: String, _ symbol: String, _ action: Selector, to menu: NSMenu) {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.target = self
    }

    @objc private func joinMeeting(_ sender: NSMenuItem) {
        if let meeting = sender.representedObject as? Meeting { join(meeting) }
    }

    @objc private func dismissMeeting(_ sender: NSMenuItem) {
        if let meeting = sender.representedObject as? Meeting { dismiss(meeting) }
    }

    @objc private func openCalendar() {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iCal") else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: .init())
    }

    @objc private func showSettings() { openSettings() }
}
