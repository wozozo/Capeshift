import AppKit
import ImageAccess

/// One image being edited.
@MainActor final class AnnotationSession: ObservableObject {
    @Published var tool = Tool.pen
    @Published var ink = Ink.red
    @Published var weight = Weight.medium
    @Published private(set) var history = MarkHistory()
    /// True while the image is being copied or saved.
    @Published private(set) var busy = false
    /// The image with every finished mark.
    private(set) var composite: CGImage
    /// Turns what is still being typed or dragged into a mark, so the output matches the screen.
    var commitUnfinished: () -> Void = {}
    let frame: Frame
    let renderer: Renderer

    init(_ frame: Frame) {
        self.frame = frame
        composite = frame.pixels
        renderer = Renderer(scale: CGFloat(frame.pixels.width) / frame.pointSize.width)
    }

    func change(_ edit: (inout MarkHistory) -> Void) {
        guard !busy else { return }
        var next = history
        edit(&next)
        guard next.marks != history.marks else { return }
        do { composite = try renderer.composite(next.marks, on: frame.pixels) } catch {
            NSSound.beep()
            return
        }
        history = next
    }

    /// Returns the edited image once `send` succeeds, or nil with every edit kept.
    func finish(_ send: ((Frame) async -> Bool)?) async throws -> Frame? {
        guard !busy else { return nil }
        commitUnfinished()
        busy = true
        defer { busy = false }
        let result = try renderer.flatten(history.marks, on: frame)
        if let send, await !send(result) { return nil }
        return result
    }
}

/// Centers the image without enlarging it.
func fittedRect(_ image: CGSize, in bounds: CGSize) -> CGRect {
    let ratio = max(0, min(1, bounds.width / image.width, bounds.height / image.height))
    let size = CGSize(width: image.width * ratio, height: image.height * ratio)
    return CGRect(
        origin: CGPoint(
            x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded()),
        size: size)
}
