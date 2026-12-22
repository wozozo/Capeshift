import CommandAPI
import ImageAccess
import SwiftUI

@MainActor public final class OverlayController {
    private var panel: NSPanel?
    public var actions: [Descriptor] = []
    public var invoke: (Candidate, Invocation) -> Void = { _, _ in }
    public var showMore: (Value, Invocation) -> Void = { _, _ in }
    public init() {}

    public var action: Action {
        Action(Descriptor("overlay.show", "Preview", "photo", input: .image, visible: false)) { value, context in
            let frame = try Frame.read(value)
            try await self.present(frame, context)
            return .none
        }
    }

    public func close() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    private func present(_ frame: Frame, _ context: Invocation) throws {
        try Task.checkCancellation()
        close()
        let screen =
            NSScreen.screens.first {
                ($0.deviceDescription[.init("NSScreenNumber")] as? UInt32) == context.display
            } ?? NSScreen.main
        guard let area = screen?.visibleFrame else { return }
        let root = PreviewCard(
            frame: frame, actions: actions, close: { [weak self] in self?.close() },
            select: { [weak self] item in self?.invoke(Candidate(item, value: .image(frame)), context) },
            more: { [weak self] in self?.showMore(.image(frame), context) })
        let content = NSHostingView(rootView: root)
        let size = content.fittingSize
        let rect = NSRect(
            x: area.maxX - size.width - 22, y: area.minY + 22, width: size.width, height: size.height)
        let window = NSPanel(
            contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        window.level = .floating
        window.hidesOnDeactivate = false
        window.isMovableByWindowBackground = true
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.contentView = content
        window.orderFrontRegardless()
        panel = window
    }
}

private struct PreviewCard: View {
    let frame: Frame
    let actions: [Descriptor]
    let close: () -> Void
    let select: (Descriptor) -> Void
    let more: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            ZStack(alignment: .topTrailing) {
                Image(nsImage: frame.preview).resizable().scaledToFit().frame(width: 272, height: 158)
                    .background(.black.opacity(0.1)).clipShape(.rect(cornerRadius: 10))
                Button(action: close) {
                    Image(systemName: "xmark.circle.fill").font(.title2)
                        .symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.68))
                }
                .buttonStyle(.plain).padding(7).accessibilityLabel("Close")
            }
            HStack(spacing: 12) {
                Text("\(frame.pixels.width) × \(frame.pixels.height)").monospacedDigit()
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                ForEach(actions) { item in
                    Button {
                        select(item)
                    } label: {
                        Image(systemName: item.symbol).frame(width: 22, height: 24)
                    }
                    .help(item.title).accessibilityLabel(item.title)
                }
                Button(action: more) { Image(systemName: "ellipsis.circle") }
                    .help("Image Actions").accessibilityLabel("Image Actions")
            }.buttonStyle(.borderless).padding(.horizontal, 6)
        }
        .padding(10).background(.regularMaterial, in: .rect(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.primary.opacity(0.12)))
    }
}
