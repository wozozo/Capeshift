import AppKit

/// Shows the canvas, scrolling when the image is too tall to be readable as a whole.
final class CanvasScroller: NSScrollView {
    private let canvas: AnnotationCanvas
    private let image: CGSize

    init(_ canvas: AnnotationCanvas, image: CGSize) {
        self.canvas = canvas
        self.image = image
        super.init(frame: .zero)
        drawsBackground = false
        horizontalScrollElasticity = .none
        documentView = canvas
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        hasVerticalScroller = canvasSize(image, in: bounds.size).height > bounds.height
        let size = canvasSize(image, in: contentSize)
        guard size != canvas.frame.size else { return }
        // Keep the same part of the image at the top.
        let position = canvas.frame.height > 0 ? contentView.bounds.minY / canvas.frame.height : 0
        canvas.setFrameSize(size)
        canvas.scroll(CGPoint(x: 0, y: (position * size.height).rounded()))
    }
}

/// The size of the canvas with its margin. Fits the image to the width if fitting all of it would make it less than
/// half as large, and otherwise fills `visible`.
func canvasSize(_ image: CGSize, in visible: CGSize) -> CGSize {
    let margin = AnnotationCanvas.margin * 2
    let ratio = min(1, (visible.width - margin) / image.width)
    guard ratio > 0, (visible.height - margin) / image.height < ratio / 2 else { return visible }
    return CGSize(width: visible.width, height: (image.height * ratio).rounded(.up) + margin)
}
