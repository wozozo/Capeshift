import AppKit
import CommandAPI
import ImageAccess
import ScreenCaptureKit

@MainActor public final class Camera {
    private var busy = false
    private var picker: SelectionPanel?
    public init() {}

    public var action: Action {
        Action(
            Descriptor(
                "capture.region", "Select Area", "viewfinder", output: .image,
                visible: false, needsScreen: true)
        ) { value, context in
            do { return try await self.select(context.display) } catch let error as SCStreamError
                where error.code == .userDeclined
            { throw Failure.permission }
        }
    }

    private func select(_ id: UInt32) async throws -> Value {
        guard !busy else { throw Failure.busy }
        busy = true
        defer {
            busy = false
            picker?.orderOut(nil)
            picker = nil
        }
        try await Task.sleep(for: .milliseconds(110))
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == id }),
            let screen = NSScreen.screens.first(where: {
                ($0.deviceDescription[.init("NSScreenNumber")] as? UInt32) == id
            })
        else { throw Failure.message("The selected display is no longer available.") }
        let own = content.applications.filter { $0.processID == getpid() }
        let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
        let config = SCStreamConfiguration()
        let scale = screen.backingScaleFactor
        config.width = Int(screen.frame.width * scale)
        config.height = Int(screen.frame.height * scale)
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        try Task.checkCancellation()
        let panel = SelectionPanel(
            contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        picker = panel
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hasShadow = false
        panel.setFrame(screen.frame, display: false)
        let rect: CGRect = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let view = SelectionView(frame: CGRect(origin: .zero, size: screen.frame.size))
                view.snapshot = NSImage(cgImage: image, size: screen.frame.size)
                panel.contentView = view
                panel.finish = { result in continuation.resume(with: result) }
                panel.makeKeyAndOrderFront(nil)
                panel.makeFirstResponder(view)
            }
        } onCancel: {
            Task { @MainActor in panel.end(.failure(CancellationError())) }
        }
        let pixels = pixelRect(rect, size: screen.frame.size, width: image.width, height: image.height)
        return .image(Frame(try copied(image, pixels), scale: scale))
    }
}

func canvas(width: Int, height: Int) throws -> CGContext {
    guard
        let bitmap = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw Failure.invalid }
    return bitmap
}

/// Copies only the selected pixels. A CGImage crop retains the entire image.
func copied(_ image: CGImage, _ rect: CGRect) throws -> CGImage {
    guard let crop = image.cropping(to: rect) else { throw Failure.invalid }
    let bitmap = try canvas(width: crop.width, height: crop.height)
    bitmap.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
    guard let result = bitmap.makeImage() else { throw Failure.invalid }
    return result
}

func pixelRect(_ rect: CGRect, size: CGSize, width: Int, height: Int) -> CGRect {
    rect.applying(.init(scaleX: CGFloat(width) / size.width, y: CGFloat(height) / size.height)).integral
}

private final class SelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var finish: ((Result<CGRect, Error>) -> Void)?
    func end(_ result: Result<CGRect, Error>) {
        let callback = finish
        finish = nil
        callback?(result)
    }
    override func resignKey() {
        super.resignKey()
        end(.failure(CancellationError()))
    }
}

private final class SelectionView: NSView {
    var snapshot: NSImage?
    private var start: CGPoint?
    private var selection = CGRect.zero
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { cancelOperation(nil) }
    }
    override func cancelOperation(_ sender: Any?) {
        (window as? SelectionPanel)?.end(.failure(CancellationError()))
    }
    override func rightMouseDown(with event: NSEvent) { cancelOperation(nil) }
    override func mouseDown(with event: NSEvent) { start = convert(event.locationInWindow, from: nil) }
    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let end = convert(event.locationInWindow, from: nil)
        selection = CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y)
            .standardized.intersection(bounds)
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        guard selection.width >= 2, selection.height >= 2 else {
            start = nil
            return
        }
        (window as? SelectionPanel)?.end(.success(selection))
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
        let origin = CGPoint(
            x: selection.isEmpty
                ? bounds.midX - size.width / 2 : min(bounds.width - size.width - 20, selection.maxX + 10),
            y: selection.isEmpty ? 42 : min(bounds.height - 36, selection.maxY + 10))
        NSColor.black.withAlphaComponent(0.8).setFill()
        NSBezierPath(
            roundedRect: CGRect(origin: origin, size: size).insetBy(dx: -9, dy: -6),
            xRadius: 8, yRadius: 8
        ).fill()
        label.draw(at: origin, withAttributes: attrs)
    }
}
