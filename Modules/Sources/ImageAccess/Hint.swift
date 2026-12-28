import SwiftUI

/// Receives what a button does and a view that covers it, or no view once the pointer has left.
public typealias HintHandler = @MainActor (_ text: String, _ button: NSView?) -> Void

private struct HintKey: EnvironmentKey {
    static let defaultValue: HintHandler? = nil
}

extension EnvironmentValues {
    /// Shows hints in place of tooltips, which stay behind panels that cover the screen.
    public var showHint: HintHandler? {
        get { self[HintKey.self] }
        set { self[HintKey.self] = newValue }
    }
}

extension View {
    /// Explains a button while the pointer is over it.
    public func hint(_ text: String) -> some View { modifier(Hint(text: text)) }
}

private struct Hint: ViewModifier {
    let text: String
    @Environment(\.showHint) private var show

    func body(content: Content) -> some View {
        if let show {
            content.background(HoverArea { show(text, $0) })
        } else {
            content.help(text)
        }
    }
}

private struct HoverArea: NSViewRepresentable {
    let changed: (NSView?) -> Void
    func makeNSView(context: Context) -> HoverView { HoverView() }
    func updateNSView(_ view: HoverView, context: Context) { view.changed = changed }
}

/// Unlike `onHover`, also works in a panel without the keyboard.
private final class HoverView: NSView {
    var changed: (NSView?) -> Void = { _ in }
    private var inside = false

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(
            NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { set(true) }
    override func mouseExited(with event: NSEvent) { set(false) }
    override func viewWillMove(toWindow window: NSWindow?) {
        super.viewWillMove(toWindow: window)
        if window == nil { set(false) }
    }

    private func set(_ inside: Bool) {
        guard inside != self.inside else { return }
        self.inside = inside
        changed(inside ? self : nil)
    }
}
