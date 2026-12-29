import CommandAPI
import SwiftUI

/// Shows that text is being recognized and lets the user cancel it.
@MainActor public final class RecognitionPanel {
    private var panel: CancelPanel?

    public init() {}

    public func begin(cancel: @escaping () -> Void) throws {
        guard self.panel == nil else { throw Failure.message("Text recognition is already in progress.") }
        let content = NSHostingView(
            rootView: HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Recognizing text…").font(.system(size: 13, weight: .medium))
                Button("Cancel", action: cancel).controlSize(.small).keyboardShortcut(.cancelAction)
            }.padding(12).background(.regularMaterial, in: .rect(cornerRadius: 13)).fixedSize())
        guard let area = NSScreen.main?.visibleFrame else { throw Failure.invalid }
        let size = content.fittingSize
        let panel = CancelPanel(
            contentRect: CGRect(
                x: area.midX - size.width / 2, y: area.minY + 60,
                width: size.width, height: size.height),
            styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.cancel = cancel
        panel.contentView = content
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    public func end() {
        panel?.orderOut(nil)
        panel = nil
    }
}

private final class CancelPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    var cancel: (() -> Void)?
    override func cancelOperation(_ sender: Any?) { cancel?() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { cancelOperation(nil) } else { super.keyDown(with: event) }
    }
}
