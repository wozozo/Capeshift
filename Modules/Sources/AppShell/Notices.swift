import SwiftUI

/// Decides which notices have to wait, and keeps them until the current one is over.
struct NoticeQueue {
    enum Shown { case nothing, message, error, layer }

    private(set) var shown = Shown.nothing
    private var waiting = [String]()

    /// Replaces what is shown now.
    mutating func show(_ next: Shown) { shown = next }

    /// Keeps the message for later if it would hide an error or the keys of the layer. Returns whether it did.
    mutating func postpone(_ message: String) -> Bool {
        guard shown == .error || shown == .layer else { return false }
        if waiting.last != message { waiting.append(message) }
        return true
    }

    /// Returns the messages that waited, to show them next.
    mutating func ended() -> String? {
        shown = .nothing
        defer { waiting = [] }
        return waiting.isEmpty ? nil : waiting.joined(separator: "\n")
    }
}

/// Short messages at the bottom of the screen.
@MainActor public final class Notices {
    private var queue = NoticeQueue()
    private var panel: NSPanel?
    private var timeout: Task<Void, Never>?

    public init() {}

    public func show(_ message: String, error: Bool = false) {
        present(message, error ? .error : .message)
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(error ? 4 : 1.5))
            if !Task.isCancelled { self?.end() }
        }
    }

    /// Shows the message after an error or the keys of the layer, instead of hiding them.
    public func showLater(_ message: String) {
        if !queue.postpone(message) { show(message) }
    }

    /// Shows the keys of the layer until it ends.
    public func layerHint(_ visible: Bool) {
        if visible {
            present("F18    ·    S   Capture Area      T   Copy Text", .layer)
        } else if queue.shown == .layer {
            end()
        }
    }

    private func end() {
        panel?.orderOut(nil)
        panel = nil
        if let next = queue.ended() { show(next) }
    }

    private func present(_ message: String, _ kind: NoticeQueue.Shown) {
        queue.show(kind)
        timeout?.cancel()
        panel?.orderOut(nil)
        let symbol = switch kind {
        case .layer: "keyboard"
        case .error: "exclamationmark.circle"
        case .message, .nothing: "checkmark.circle"
        }
        let content = NSHostingView(rootView: Notice(message, symbol: symbol))
        guard let area = NSScreen.main?.visibleFrame else { return }
        let size = content.fittingSize
        let window = NSPanel(
            contentRect: CGRect(
                x: area.midX - size.width / 2, y: area.minY + 60,
                width: size.width, height: size.height), styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.level = .popUpMenu
        window.hidesOnDeactivate = false
        window.contentView = content
        window.orderFrontRegardless()
        panel = window
    }
}

struct Notice: View {
    private let message: String
    private let symbol: String

    init(_ message: String, symbol: String) {
        self.message = message
        self.symbol = symbol
    }

    var body: some View {
        Wrapping(width: 520) { Label(message, systemImage: symbol).font(.system(size: 13, weight: .medium)) }
            .padding(.horizontal, 18).padding(.vertical, 12)
            .background(.regularMaterial, in: .rect(cornerRadius: 13)).fixedSize()
    }
}

/// Takes the natural size of its content, but wraps text at the width.
private struct Wrapping: Layout {
    let width: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let size = content.sizeThatFits(.unspecified)
        return size.width <= width ? size : content.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}
