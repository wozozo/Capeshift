import AppKit
import Combine

@MainActor final class AnnotationCanvas: NSView, NSTextViewDelegate {
    private struct Input {
        let view: NSTextView
        /// In image pixels.
        let origin: CGPoint
        let index: Int?
        /// The image without the text being edited.
        let base: CGImage
    }

    /// The space around the image.
    nonisolated static let margin: CGFloat = 16
    private let margin: CGFloat

    private let session: AnnotationSession
    private var path = [CGPoint]()
    private var input: Input?
    private var observers = Set<AnyCancellable>()

    var textView: NSTextView? { input?.view }

    /// True while a shape is being dragged or text is being typed.
    var hasUnfinishedMark: Bool {
        draft != nil || textView.map { !$0.string.allSatisfy(\.isWhitespace) } ?? false
    }

    init(_ session: AnnotationSession, margin: CGFloat = AnnotationCanvas.margin) {
        self.session = session
        self.margin = margin
        super.init(frame: .zero)
        clipsToBounds = true
        setAccessibilityLabel("Image")
        session.commitUnfinished = { [weak self] in self?.commitUnfinished() }
        session.objectWillChange.sink { [weak self] in self?.needsDisplay = true }.store(in: &observers)
        session.$tool.dropFirst().removeDuplicates().sink { [weak self] _ in self?.commitUnfinished() }.store(in: &observers)
        session.$ink.combineLatest(session.$weight).sink { [weak self] in self?.layoutInput(ink: $0, weight: $1) }
            .store(in: &observers)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(imageArea, cursor: .crosshair) }

    private var imageArea: CGRect {
        let inner = bounds.insetBy(dx: margin, dy: margin)
        guard inner.width > 0, inner.height > 0 else { return .zero }
        return fittedRect(session.frame.pointSize, in: inner.size).offsetBy(dx: inner.minX, dy: inner.minY)
    }

    /// View points per image pixel.
    private var zoom: CGFloat { imageArea.width / CGFloat(session.frame.pixels.width) }

    private func imagePoint(_ event: NSEvent) -> CGPoint {
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: (point.x - imageArea.minX) / zoom, y: (point.y - imageArea.minY) / zoom)
    }

    private var draft: Mark? { .drawn(session.tool, path, ink: session.ink, weight: session.weight) }

    override func draw(_ dirtyRect: NSRect) {
        let area = imageArea
        guard !area.isEmpty, let context = NSGraphicsContext.current?.cgContext else { return }
        let base = input?.base ?? session.composite
        NSImage(cgImage: base, size: area.size).draw(
            in: area, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
            hints: [.interpolation: NSImageInterpolation.high.rawValue])
        guard let draft else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: area)
        context.translateBy(x: area.minX, y: area.minY)
        context.scaleBy(x: zoom, y: zoom)
        try? session.renderer.draw(draft, below: base, in: context)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        layoutInput(ink: session.ink, weight: session.weight)
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        guard !session.busy else { return }
        guard input == nil else { return commitText() }
        window?.makeFirstResponder(self)
        guard imageArea.contains(convert(event.locationInWindow, from: nil)) else { return }
        let point = imagePoint(event)
        if session.tool == .text { beginText(at: point) } else { path = [point] }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = path.first else { return }
        autoscroll(with: event)
        let point = imagePoint(event)
        if session.tool == .pen { path.append(point) } else { path = [start, point] }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) { commitDraft() }

    private func commitDraft() {
        let mark = draft
        path = []
        needsDisplay = true
        if let mark { session.change { $0.add(mark) } }
    }

    private func commitUnfinished() {
        commitDraft()
        commitText()
    }

    /// Typing has its own history while text is being edited.
    func undo() {
        if let textView { textView.undoManager?.undo() } else { session.change { $0.undo() } }
    }

    func redo() {
        if let textView { textView.undoManager?.redo() } else { session.change { $0.redo() } }
    }

    // MARK: Text

    private func beginText(at point: CGPoint) {
        let index = session.renderer.text(at: point, in: session.history.marks)
        var origin = CGPoint(x: point.x, y: point.y - session.weight.font * session.renderer.scale / 2)
        var content = ""
        var base = session.composite
        if let index, case .text(let existing, let position) = session.history.marks[index].shape {
            var others = session.history.marks
            let mark = others.remove(at: index)
            guard let image = try? session.renderer.composite(others, on: session.frame.pixels) else {
                return NSSound.beep()
            }
            (content, origin, base) = (existing, position, image)
            session.ink = mark.ink
            session.weight = mark.weight
        }
        let view = NSTextView(frame: CGRect(x: 0, y: 0, width: 2, height: 2))
        view.isRichText = false
        view.drawsBackground = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = false
        let unlimited = CGSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.textContainer?.size = unlimited
        view.maxSize = unlimited
        view.isHorizontallyResizable = true
        view.isVerticallyResizable = true
        view.string = content
        view.delegate = self
        view.setAccessibilityLabel("Text")
        input = Input(view: view, origin: origin, index: index, base: base)
        addSubview(view)
        layoutInput(ink: session.ink, weight: session.weight)
        window?.makeFirstResponder(view)
        view.selectAll(nil)
    }

    private func layoutInput(ink: Ink, weight: Weight) {
        guard let input else { return }
        let view = input.view
        view.font = Renderer.font(weight, scale: session.renderer.scale * zoom)
        view.textColor = ink.color
        view.insertionPointColor = ink.color
        view.minSize = CGSize(width: 2, height: view.font.map { $0.pointSize * 1.2 } ?? 0)
        view.sizeToFit()
        view.setFrameOrigin(
            CGPoint(x: imageArea.minX + input.origin.x * zoom, y: imageArea.minY + input.origin.y * zoom))
    }

    private func commitText() {
        guard let input else { return }
        input.view.unmarkText()
        let mark = Mark(
            shape: .text(input.view.string, at: input.origin), ink: session.ink, weight: session.weight)
        endText()
        session.change { $0.setText(mark, replacing: input.index) }
    }

    private func endText() {
        guard let view = input?.view else { return }
        input = nil
        // Otherwise a later undo would reach into the removed view.
        view.undoManager?.removeAllActions()
        view.removeFromSuperview()
        window?.makeFirstResponder(self)
        session.objectWillChange.send()
    }

    /// Unfinished text counts as a mark, but isn’t part of the session yet.
    func textDidChange(_ notification: Notification) { session.objectWillChange.send() }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(cancelOperation(_:)), !textView.hasMarkedText() else { return false }
        endText()
        return true
    }
}
