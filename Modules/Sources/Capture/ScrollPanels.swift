import SwiftUI

/// Dims the screen around a scrolling area, shows the image so far next to it, and ends the capture.
@MainActor final class ScrollPanels {
    enum Outcome { case done, cancelled }

    /// Set once the user ends the capture.
    private(set) var outcome: Outcome?
    private var status: ScrollStatus?
    private var panels: [NSPanel] = []

    /// Shows the panels around `area`, in screen coordinates.
    func show(around area: CGRect, in screen: CGRect) {
        let status = ScrollStatus(area: area, screen: screen)
        self.status = status
        let shade = NSPanel(
            contentRect: screen, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // Scrolling reaches the app below.
        shade.ignoresMouseEvents = true
        shade.contentView = NSHostingView(rootView: ScrollShade(status: status))
        let bar = BarPanel(
            contentRect: barFrame(ScrollBar.size, around: area, in: screen),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        bar.end = { [weak self] in self?.end($0) }
        bar.contentView = NSHostingView(
            rootView: ScrollBar { [weak self] in self?.end($0) }
                .environment(\.showHint) { text, button in
                    if button == nil, status.hint?.text != text { return }
                    status.hint = button.flatMap { button in
                        button.window.map { window in
                            (text, status.local(window.convertToScreen(button.convert(button.bounds, to: nil))))
                        }
                    }
                })
        for panel in [shade, bar] {
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.hidesOnDeactivate = false
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = false
        }
        panels = [shade, bar]
        shade.setFrame(screen, display: false)
        shade.orderFrontRegardless()
        bar.makeKeyAndOrderFront(nil)
    }

    /// Shows the size of the image so far, in pixels, and its preview if it changed.
    func update(size: CGSize, step: Stitcher.Step, preview: CGImage?) {
        guard let status else { return }
        if let preview {
            // The first capture fills the area, so there is nothing to report until more is added.
            if status.preview != nil { status.grown = true }
            status.preview = preview
            status.size = size
        }
        status.step = step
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

private let gap: CGFloat = 10

/// Below the right end of the area, above it if there is no room, or else inside it. All in screen coordinates.
func barFrame(_ size: CGSize, around area: CGRect, in screen: CGRect) -> CGRect {
    let below = area.minY - gap - size.height
    let above = area.maxY + gap
    let y = below >= screen.minY ? below : above + size.height <= screen.maxY ? above : area.minY + gap
    let x = max(area.maxX - size.width, screen.minX)
    return CGRect(origin: CGPoint(x: x, y: y), size: size)
}

/// Right of the area, or left of it if there is no room, or nil if there is none on either side. Lines up with the
/// bottom of the area, grows up, and shrinks once it is as tall as the screen. All in screen coordinates.
func previewFrame(_ image: CGSize, beside area: CGRect, in screen: CGRect) -> CGRect? {
    let right = screen.maxX - area.maxX - gap * 2
    let left = area.minX - screen.minX - gap * 2
    guard let room = [right, left].first(where: { $0 >= 80 }) else { return nil }
    let width = min(max(area.width * 0.45, 120), 240, room)
    let tallest = screen.height - gap * 2
    let ratio = min(width / image.width, tallest / image.height)
    let size = CGSize(width: image.width * ratio, height: image.height * ratio)
    return CGRect(
        x: right >= 80 ? area.maxX + gap : area.minX - gap - size.width,
        y: min(area.minY, screen.maxY - gap - size.height), width: size.width, height: size.height)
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
    @Published var size = CGSize.zero
    @Published var step = Stitcher.Step.added
    @Published var preview: CGImage?
    /// Whether anything was added to the first capture.
    @Published var grown = false
    /// What the button under the pointer does, and where that button is from the top left corner of the screen.
    @Published var hint: (text: String, button: CGRect)?
    let area: CGRect
    let screen: CGRect

    init(area: CGRect, screen: CGRect) {
        self.area = area
        self.screen = screen
    }

    var text: String {
        switch step {
        case .lost: "Go back to the last captured part"
        case .full: "Maximum height reached"
        case .added, .unchanged: grown ? "\(Int(size.width)) × \(Int(size.height)) px" : "Scroll down slowly"
        }
    }

    /// From the top left corner of the screen, as SwiftUI expects.
    func local(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX - screen.minX, y: screen.maxY - rect.maxY, width: rect.width, height: rect.height)
    }
}

private struct ScrollShade: View {
    @ObservedObject var status: ScrollStatus

    var body: some View {
        let area = status.local(status.area)
        ZStack(alignment: .topLeading) {
            Path { path in
                path.addRect(CGRect(origin: .zero, size: status.screen.size))
                path.addRect(area)
            }
            .fill(.black.opacity(0.36), style: FillStyle(eoFill: true))
            Rectangle().strokeBorder(Color.accentColor, lineWidth: 1)
                .frame(width: area.width + 2, height: area.height + 2).offset(x: area.minX - 1, y: area.minY - 1)
            Text(status.text).font(.system(size: 11, weight: .medium)).monospacedDigit()
                .foregroundStyle(.white).fixedSize().padding(.horizontal, 7).frame(height: 20)
                .background(status.step == .lost ? Color.orange : .accentColor, in: .rect(cornerRadius: 3))
                // Inside the area if there is no room above it.
                .offset(x: area.minX, y: area.minY >= 24 ? area.minY - 24 : area.minY + 4)
            if let preview = status.preview,
                let frame = previewFrame(status.size, beside: status.area, in: status.screen).map(status.local)
            {
                Image(decorative: preview, scale: 1).resizable().interpolation(.high)
                    .frame(width: frame.width, height: frame.height)
                    .overlay(Rectangle().strokeBorder(.primary.opacity(0.15)))
                    .offset(x: frame.minX, y: frame.minY)
            }
            if let hint = status.hint {
                let label = HintLabel(text: hint.text)
                let place = hintFrame(
                    NSHostingView(rootView: label).fittingSize, for: hint.button,
                    in: CGRect(origin: .zero, size: status.screen.size))
                label.offset(x: place.minX, y: place.minY)
            }
        }
        .frame(width: status.screen.width, height: status.screen.height, alignment: .topLeading)
        .ignoresSafeArea()
    }
}

private struct ScrollBar: View {
    static let size = CGSize(width: 76, height: 32)
    let end: (ScrollPanels.Outcome) -> Void

    var body: some View {
        CaptureBar(width: Self.size.width) {
            BarButton("xmark", help: "Cancel (Esc)", label: "Cancel", color: .red) { end(.cancelled) }
            BarButton("checkmark", help: "Done (Return)", label: "Done", color: .accentColor) { end(.done) }
        }
    }
}
