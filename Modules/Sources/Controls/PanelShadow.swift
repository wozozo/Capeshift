import SwiftUI

/// Fades the panel and its shadow in together on first presentation.
@MainActor public func showPanelWithShadow(
    _ panel: NSPanel, cornerRadius: CGFloat, duration: TimeInterval, show: () -> Void
) {
    let margin: CGFloat = 48
    let frame = panel.frame.insetBy(dx: -margin, dy: -margin)
    if let shadow = panel.childWindows?.first(where: { $0 is PanelShadow }) {
        shadow.setFrame(frame, display: true)
        show()
        return
    }
    // A separate, click-through shadow keeps the panel’s frame and drag coordinates unchanged.
    let shadow = PanelShadow(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered, defer: false)
    shadow.level = panel.level
    shadow.collectionBehavior = panel.collectionBehavior
    shadow.hidesOnDeactivate = panel.hidesOnDeactivate
    shadow.isOpaque = false
    shadow.backgroundColor = .clear
    shadow.hasShadow = false
    shadow.ignoresMouseEvents = true
    shadow.animationBehavior = .none
    let shape = RoundedRectangle(cornerRadius: cornerRadius)
    let host = NSHostingView(rootView: shape.fill(.black)
        .shadow(color: .black.opacity(0.36), radius: 16, y: 8)
        .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
        .overlay(shape.fill(.black).blendMode(.destinationOut))
        .padding(margin).compositingGroup())
    host.sizingOptions = []
    shadow.contentView = host
    // AppKit would animate the panel independently of its shadow.
    panel.animationBehavior = .none
    panel.hasShadow = false
    let fade = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    if fade {
        panel.alphaValue = 0
        shadow.alphaValue = 0
    }
    panel.addChildWindow(shadow, ordered: .below)
    show()
    guard fade else { return }
    NSAnimationContext.runAnimationGroup {
        $0.duration = duration
        panel.animator().alphaValue = 1
        shadow.animator().alphaValue = 1
    }
}

private final class PanelShadow: NSPanel {}
