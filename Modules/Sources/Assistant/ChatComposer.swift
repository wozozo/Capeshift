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

/// What a key does while a question waits for the user.
enum AnswerKey: Equatable {
    /// The place of an option, from 0.
    case option(Int)
    case up, down, answer, dismiss

    /// Nil leaves the key to the text field.
    init?(
        keyCode: UInt16, characters: String?, modifiers: NSEvent.ModifierFlags, empty: Bool, composing: Bool, options: Int
    ) {
        guard !composing, modifiers.isDisjoint(with: [.command, .control, .option, .shift]) else { return nil }
        switch keyCode {
        case 36, 76: self = .answer
        case 53: self = .dismiss
        case 126 where empty: self = .up
        case 125 where empty: self = .down
        default:
            guard empty, let number = characters.flatMap({ Int($0) }), (1...max(options, 1)).contains(number), options > 0
            else { return nil }
            self = .option(number - 1)
        }
    }
}

/// Whether the composer may take the keyboard without interrupting someone who types elsewhere.
@MainActor func mayTakeKeyboard(from responder: NSResponder?) -> Bool {
    guard let text = responder as? NSTextView else { return true }
    return !text.isEditable || text is ComposerField
}

final class ComposerField: NSTextView {
    /// Returns whether it used the key. Input methods would take digits, so this comes before them.
    var handleKey: ((NSEvent) -> Bool)?

    override func keyDown(with event: NSEvent) {
        if handleKey?(event) != true { super.keyDown(with: event) }
    }

    override func unmarkText() {
        super.unmarkText()
        delegate?.textDidChange?(Notification(name: NSText.didChangeNotification, object: self))
    }

    /// The view reports only confirmed text. The rest belongs to the message too, so that sending or changing the chat
    /// doesn’t lose it.
    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        delegate?.textDidChange?(Notification(name: NSText.didChangeNotification, object: self))
    }
}

/// A text field for a message. It grows up to eight lines.
struct Composer: NSViewRepresentable {
    @Binding var text: String
    /// Takes the keyboard each time this changes.
    let focus: Int
    var scale: CGFloat = 1
    /// Whether text is being converted, such as from kana to kanji.
    var composing: Binding<Bool> = .constant(false)
    /// How many options the question has that the user is answering.
    var options = 0
    /// Nil unless the user is answering a question.
    var answerKey: ((AnswerKey) -> Void)?
    let send: () -> Void

    private var font: NSFont { .systemFont(ofSize: 13 * scale) }
    private static let inset = NSSize(width: 4, height: 7)

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: Composer
        var focus: Int?
        let undo = UndoManager()

        init(_ parent: Composer) { self.parent = parent }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            parent.text = view.string
            if parent.composing.wrappedValue != view.hasMarkedText() { parent.composing.wrappedValue = view.hasMarkedText() }
        }

        func handle(_ event: NSEvent, in view: NSTextView) -> Bool {
            guard let answer = parent.answerKey,
                let key = AnswerKey(
                    keyCode: event.keyCode, characters: event.characters, modifiers: event.modifierFlags,
                    empty: view.string.isEmpty, composing: view.hasMarkedText(), options: parent.options)
            else { return false }
            answer(key)
            return true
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
        let scroll = ComposerField.scrollableTextView()
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        if let view = scroll.documentView as? ComposerField {
            view.delegate = context.coordinator
            view.handleKey = { [weak view, coordinator = context.coordinator] event in
                view.map { coordinator.handle(event, in: $0) } ?? false
            }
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
        if view.font != font { view.font = font }
        // The message was sent, or another chat was chosen.
        if view.string != text {
            if view.hasMarkedText() { view.inputContext?.discardMarkedText() }
            view.string = text
            // State can’t change during an update.
            if composing.wrappedValue { DispatchQueue.main.async { [composing] in composing.wrappedValue = view.hasMarkedText() } }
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
        let line = NSLayoutManager().defaultLineHeight(for: font)
        let content = messageHeight(
            NSAttributedString(string: text, attributes: [.font: font]), width: width - Self.inset.width * 2)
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

/// Rounds the background of code within a line.
private final class CodeLayoutManager: NSLayoutManager {
    override func fillBackgroundRectArray(
        _ rects: UnsafePointer<NSRect>, count: Int, forCharacterRange range: NSRange, color: NSColor
    ) {
        // The selection is drawn here too.
        guard color == textStorage?.attribute(.backgroundColor, at: range.location, effectiveRange: nil) as? NSColor,
            let font = textStorage?.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
        else { return super.fillBackgroundRectArray(rects, count: count, forCharacterRange: range, color: color) }
        guard let container = textContainers.first, let origin = firstTextView?.textContainerOrigin else { return }
        let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        // Half of the space that may follow the code is padding.
        let space = textStorage?.attribute(.kern, at: NSMaxRange(range) - 1, effectiveRange: nil) as? CGFloat ?? 0
        enumerateLineFragments(forGlyphRange: glyphs) { _, _, _, line, _ in
            let part = NSIntersectionRange(line, glyphs)
            let code = self.boundingRect(forGlyphRange: part, in: container)
            // Without the space between lines.
            let height = min(code.height, self.defaultLineHeight(for: font) + 2)
            let trailing = space > 0 && NSMaxRange(part) == NSMaxRange(glyphs) ? -space / 2 : 3
            let box = CGRect(
                x: origin.x + code.minX - 3, y: origin.y + code.minY, width: code.width + 3 + trailing, height: height)
            NSBezierPath(roundedRect: box, xRadius: height / 4, yRadius: height / 4).fill()
        }
    }
}

/// Text that can be selected across paragraphs, as high as its content.
struct MessageText: NSViewRepresentable {
    let text: NSAttributedString

    final class Coordinator { var shown: NSAttributedString? }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSTextView {
        let view = NSTextView(usingTextLayoutManager: false)
        view.textContainer?.replaceLayoutManager(CodeLayoutManager())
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
    let scale: CGFloat

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        if let view = scroll.documentView as? NSTextView {
            view.layoutManager?.allowsNonContiguousLayout = true
            view.isEditable = false
            view.isRichText = false
            view.drawsBackground = false
            view.textContainerInset = NSSize(width: 4, height: 6)
            view.textColor = .secondaryLabelColor
            view.string = text
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        let font = NSFont.systemFont(ofSize: 12 * scale)
        if view.font != font { view.font = font }
    }
}
