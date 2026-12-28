import CommandAPI
import ImageAccess
import SwiftUI

@MainActor public final class AnnotationEditor: NSObject, NSWindowDelegate {
    private struct Editing {
        let id: UUID
        let window: EditorPanel
        let session: AnnotationSession
        let canvas: AnnotationCanvas
        let continuation: CheckedContinuation<Value, Error>
    }

    /// These report their own failures and return whether they succeeded.
    public var copy: (Frame, Invocation) async -> Bool = { _, _ in false }
    public var save: (Frame, Invocation) async -> Bool = { _, _ in false }
    private var editing: Editing?

    public override init() {}

    /// Waits until the user finishes and returns the edited image.
    public var action: Action {
        Action(
            Descriptor("image.annotate", "Annotate", "pencil", input: .image, output: .image, visible: false)
        ) { value, context in
            try await self.edit(Frame.read(value), context)
        }
    }

    private func edit(_ frame: Frame, _ context: Invocation) async throws -> Value {
        try Task.checkCancellation()
        if let editing {
            editing.window.makeKeyAndOrderFront(nil)
            throw Failure.message("Finish the current edit first.")
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { open(frame, context, $0) }
        } onCancel: {
            Task { @MainActor in
                if self.editing?.id == context.executionID { self.end(.failure(CancellationError())) }
            }
        }
    }

    private func open(_ frame: Frame, _ context: Invocation, _ continuation: CheckedContinuation<Value, Error>) {
        let session = AnnotationSession(frame)
        let canvas = AnnotationCanvas(session)
        let window = EditorPanel(
            contentRect: CGRect(x: 0, y: 0, width: 720, height: 360),
            styleMask: [.titled, .closable, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        window.title = "Edit Image"
        // Stays above the thumbnail, which would otherwise cover Done.
        window.level = .floating
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.contentMinSize = CGSize(width: 720, height: 360)
        window.delegate = self
        let copy = { [weak self] in self?.finish { [weak self] in await self?.copy($0, context) ?? false } }
        let save = { [weak self] in self?.finish { [weak self] in await self?.save($0, context) ?? false } }
        let done = { [weak self] in self?.finish(nil) }
        let cancel = { [weak self] in self?.requestClose() }
        window.cancel = { cancel() }
        window.shortcut = { [weak canvas] key, shift in
            switch (key, shift) {
            case ("s", false): save()
            case ("\r", false): done()
            case ("z", _):
                shift ? canvas?.redo() : canvas?.undo()
            case ("c", false) where canvas?.textView == nil: copy()
            default: return false
            }
            return true
        }
        let host = NSHostingView(
            rootView: EditorView(
                session: session, canvas: canvas, cancel: { cancel() }, save: { save() }, copy: { copy() },
                done: { done() }))
        host.sizingOptions = []
        window.contentView = host
        place(window, for: frame.pointSize, on: context.display)
        editing = Editing(
            id: context.executionID, window: window, session: session, canvas: canvas, continuation: continuation)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(canvas)
    }

    private func place(_ window: NSWindow, for image: CGSize, on display: UInt32) {
        let screen =
            NSScreen.screens.first {
                ($0.deviceDescription[.init("NSScreenNumber")] as? UInt32) == display
            } ?? NSScreen.main
        guard let area = screen?.visibleFrame.insetBy(dx: 20, dy: 20) else { return }
        // Room for the margin around the image and the two bars.
        let content = CGSize(width: max(720, image.width + 32), height: max(360, image.height + 32 + EditorView.bars))
        let wanted = window.frameRect(forContentRect: CGRect(origin: .zero, size: content)).size
        let size = CGSize(width: min(wanted.width, area.width), height: min(wanted.height, area.height))
        window.setFrame(
            CGRect(
                x: (area.midX - size.width / 2).rounded(), y: (area.midY - size.height / 2).rounded(),
                width: size.width, height: size.height), display: false)
    }

    private func finish(_ send: ((Frame) async -> Bool)?) {
        guard let editing, editing.window.attachedSheet == nil else { return }
        Task {
            do {
                let result = try await editing.session.finish(send)
                guard self.editing?.id == editing.id else { return }
                // Saving moves the keyboard to its own panel.
                guard let result else { return editing.window.makeKeyAndOrderFront(nil) }
                end(.success(.image(result)))
            } catch {
                _ = await NSAlert(error: error).beginSheetModal(for: editing.window)
            }
        }
    }

    private func requestClose() {
        guard let editing, !editing.session.busy, editing.window.attachedSheet == nil else { return }
        guard editing.canvas.hasUnfinishedMark || !editing.session.history.marks.isEmpty else { return end(.failure(CancellationError())) }
        let alert = NSAlert()
        alert.messageText = "Discard your edits?"
        alert.addButton(withTitle: "Keep Editing")
        alert.addButton(withTitle: "Discard").hasDestructiveAction = true
        alert.beginSheetModal(for: editing.window) { [weak self] response in
            if response == .alertSecondButtonReturn { self?.end(.failure(CancellationError())) }
        }
    }

    private func end(_ result: Result<Value, Error>) {
        guard let editing else { return }
        self.editing = nil
        editing.window.orderOut(nil)
        editing.window.contentView = nil
        editing.continuation.resume(with: result)
    }

    public func windowShouldClose(_ sender: NSWindow) -> Bool {
        requestClose()
        return false
    }
}

private final class EditorPanel: NSPanel {
    var cancel: (() -> Void)?
    /// Receives keys pressed with Command and returns whether it used them.
    var shortcut: ((_ key: String, _ shift: Bool) -> Bool)?

    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { cancel?() }
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { cancelOperation(nil) } else { super.keyDown(with: event) }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        // Applying Command gives the Latin key even in Japanese input modes.
        if attachedSheet == nil, modifiers.subtracting(.shift) == .command,
            let key = event.characters(byApplyingModifiers: .command)?.lowercased(),
            shortcut?(key, modifiers.contains(.shift)) == true
        { return true }
        return super.performKeyEquivalent(with: event)
    }
}

private struct CanvasView: NSViewRepresentable {
    let canvas: AnnotationCanvas
    let image: CGSize
    func makeNSView(context: Context) -> CanvasScroller { CanvasScroller(canvas, image: image) }
    func updateNSView(_ view: CanvasScroller, context: Context) {}
}

private struct EditorView: View {
    /// The height of both bars.
    static let bars: CGFloat = 96

    @ObservedObject var session: AnnotationSession
    let canvas: AnnotationCanvas
    let cancel: () -> Void
    let save: () -> Void
    let copy: () -> Void
    let done: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(Tool.allCases, id: \.self) { tool in
                    choice(tool.help, selected: session.tool == tool, label: tool.title) {
                        session.tool = tool
                    } content: {
                        Image(systemName: tool.symbol)
                    }
                }
                Divider().frame(height: 20)
                Group {
                    ForEach(Ink.allCases, id: \.self) { ink in
                        choice(ink.title, selected: session.ink == ink, label: ink.title) {
                            session.ink = ink
                        } content: {
                            Circle().fill(Color(nsColor: ink.color)).frame(width: 14, height: 14)
                                .overlay(Circle().strokeBorder(.primary.opacity(0.3)))
                        }
                    }
                    Divider().frame(height: 20)
                    ForEach(Weight.allCases, id: \.self) { weight in
                        choice(weight.title, selected: session.weight == weight, label: weight.title) {
                            session.weight = weight
                        } content: {
                            Circle().frame(width: 4 + weight.line, height: 4 + weight.line)
                        }
                    }
                }
                .disabled(session.tool == .mosaic || session.tool == .blackOut)
                .opacity(session.tool == .mosaic || session.tool == .blackOut ? 0.4 : 1)
                Spacer()
                step("Undo", "arrow.uturn.backward", enabled: session.history.canUndo) { canvas.undo() }
                step("Redo", "arrow.uturn.forward", enabled: session.history.canRedo) { canvas.redo() }
            }
            .buttonStyle(.plain).padding(.horizontal, 12).frame(height: Self.bars / 2)
            Divider()
            CanvasView(canvas: canvas, image: session.frame.pointSize).background(Color(nsColor: .underPageBackgroundColor))
            Divider()
            HStack {
                Button("Cancel", action: cancel)
                Spacer()
                Button("Save…", action: save).help("Save as PNG (⌘S)")
                Button("Copy", action: copy).help("Copy Image (⌘C)")
                Button("Done", action: done).buttonStyle(.borderedProminent).help("Done (⌘Return)")
            }
            .padding(.horizontal, 12).frame(height: Self.bars / 2)
        }
        .disabled(session.busy)
    }

    private func choice(
        _ help: String, selected: Bool, label: String, action: @escaping () -> Void,
        @ViewBuilder content: () -> some View
    ) -> some View {
        Button(action: action) {
            content().frame(width: 28, height: 26)
                .background(selected ? Color.accentColor.opacity(0.28) : .clear, in: .rect(cornerRadius: 6))
                .contentShape(.rect)
        }
        .help(help).accessibilityLabel(label).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func step(
        _ title: String, _ symbol: String, enabled: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 28, height: 26).contentShape(.rect)
        }
        .disabled(!enabled).opacity(enabled ? 1 : 0.35).help(title).accessibilityLabel(title)
    }
}

private extension Tool {
    var title: String {
        switch self {
        case .pen: "Pen"
        case .arrow: "Arrow"
        case .rectangle: "Rectangle"
        case .text: "Text"
        case .mosaic: "Mosaic"
        case .blackOut: "Black Out"
        }
    }

    var help: String {
        self == .mosaic ? "Mosaic. Use Black Out for sensitive information." : title
    }

    var symbol: String {
        switch self {
        case .pen: "pencil.tip"
        case .arrow: "arrow.up.right"
        case .rectangle: "rectangle"
        case .text: "textformat"
        case .mosaic: "checkerboard.rectangle"
        case .blackOut: "rectangle.fill"
        }
    }
}

private extension Ink {
    var title: String {
        switch self {
        case .red: "Red"
        case .yellow: "Yellow"
        case .green: "Green"
        case .blue: "Blue"
        case .black: "Black"
        case .white: "White"
        }
    }
}

private extension Weight {
    var title: String {
        switch self {
        case .small: "Small"
        case .medium: "Medium"
        case .large: "Large"
        }
    }
}
