import AppKit
import CommandAPI
import ImageAccess
import ScreenCaptureKit

@MainActor public final class Camera {
    private var busy = false
    private var picker: SelectionPanel?
    public init() {}

    public var action: Action {
        action(
            Descriptor(
                "capture.region", "Select Area", "viewfinder", output: .image,
                visible: false, needsScreen: true)
        ) { area in
            Frame(try copied(area.snapshot, area.pixels), scale: area.screen.backingScaleFactor)
        }
    }

    /// Waits until the user has scrolled through the area and returns everything it showed.
    public var scrollAction: Action {
        action(
            Descriptor(
                "capture.scroll", "Select Scrolling Area", "arrow.up.and.down.square", output: .image,
                visible: false, needsScreen: true),
            capture: scroll)
    }

    private struct Area {
        let filter: SCContentFilter
        let excludesOwnWindows: Bool
        let screen: NSScreen
        /// The display before the selection.
        let snapshot: CGImage
        /// The selected part of the display, from its top left corner.
        let pixels: CGRect
    }

    private func action(
        _ info: Descriptor, capture: @escaping @MainActor (Area) async throws -> Frame
    ) -> Action {
        Action(info) { _, context in
            do { return .image(try await self.exclusively { try await capture(self.select(context.display)) }) }
            catch let error as SCStreamError where error.code == .userDeclined { throw Failure.permission }
        }
    }

    private func exclusively(_ work: () async throws -> Frame) async throws -> Frame {
        guard !busy else { throw Failure.busy }
        busy = true
        defer { busy = false }
        return try await work()
    }

    private func scroll(_ area: Area) async throws -> Frame {
        // The border and the bar would become part of the image.
        guard area.excludesOwnWindows else {
            throw Failure.message("Couldn’t leave Capeshift’s own windows out of the capture. Try again.")
        }
        let scale = area.screen.backingScaleFactor
        let config = SCStreamConfiguration()
        config.sourceRect = area.pixels.applying(.init(scaleX: 1 / scale, y: 1 / scale))
        config.width = Int(area.pixels.width)
        config.height = Int(area.pixels.height)
        config.showsCursor = false
        let joiner = Joiner(ignoring: Int(20 * scale))
        let panels = ScrollPanels()
        defer { panels.close() }
        let screen = area.screen.frame
        let shown = config.sourceRect
        panels.show(
            around: CGRect(
                x: screen.minX + shown.minX, y: screen.maxY - shown.maxY, width: shown.width, height: shown.height),
            in: screen)
        while true {
            // Read first, so that what shows when the user finishes is captured too.
            let outcome = panels.outcome
            if outcome == .cancelled { throw CancellationError() }
            let image = try await SCScreenshotManager.captureImage(contentFilter: area.filter, configuration: config)
            let (step, height) = try await joiner.add(image)
            panels.update(width: image.width, height: height, step: step)
            if outcome == .done { break }
            repeat { try await Task.sleep(for: .milliseconds(100)) } while step == .full && panels.outcome == nil
        }
        panels.close()
        return Frame(try await joiner.image(), scale: scale)
    }

    private func select(_ id: UInt32) async throws -> Area {
        defer {
            picker?.orderOut(nil)
            picker = nil
        }
        try await Task.sleep(for: .milliseconds(110))
        guard let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[.init("NSScreenNumber")] as? UInt32) == id
        }) else { throw Failure.message("The selected display is no longer available.") }
        // Made before the list is read, since an app without any window isn't in it.
        let panel = SelectionPanel(
            contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        picker = panel
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hasShadow = false
        panel.setFrame(screen.frame, display: false)
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first(where: { $0.displayID == id }) else {
            throw Failure.message("The selected display is no longer available.")
        }
        // Also leaves out the windows shown later.
        let own = content.applications.filter { $0.processID == getpid() }
        let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
        let config = SCStreamConfiguration()
        let scale = screen.backingScaleFactor
        config.width = Int(screen.frame.width * scale)
        config.height = Int(screen.frame.height * scale)
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        try Task.checkCancellation()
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
        return Area(
            filter: filter, excludesOwnWindows: !own.isEmpty, screen: screen, snapshot: image, pixels: pixels)
    }
}

/// Joins the captures away from the main thread.
private actor Joiner {
    private var stitcher: Stitcher
    init(ignoring trailing: Int) { stitcher = Stitcher(ignoring: trailing) }

    func add(_ image: CGImage) throws -> (Stitcher.Step, height: Int) {
        let step = try stitcher.add(image)
        return (step, stitcher.height)
    }

    func image() throws -> CGImage { try stitcher.image() }
}

/// Copies only the selected pixels. A CGImage crop retains the entire image.
func copied(_ image: CGImage, _ rect: CGRect) throws -> CGImage {
    guard let crop = image.cropping(to: rect) else { throw Failure.invalid }
    guard
        let bitmap = CGContext(
            data: nil, width: crop.width, height: crop.height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { throw Failure.invalid }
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
