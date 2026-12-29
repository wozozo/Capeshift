import Carbon
import SwiftUI

final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var openSettings: (() -> Void)?
    /// Returns whether the key was handled. Keys that belong to an unfinished conversion never arrive here.
    var onKey: ((NSEvent) -> Bool)?

    private var keyMonitor: Any?
    private var openedFromSettings = false
    private var inputChange: (previous: TISInputSource, selected: TISInputSource)?

    var editor: NSTextView? { firstResponder as? NSTextView }

    static let height: CGFloat = 475

    static func make(on display: UInt32, height: CGFloat = height) -> KeyPanel? {
        guard let screen = NSScreen.screens.first(where: { $0.displayID == display }) ?? NSScreen.main else { return nil }
        let rect = frame(
            in: screen.visibleFrame, height: height, offset: PanelPosition.saved(for: screen.positionKey))
        let panel = KeyPanel(
            contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return panel
    }

    /// Centers the panel with a quarter of the free height above it, then moves it by `offset` inside the area.
    /// The top edge is the same for every height.
    static func frame(in area: CGRect, height: CGFloat = height, offset: CGVector = .zero) -> CGRect {
        let inside = area.insetBy(dx: 18, dy: 18)
        let size = CGSize(width: min(750, inside.width), height: min(height, inside.height))
        let x = floor(area.midX - size.width / 2) + offset.dx
        let top = area.maxY - floor((area.height - Self.height) / 4) + offset.dy
        let lowest = inside.minY + min(Self.height, inside.height)
        return CGRect(
            x: max(inside.minX, min(x, inside.maxX - size.width)),
            y: max(lowest, min(top, inside.maxY)) - size.height, width: size.width, height: size.height)
    }

    /// Builds the key event for a Carbon key and modifiers.
    static func event(key: UInt32, modifiers: UInt32) -> NSEvent? {
        guard let source = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(key), keyDown: true) else {
            return nil
        }
        let flags: [(Int, CGEventFlags)] = [
            (cmdKey, .maskCommand), (optionKey, .maskAlternate), (controlKey, .maskControl), (shiftKey, .maskShift),
        ]
        source.flags = CGEventFlags(flags.filter { modifiers & UInt32($0.0) != 0 }.map(\.1))
        return NSEvent(cgEvent: source)
    }

    func present(_ content: some View) {
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        contentView = host
        host.layoutSubtreeIfNeeded()
        openedFromSettings = NSApp.keyWindow is SettingsPanel
        makeKeyAndOrderFront(nil)
    }

    /// Returns the keyboard to where it was before the panel opened.
    override func orderOut(_ sender: Any?) {
        SettingsPanel.yieldsKey = !openedFromSettings
        defer { SettingsPanel.yieldsKey = false }
        super.orderOut(sender)
    }

    func selectEnglish() {
        guard isKeyWindow,
            let previous = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
            let selected = TISCopyCurrentASCIICapableKeyboardInputSource()?.takeRetainedValue(),
            !CFEqual(previous, selected), TISSelectInputSource(selected) == noErr
        else { return }
        inputChange = (previous, selected)
    }

    func restoreInputSource() {
        guard let change = inputChange else { return }
        inputChange = nil
        guard let current = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
            CFEqual(current, change.selected) else { return }
        TISSelectInputSource(change.previous)
    }

    override func becomeKey() {
        super.becomeKey()
        guard keyMonitor == nil else { return }
        // Handle the shortcut before the field editor or the active app's menu dispatch.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, isKeyWindow, event.window == nil || event.window === self else { return event }
            guard
                event.modifierFlags.intersection([.command, .option, .control, .shift, .function]) == .command,
                let key = event.charactersIgnoringModifiers, [",", "、", "，"].contains(key)
            else {
                guard editor?.hasMarkedText() != true, onKey?(event) == true else { return event }
                return nil
            }
            if !event.isARepeat { openSettings?() }
            return nil
        }
    }

    override func resignKey() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        super.resignKey()
    }
}

/// A separate, click-through shadow keeps the panel's frame and drag coordinates unchanged.
@MainActor public func applyPanelShadow(to panel: NSPanel, cornerRadius: CGFloat) {
    let margin: CGFloat = 48
    let frame = panel.frame.insetBy(dx: -margin, dy: -margin)
    if let shadow = panel.childWindows?.first(where: { $0 is PanelShadow }) {
        shadow.setFrame(frame, display: true)
        return
    }
    let shadow = PanelShadow(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered, defer: false)
    shadow.level = panel.level
    shadow.collectionBehavior = panel.collectionBehavior
    shadow.hidesOnDeactivate = panel.hidesOnDeactivate
    shadow.isOpaque = false
    shadow.backgroundColor = .clear
    shadow.hasShadow = false
    shadow.ignoresMouseEvents = true
    shadow.animationBehavior = .none
    let shape = RoundedRectangle(cornerRadius: cornerRadius)
    let host = NSHostingView(rootView: shape.fill(.black)
        .shadow(color: .black.opacity(0.36), radius: 16, y: 8)
        .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
        .overlay(shape.fill(.black).blendMode(.destinationOut))
        .padding(margin).compositingGroup())
    host.sizingOptions = []
    shadow.contentView = host
    panel.hasShadow = false
    panel.addChildWindow(shadow, ordered: .below)
}

private final class PanelShadow: NSPanel {}
