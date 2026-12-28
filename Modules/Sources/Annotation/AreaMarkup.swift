import Combine
import ImageAccess
import SwiftUI

/// Draws on an image in place, without the window of the editor.
@MainActor public final class AreaMarkup: Markup {
    public let canvas: NSView
    public var changed: () -> Void = {}
    private let session: AnnotationSession
    private let drawing: AnnotationCanvas
    private let surface: Surface
    private var observer: AnyCancellable?

    public init(_ frame: Frame) {
        session = AnnotationSession(frame)
        drawing = AnnotationCanvas(session, margin: 0)
        surface = Surface(drawing)
        canvas = surface
        // Published changes arrive before they are made.
        observer = session.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.changed() }
    }

    public var tools: AnyView {
        AnyView(
            HStack(spacing: 4) {
                ToolPicker(session: session, active: surface.active) { [weak self] in self?.choose($0) }
                Divider().frame(height: 18)
                HistoryButtons(session: session, canvas: drawing)
            }
            .buttonStyle(.plain))
    }

    public var styles: AnyView? {
        guard surface.active, session.tool.hasStyle else { return nil }
        return AnyView(HStack(spacing: 4) { StylePicker(session: session) }.buttonStyle(.plain))
    }

    public var hasMarks: Bool { !session.history.marks.isEmpty || drawing.hasUnfinishedMark }
    public var isTyping: Bool { drawing.textView != nil }
    public func undo() { drawing.undo() }
    public func redo() { drawing.redo() }

    public func finish() async throws -> Frame {
        guard let result = try await session.finish(nil) else { throw CancellationError() }
        return result
    }

    func choose(_ tool: Tool) {
        surface.active = true
        session.tool = tool
    }
}

private final class Surface: NSView {
    /// Whether the mouse draws.
    var active = false

    private let canvas: NSView

    init(_ canvas: NSView) {
        self.canvas = canvas
        super.init(frame: .zero)
        addSubview(canvas)
    }

    required init?(coder: NSCoder) { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        canvas.frame = bounds
    }

    override func hitTest(_ point: NSPoint) -> NSView? { active ? super.hitTest(point) : nil }
}
