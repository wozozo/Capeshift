import AppKit
import Carbon
import CommandAPI
import SwiftUI

@MainActor public final class Expander: ObservableObject {
    // Each delivers the held typing last.
    public enum Ending { case replay, moveLeft(Int), retype(String) }

    @Published private(set) var active = false
    @Published fileprivate var error: String?
    public var keywords = Set<String>() { didSet { update() } }
    public var excluded = Set<String>() { didSet { update() } }
    public var onMatch: (String) -> Void = { _ in }
    public var onFailure: (String) -> Void = { _ in }
    private let monitor: KeyMonitor
    private let save: (Bool) throws -> Void
    private var current: (id: UUID, keyword: String)?
    private var observers = [(NotificationCenter, NSObjectProtocol)]()

    public init(monitor: KeyMonitor, save: @escaping (Bool) throws -> Void) {
        self.monitor = monitor
        self.save = save
        monitor.onMatch = { [weak self] id, keyword in
            guard let self else { return }
            self.current = (id, keyword)
            self.onMatch(keyword)
        }
        monitor.onDiscard = { [weak self] in
            self?.onFailure("Snippet expansion was interrupted. Some typing was discarded.")
        }
        monitor.onFailure { [weak self] in
            guard let self, self.active else { return }
            self.activate(false)
            self.report("Snippet expansion paused. Check Accessibility access and turn it on again in Snippets.")
        }
        func observe(_ center: NotificationCenter, _ name: Notification.Name, _ action: @escaping (Expander) -> Void) {
            observers.append(
                (center, center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { if let self { action(self) } }
                }))
        }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.didActivateApplicationNotification) {
            $0.update(focusChanged: true)
        }
        observe(
            DistributedNotificationCenter.default(),
            Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)
        ) { $0.update(forget: true) }
        // A Capeshift window taking the keyboard is a focus change like another app's.
        observe(.default, NSWindow.didBecomeKeyNotification) { $0.update(focusChanged: true) }
        // The key window is settled only after this notification.
        observe(.default, NSWindow.didResignKeyNotification) { expander in
            DispatchQueue.main.async { [weak expander] in expander?.update() }
        }
    }

    deinit {
        for (center, observer) in observers { center.removeObserver(observer) }
    }

    public func restore(_ enabled: Bool) {
        guard enabled else { return }
        if KeyMonitor.isTrusted(prompt: false) { activate(true) } else { report(Self.accessMessage) }
    }

    public var ready: Bool {
        active && KeyMonitor.isTrusted(prompt: false) && !IsSecureEventInputEnabled() && allowedNow
    }

    /// Deletes the typed keyword and pastes. False when the typing is no longer held or expansion isn't
    /// ready now, which keeps the typing held for `end`.
    public func commit(_ keyword: String) async -> Bool {
        guard let current, current.keyword == keyword, ready else { return false }
        return await monitor.commit(current.id, deleting: keyword.count - 1)
    }

    public func end(_ ending: Ending) {
        guard let current else { return }
        self.current = nil
        monitor.end(current.id, ending)
    }

    static func allowed(front: String?, own: String?, hasKeyWindow: Bool, ascii: Bool, excluded: Set<String>) -> Bool {
        guard let front, ascii, !hasKeyWindow, front != own else { return false }
        return !excluded.contains(front)
    }

    func setEnabled(_ on: Bool) {
        do { try change(on) } catch { self.error = error.localizedDescription }
    }

    public func turnOn() throws { try change(true) }

    private func change(_ on: Bool) throws {
        error = nil
        if on && !KeyMonitor.isTrusted(prompt: true) { throw Failure.message(Self.accessMessage) }
        try save(on)
        activate(on)
    }

    private static let accessMessage = "Allow Accessibility access, then turn snippet expansion on again."

    private static var asciiInput: Bool {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
            let value = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsASCIICapable)
        else { return false }
        return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(value).takeUnretainedValue())
    }

    private var allowedNow: Bool {
        Self.allowed(
            front: NSWorkspace.shared.frontmostApplication?.bundleIdentifier, own: Bundle.main.bundleIdentifier,
            hasKeyWindow: NSApp?.keyWindow != nil, ascii: Self.asciiInput, excluded: excluded)
    }

    // A focus change always reaches the monitor, as does a changed input source, which may move the cursor.
    private func update(focusChanged: Bool = false, forget: Bool = false) {
        let next = active && !keywords.isEmpty && allowedNow ? keywords : nil
        guard focusChanged || forget || next != monitor.keywords else { return }
        monitor.expand(next, layout: next == nil ? nil : .current, focusChanged: focusChanged)
    }

    private func activate(_ on: Bool) {
        active = on
        update()
    }

    private func report(_ message: String) {
        error = message
        onFailure(message)
    }
}

// A keyboard layout, read on the main thread and usable on any thread.
struct KeyLayout: Equatable {
    private let data: Data
    private let type: UInt32

    @MainActor static var current: KeyLayout? {
        TISCopyCurrentKeyboardLayoutInputSource().flatMap { KeyLayout($0.takeRetainedValue()) }
    }

    @MainActor init?(_ source: TISInputSource) {
        guard let value = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        data = Unmanaged<CFData>.fromOpaque(value).takeUnretainedValue() as Data
        type = UInt32(LMGetKbdType())
    }

    // What the stroke types, with a dead key giving its own character.
    func text(_ stroke: KeyStroke) -> String {
        data.withUnsafeBytes { bytes in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return "" }
            var dead: UInt32 = 0
            var length = 0
            var units = [UniChar](repeating: 0, count: 8)
            let status = UCKeyTranslate(
                layout, UInt16(stroke.key), UInt16(kUCKeyActionDown), (stroke.modifiers >> 8) & 0xFF, type,
                OptionBits(kUCKeyTranslateNoDeadKeysMask), &dead, units.count, &length, &units)
            return status == noErr ? String(utf16CodeUnits: units, count: length) : ""
        }
    }
}

public struct ExpansionSettings: View {
    @ObservedObject var expander: Expander
    public init(_ expander: Expander) { self.expander = expander }
    public var body: some View {
        Section {
            Toggle(isOn: Binding(get: { expander.active }, set: { expander.setEnabled($0) })) {
                Text("Expand Keywords Automatically")
                Text(
                    "Type a keyword in an English input mode to replace it. Expansion is unavailable in secure fields such as passwords."
                )
            }
            if let error = expander.error { KeyMonitorError(message: error) }
        }
    }
}
