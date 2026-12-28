import SwiftUI

/// What a key does in the composer.
enum ComposerKey {
    case send, newline, other

    init(_ command: Selector, shift: Bool, composing: Bool) {
        // Return also confirms a conversion, such as from kana to kanji.
        if command != #selector(NSResponder.insertNewline(_:)) || composing {
            self = .other
        } else {
            self = shift ? .newline : .send
        }
    }
}

/// A text field for a message. It grows up to eight lines.
struct Composer: NSViewRepresentable {
    @Binding var text: String
    /// Takes the keyboard each time this changes.
    let focus: Int
    let send: () -> Void

    private static let font = NSFont.preferredFont(forTextStyle: .body)
    private static let inset = NSSize(width: 4, height: 7)

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: Composer
        var focus: Int?
        let undo = UndoManager()

        init(_ parent: Composer) { self.parent = parent }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textDidChange(_ notification: Notification) {
            if let view = notification.object as? NSTextView { parent.text = view.string }
        }

        func textView(_ view: NSTextView, doCommandBy command: Selector) -> Bool {
            let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
            switch ComposerKey(command, shift: shift, composing: view.hasMarkedText()) {
            case .send: parent.send()
            case .newline: view.insertNewlineIgnoringFieldEditor(nil)
            case .other: return false
            }
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        if let view = scroll.documentView as? NSTextView {
            view.delegate = context.coordinator
            view.font = Self.font
            view.isRichText = false
            view.allowsUndo = true
            view.drawsBackground = false
            view.textContainerInset = Self.inset
            view.setAccessibilityLabel("Message")
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let view = scroll.documentView as? NSTextView else { return }
        // Replacing the text would end a conversion.
        if view.string != text, !view.hasMarkedText() {
            view.string = text
            // Undo would bring back the text of another chat.
            context.coordinator.undo.removeAllActions()
        }
        guard context.coordinator.focus != focus else { return }
        context.coordinator.focus = focus
        // The view isn’t in the window yet the first time.
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        let line = NSLayoutManager().defaultLineHeight(for: Self.font)
        let content = messageHeight(
            NSAttributedString(string: text, attributes: [.font: Self.font]), width: width - Self.inset.width * 2)
        return CGSize(width: width, height: min(max(content, line), line * 8) + Self.inset.height * 2)
    }
}

/// How high the text is when it wraps at the width.
@MainActor func messageHeight(_ text: NSAttributedString, width: CGFloat) -> CGFloat {
    let storage = NSTextStorage(attributedString: text)
    let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
    let layout = NSLayoutManager()
    layout.addTextContainer(container)
    storage.addLayoutManager(layout)
    layout.ensureLayout(for: container)
    return ceil(max(layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY))
}

/// Text that can be selected across paragraphs, as high as its content.
struct MessageText: NSViewRepresentable {
    let text: NSAttributedString

    final class Coordinator { var shown: NSAttributedString? }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSTextView {
        let view = NSTextView()
        view.isEditable = false
        // Copies the selection without its fonts and colors.
        view.isRichText = false
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.textContainer?.widthTracksTextView = true
        return view
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        // The view replaces fonts in its own copy, so that one always differs.
        guard context.coordinator.shown != text else { return }
        context.coordinator.shown = text
        let selection = view.selectedRange()
        view.textStorage?.setAttributedString(text)
        if NSMaxRange(selection) <= text.length { view.setSelectedRange(selection) }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        return CGSize(width: width, height: messageHeight(text, width: width))
    }
}

/// Long text in a scroll view of its own, which lays out only what is visible.
struct SourceText: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        if let view = scroll.documentView as? NSTextView {
            view.layoutManager?.allowsNonContiguousLayout = true
            view.isEditable = false
            view.isRichText = false
            view.drawsBackground = false
            view.textContainerInset = NSSize(width: 4, height: 6)
            view.font = .preferredFont(forTextStyle: .callout)
            view.textColor = .secondaryLabelColor
            view.string = text
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {}
}
