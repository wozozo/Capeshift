import Controls
import ImageAccess
import SwiftUI

struct Selection: Equatable {
    /// From the top left corner of the display, in points.
    let rect: CGRect
    let mode: Mode

    enum Mode {
        /// As it is, with anything drawn on it.
        case still, copy, save
        /// What the area shows while the user scrolls.
        case scroll
    }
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
        // Another app taking the keyboard shouldn’t throw away a drawing.
        if (contentView as? SelectionView)?.markup?.hasMarks == true { return }
        end(.failure(CancellationError()))
    }
}

final class SelectionView: NSView {
    var snapshot: NSImage?
    /// Set to show a bar once an area is selected, instead of ending at once.
    var makeMarkup: ((CGRect) throws -> any Markup)?
    /// Draws on the selected area while the bar is shown.
    private(set) var markup: (any Markup)?
    private var modeBar: NSHostingView<AnyView>?
    private var styleBar: NSHostingView<AnyView>?
    private var hint: (text: String, label: NSView)?
    private var start: CGPoint?
    private var selection = CGRect.zero
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
        for bar in [modeBar, styleBar].compactMap({ $0 }) { addCursorRect(bar.frame, cursor: .arrow) }
    }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: cancelOperation(nil)
        case 36, 76: if modeBar != nil { choose(.still) }
        default: break
        }
    }
    override func cancelOperation(_ sender: Any?) {
        (window as? SelectionPanel)?.end(.failure(CancellationError()))
    }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let markup, let (key, shift) = event.commandKey else { return super.performKeyEquivalent(with: event) }
        switch (key, shift) {
        case ("z", _): shift ? markup.redo() : markup.undo()
        case ("c", false) where !markup.isTyping: choose(.copy)
        case ("s", false): choose(.save)
        case ("\r", false): choose(.still)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }
    override func rightMouseDown(with event: NSEvent) {
        if markup?.hasMarks != true { cancelOperation(nil) }
    }
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        // A click between the buttons keeps the area, and so does a drawing.
        if markup?.hasMarks == true || [modeBar, styleBar].contains(where: { $0?.frame.contains(point) == true }) {
            return
        }
        hideModes()
        start = point
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let end = convert(event.locationInWindow, from: nil)
        selection = CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y)
            .standardized.integral.intersection(bounds)
        needsDisplay = true
    }
    override func mouseUp(with event: NSEvent) {
        guard start != nil else { return }
        mouseDragged(with: event)
        start = nil
        guard selection.width >= 2, selection.height >= 2 else { return }
        guard let makeMarkup else { return choose(.still) }
        do { showModes(try makeMarkup(selection)) } catch { (window as? SelectionPanel)?.end(.failure(error)) }
    }

    func choose(_ mode: Selection.Mode) {
        // Scrolling would move the content away from the drawing.
        if mode == .scroll, markup?.hasMarks == true { return }
        (window as? SelectionPanel)?.end(.success(Selection(rect: selection, mode: mode)))
    }

    private func showModes(_ markup: any Markup) {
        self.markup = markup
        markup.canvas.frame = selection
        addSubview(markup.canvas)
        markup.changed = { [weak self] in self?.updateModes() }
        updateModes()
        needsDisplay = true
    }

    /// Shows the bar, with the colors and sizes of the chosen tool next to it.
    private func updateModes() {
        guard let markup else { return }
        let menu = SelectionMenu(
            tools: markup.tools, scrolls: !markup.hasMarks, cancel: { [weak self] in self?.cancelOperation(nil) },
            choose: { [weak self] in self?.choose($0) })
        .environment(\.showHint) { [weak self] in self?.showHint($0, for: $1) }
        if let modeBar {
            modeBar.rootView = AnyView(menu)
        } else {
            let bar = NSHostingView(rootView: AnyView(menu))
            bar.frame = flipped(barFrame(bar.fittingSize, around: flipped(selection), in: bounds))
            addSubview(bar)
            modeBar = bar
        }
        let styles = markup.styles.map { styles in
            AnyView(
                CaptureBar { styles }
                    .environment(\.showHint) { [weak self] in self?.showHint($0, for: $1) })
        }
        if let styles, let styleBar {
            styleBar.rootView = styles
        } else if let styles, let modeBar {
            let bar = NSHostingView(rootView: styles)
            let size = bar.fittingSize
            // Away from the area, unless there is no room.
            let below = modeBar.frame.maxY + 6
            let above = modeBar.frame.minY - 6 - size.height
            let room = below + size.height <= bounds.height
            bar.frame = CGRect(
                origin: CGPoint(x: modeBar.frame.minX, y: modeBar.frame.minY > selection.minY && room || above < 0 ? below : above),
                size: size)
            addSubview(bar)
            styleBar = bar
        } else {
            styleBar?.removeFromSuperview()
            styleBar = nil
        }
        window?.invalidateCursorRects(for: self)
    }

    /// Pass no button once the pointer has left. Another button may have taken over by then.
    func showHint(_ text: String, for button: NSView?) {
        if button == nil, hint?.text != text { return }
        hint?.label.removeFromSuperview()
        hint = nil
        guard let button else { return }
        let label = NSHostingView(rootView: HintLabel(text: text))
        label.frame = hintFrame(label.fittingSize, for: convert(button.bounds, from: button), in: bounds)
        addSubview(label)
        hint = (text, label)
    }

    /// Between this view and `barFrame`, which counts up from the bottom.
    private func flipped(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height)
    }

    private func hideModes() {
        for view in [markup?.canvas, modeBar, styleBar, hint?.label] { view?.removeFromSuperview() }
        markup = nil
        modeBar = nil
        styleBar = nil
        hint = nil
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
    let tools: AnyView
    let scrolls: Bool
    let cancel: () -> Void
    let choose: (Selection.Mode) -> Void

    var body: some View {
        CaptureBar {
            tools
            Divider().frame(height: 18)
            BarButton("xmark", help: "Cancel (Esc)", label: "Cancel", color: .red, action: cancel)
            BarButton("arrow.up.and.down.square", help: "Capture While Scrolling", label: "Capture While Scrolling") {
                choose(.scroll)
            }
            .disabled(!scrolls).opacity(scrolls ? 1 : 0.35)
            BarButton("square.and.arrow.down", help: "Save as PNG (⌘S)", label: "Save as PNG") { choose(.save) }
            BarButton("doc.on.doc", help: "Copy Image (⌘C)", label: "Copy Image") { choose(.copy) }
            BarButton("checkmark", help: "Done (Return)", label: "Done", color: .accentColor) { choose(.still) }
        }
    }
}
