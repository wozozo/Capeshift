import SwiftUI

struct Selection: Equatable {
    /// From the top left corner of the display, in points.
    let rect: CGRect
    /// Whether to capture what the area shows while the user scrolls.
    let scrolls: Bool
}

final class SelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var finish: ((Result<Selection, Error>) -> Void)?
    func end(_ result: Result<Selection, Error>) {
        let callback = finish
        finish = nil
        callback?(result)
    }
    override func resignKey() {
        super.resignKey()
        end(.failure(CancellationError()))
    }
}

final class SelectionView: NSView {
    var snapshot: NSImage?
    /// Shows a menu once an area is selected, instead of ending at once.
    var asks = false
    private var modeBar: NSView?
    private var start: CGPoint?
    private var selection = CGRect.zero
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
        if let modeBar { addCursorRect(modeBar.frame, cursor: .arrow) }
    }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: cancelOperation(nil)
        case 36, 76: if modeBar != nil { choose(scrolls: false) }
        default: break
        }
    }
    override func cancelOperation(_ sender: Any?) {
        (window as? SelectionPanel)?.end(.failure(CancellationError()))
    }
    override func rightMouseDown(with event: NSEvent) { cancelOperation(nil) }
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        // A click between the buttons keeps the area.
        if let modeBar, modeBar.frame.contains(point) { return }
        hideModes()
        start = point
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let end = convert(event.locationInWindow, from: nil)
        selection = CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y)
            .standardized.intersection(bounds)
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        mouseDragged(with: event)
        start = nil
        guard selection.width >= 2, selection.height >= 2 else { return }
        if asks { showModes() } else { choose(scrolls: false) }
    }

    func choose(scrolls: Bool) {
        (window as? SelectionPanel)?.end(.success(Selection(rect: selection, scrolls: scrolls)))
    }

    private func showModes() {
        // `barFrame` counts up from the bottom.
        func flipped(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height)
        }
        let modeBar = NSHostingView(
            rootView: SelectionMenu(
                cancel: { [weak self] in self?.cancelOperation(nil) },
                choose: { [weak self] in self?.choose(scrolls: $0) }))
        modeBar.frame = flipped(barFrame(SelectionMenu.size, around: flipped(selection), in: bounds))
        addSubview(modeBar)
        self.modeBar = modeBar
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    private func hideModes() {
        modeBar?.removeFromSuperview()
        modeBar = nil
        window?.invalidateCursorRects(for: self)
    }

    override func draw(_ dirtyRect: NSRect) {
        snapshot?.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        let shade = NSBezierPath(rect: bounds)
        if !selection.isEmpty { shade.appendRect(selection) }
        shade.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.36).setFill()
        shade.fill()
        NSColor.white.setStroke()
        if !selection.isEmpty { NSBezierPath(rect: selection).stroke() }
        let label =
            selection.isEmpty
            ? "Drag to select an area    ·    Esc to cancel"
            : "\(Int(selection.width)) × \(Int(selection.height)) pt"
        let attrs: [NSAttributedString.Key: Any] = [
            .foregroundColor: NSColor.white,
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
        ]
        let size = label.size(withAttributes: attrs)
        // The menu takes the place below the area.
        let origin =
            if modeBar != nil {
                CGPoint(
                    x: selection.minX + 9,
                    y: selection.minY >= 36 ? selection.minY - size.height - 16 : selection.minY + 16)
            } else {
                CGPoint(
                    x: selection.isEmpty
                        ? bounds.midX - size.width / 2 : min(bounds.width - size.width - 20, selection.maxX + 10),
                    y: selection.isEmpty ? 42 : min(bounds.height - 36, selection.maxY + 10))
            }
        NSColor.black.withAlphaComponent(0.8).setFill()
        NSBezierPath(
            roundedRect: CGRect(origin: origin, size: size).insetBy(dx: -9, dy: -6),
            xRadius: 8, yRadius: 8
        ).fill()
        label.draw(at: origin, withAttributes: attrs)
    }
}

private struct SelectionMenu: View {
    static let size = CGSize(width: 236, height: 32)
    let cancel: () -> Void
    let choose: (_ scrolls: Bool) -> Void

    var body: some View {
        CaptureBar(size: Self.size) {
            BarButton("xmark", help: "Cancel (Esc)", label: "Cancel", color: .red, action: cancel)
            BarButton("viewfinder", title: "Screenshot", help: "Capture the area (Return)") { choose(false) }
            BarButton("arrow.up.and.down.square", title: "Scroll", help: "Capture the area while you scroll") {
                choose(true)
            }
        }
    }
}
