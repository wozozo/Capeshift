import SwiftUI

/// Shows one panel at a time and closes it when it loses the keyboard.
@MainActor public final class PanelHost: NSObject, NSWindowDelegate {
    private struct Open {
        let owner: AnyObject
        let window: KeyPanel
        let question: Bool
        let shortcut: (NSEvent) -> Bool
        let closed: () -> Void
    }

    private var current: Open?

    /// Closes the open panel first. `shortcut` returns whether the panel used a global shortcut.
    /// `closed` is called once.
    func open(
        _ owner: AnyObject, _ window: KeyPanel, content: some View, question: Bool = false,
        shortcut: @escaping (NSEvent) -> Bool = { _ in false }, closed: @escaping () -> Void = {}
    ) {
        close()
        window.delegate = self
        current = Open(owner: owner, window: window, question: question, shortcut: shortcut, closed: closed)
        window.present(content)
    }

    func isOpen(_ owner: AnyObject) -> Bool { current?.owner === owner }

    func close(_ owner: AnyObject) {
        if isOpen(owner) { close() }
    }

    /// Makes room for a command. A question stays, and so does the panel of `owner`, which the command itself closes.
    public func close(unless owner: AnyObject?) {
        guard let current, !current.question, current.owner !== owner else { return }
        close()
    }

    /// Gives a global shortcut to the open panel first. It never reaches the panel as a key event, so it arrives here
    /// as a Carbon key and modifiers.
    public func handle(key: UInt32, modifiers: UInt32) -> Bool {
        guard let current, let event = KeyPanel.event(key: key, modifiers: modifiers) else { return false }
        return current.shortcut(event)
    }

    public func windowDidResignKey(_ notification: Notification) {
        if notification.object as? NSWindow === current?.window { close() }
    }

    private func close() {
        guard let old = current else { return }
        // First, because the owner may close or open a panel in `closed`.
        current = nil
        old.closed()
        old.window.delegate = nil
        old.window.restoreInputSource()
        old.window.orderOut(nil)
        old.window.contentView = nil
    }
}
