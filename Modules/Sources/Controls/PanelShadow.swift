import SwiftUI

/// A separate, click-through shadow keeps the panel's frame and drag coordinates unchanged.
@MainActor public func applyPanelShadow(to panel: NSPanel, cornerRadius: CGFloat) {
    let margin: CGFloat = 48
    let frame = panel.frame.insetBy(dx: -margin, dy: -margin)
    if let shadow = panel.childWindows?.first(where: { $0 is PanelShadow }) {
        shadow.setFrame(frame, display: true)
        return
    }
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
    panel.hasShadow = false
    panel.addChildWindow(shadow, ordered: .below)
}

private final class PanelShadow: NSPanel {}
