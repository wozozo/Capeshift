import SwiftUI

/// The border around a scrolling area and the bar that ends the capture.
@MainActor final class ScrollPanels {
    enum Outcome { case done, cancelled }

    /// Set once the user ends the capture.
    private(set) var outcome: Outcome?
    private let status = ScrollStatus()
    private var panels: [NSPanel] = []

    /// Shows the panels around `area`, in screen coordinates.
    func show(around area: CGRect, in screen: CGRect) {
        let border = NSPanel(
            contentRect: area.insetBy(dx: -2, dy: -2), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        // Scrolling reaches the app below.
        border.ignoresMouseEvents = true
        border.contentView = NSHostingView(rootView: Rectangle().strokeBorder(Color.accentColor, lineWidth: 2))
        let bar = BarPanel(
            contentRect: barFrame(ScrollBar.size, around: area, in: screen),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        bar.end = { [weak self] in self?.end($0) }
        bar.contentView = NSHostingView(rootView: ScrollBar(status: status) { [weak self] in self?.end($0) })
        for panel in [border, bar] {
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.hidesOnDeactivate = false
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = false
        }
        panels = [border, bar]
        border.orderFrontRegardless()
        bar.makeKeyAndOrderFront(nil)
    }

    /// Shows the size of the image so far, in pixels.
    func update(width: Int, height: Int, step: Stitcher.Step) {
        status.text =
            switch step {
            case .added, .unchanged: "\(width) × \(height)"
            case .lost: "Go back to the last captured part"
            case .full: "Maximum height reached"
            }
    }

    func close() {
        for panel in panels {
            panel.orderOut(nil)
            panel.contentView = nil
        }
        panels = []
    }

    private func end(_ result: Outcome) {
        if outcome == nil { outcome = result }
    }
}

/// Below the area, above it if there is no room, or else inside it. All in screen coordinates.
func barFrame(_ size: CGSize, around area: CGRect, in screen: CGRect) -> CGRect {
    let gap: CGFloat = 10
    let below = area.minY - gap - size.height
    let above = area.maxY + gap
    let y = below >= screen.minY ? below : above + size.height <= screen.maxY ? above : area.minY + gap
    let x = min(max(area.midX - size.width / 2, screen.minX), screen.maxX - size.width)
    return CGRect(origin: CGPoint(x: x, y: y), size: size)
}

private final class BarPanel: NSPanel {
    var end: ((ScrollPanels.Outcome) -> Void)?
    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        if event.type != .keyDown || !handle(event) { super.sendEvent(event) }
    }

    /// Keys pressed with Command arrive here.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handle(event) || super.performKeyEquivalent(with: event)
    }

    private func handle(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 36, 76: end?(.done)
        case 53: end?(.cancelled)
        default: return false
        }
        return true
    }
}

@MainActor private final class ScrollStatus: ObservableObject {
    @Published var text = "Scroll down slowly"
}

private struct ScrollBar: View {
    static let size = CGSize(width: 400, height: 44)
    @ObservedObject var status: ScrollStatus
    let end: (ScrollPanels.Outcome) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(status.text).monospacedDigit().lineLimit(1)
            Spacer(minLength: 0)
            Button("Cancel") { end(.cancelled) }.help("Cancel (Esc)")
            Button("Done") { end(.done) }.buttonStyle(.borderedProminent).help("Done (Return)")
        }
        .padding(.horizontal, 12).frame(width: Self.size.width, height: Self.size.height)
        .background(.regularMaterial, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.12)))
    }
}
