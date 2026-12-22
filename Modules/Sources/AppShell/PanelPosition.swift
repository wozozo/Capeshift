import SwiftUI

/// Where the user moved the panels, as the distance from the initial position on each display.
enum PanelPosition {
    private static let key = "panelPositions"
    /// How close to the initial position a panel snaps to it.
    private static let reach: CGFloat = 12

    static func saved(for display: String, in defaults: UserDefaults = .standard) -> CGVector {
        guard let offset = defaults.dictionary(forKey: key)?[display] as? [Double], offset.count == 2 else { return .zero }
        return CGVector(dx: offset[0], dy: offset[1])
    }

    /// Forgets the display when the panel is back at the initial position.
    static func save(_ offset: CGVector, for display: String, in defaults: UserDefaults = .standard) {
        var all = defaults.dictionary(forKey: key) ?? [:]
        all[display] = offset == .zero ? nil : [offset.dx, offset.dy]
        defaults.set(all, forKey: key)
    }

    /// The distance between the centers of the top edges. Each direction snaps on its own.
    static func offset(of frame: CGRect, from home: CGRect) -> CGVector {
        func snapped(_ distance: CGFloat) -> CGFloat { abs(distance) <= reach ? 0 : distance }
        return CGVector(dx: snapped(frame.midX - home.midX), dy: snapped(frame.maxY - home.maxY))
    }
}

extension NSScreen {
    var displayID: UInt32? { deviceDescription[.init("NSScreenNumber")] as? UInt32 }

    /// Stays the same after the display is connected again, unlike its ID.
    var positionKey: String {
        guard let displayID, let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else {
            return localizedName
        }
        return CFUUIDCreateString(nil, uuid) as String
    }
}

/// Moves the panel when the user drags what is empty in front of it.
struct PanelHandle: NSViewRepresentable {
    func makeNSView(context: Context) -> PanelHandleView { PanelHandleView() }
    func updateNSView(_ view: PanelHandleView, context: Context) {}
}

final class PanelHandleView: NSView {
    private var start: (mouse: CGPoint, frame: CGRect)?
    private var guides: PanelGuides?

    override func mouseDown(with event: NSEvent) { begin(at: NSEvent.mouseLocation) }
    override func mouseDragged(with event: NSEvent) { drag(to: NSEvent.mouseLocation) }
    override func mouseUp(with event: NSEvent) { end(at: NSEvent.mouseLocation) }

    // The panel can close during a drag, and then the mouse is released elsewhere.
    override func viewWillMove(toWindow window: NSWindow?) {
        super.viewWillMove(toWindow: window)
        if window == nil { stop() }
    }

    func begin(at mouse: CGPoint) {
        if let window { start = (mouse, window.frame) }
    }

    func drag(to mouse: CGPoint) {
        guard let window, let start, let screen = screen(at: mouse) else { return }
        let home = KeyPanel.frame(in: screen.visibleFrame, height: start.frame.height)
        let moved = start.frame.offsetBy(dx: mouse.x - start.mouse.x, dy: mouse.y - start.mouse.y)
        let offset = PanelPosition.offset(of: moved, from: home)
        window.setFrameOrigin(
            CGPoint(x: home.midX + offset.dx - moved.width / 2, y: home.maxY + offset.dy - moved.height))
        if guides == nil { guides = PanelGuides() }
        guides?.show(home, offset: offset, on: screen, below: window)
    }

    /// Saves the position of a panel that was dragged, and brings it back inside the display.
    func end(at mouse: CGPoint) {
        defer { stop() }
        guard guides != nil, let window, let screen = screen(at: mouse) else { return }
        let area = screen.visibleFrame
        let home = KeyPanel.frame(in: area, height: window.frame.height)
        let frame = KeyPanel.frame(
            in: area, height: window.frame.height, offset: PanelPosition.offset(of: window.frame, from: home))
        window.setFrame(frame, display: true)
        PanelPosition.save(PanelPosition.offset(of: frame, from: home), for: screen.positionKey)
    }

    private func stop() {
        guides?.orderOut(nil)
        guides = nil
        start = nil
    }

    private func screen(at mouse: CGPoint) -> NSScreen? {
        NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? window?.screen
    }
}

/// Dashed lines along the initial position while a panel is dragged.
private final class PanelGuides: NSWindow {
    private let lines = PanelGuideLines()

    init() {
        super.init(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        ignoresMouseEvents = true
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = lines
    }

    func show(_ home: CGRect, offset: CGVector, on screen: NSScreen, below panel: NSWindow) {
        if frame != screen.frame { setFrame(screen.frame, display: false) }
        lines.home = home.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
        lines.offset = offset
        lines.needsDisplay = true
        level = panel.level
        order(.below, relativeTo: panel.windowNumber)
    }
}

private final class PanelGuideLines: NSView {
    var home = CGRect.zero
    var offset = CGVector.zero

    override func draw(_ dirtyRect: NSRect) {
        for x in [home.minX - 1, home.maxX + 1] {
            line(from: CGPoint(x: x, y: bounds.minY), to: CGPoint(x: x, y: bounds.maxY), snapped: offset.dx == 0)
        }
        let top = home.maxY + 1
        line(from: CGPoint(x: bounds.minX, y: top), to: CGPoint(x: bounds.maxX, y: top), snapped: offset.dy == 0)
    }

    private func line(from start: CGPoint, to end: CGPoint, snapped: Bool) {
        let path = NSBezierPath()
        path.move(to: start)
        path.line(to: end)
        path.lineWidth = 1.5
        path.setLineDash([8, 6], count: 2, phase: 0)
        (snapped ? NSColor.controlAccentColor : NSColor.systemGray).setStroke()
        path.stroke()
    }
}
