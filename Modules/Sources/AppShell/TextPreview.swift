import SwiftUI

/// Breaks very long lines, which the text view would otherwise lay out in one blocking pass.
func displayable(_ text: String) -> String {
    var result = ""
    var length = 0
    for character in text {
        if character.isNewline {
            length = 0
        } else if length == 2_000 {
            result.append("\n")
            length = 1
        } else {
            length += 1
        }
        result.append(character)
    }
    return result
}

/// SwiftUI text lays out everything at once, which stalls on long entries.
struct TextPreview: NSViewRepresentable {
    private let text: NSAttributedString
    private let inset: NSSize
    /// Whether the text can be selected. New text then continues the old one, so the place and the selection are kept.
    private let selectable: Bool

    init(text: String) {
        self.init(
            NSAttributedString(
                string: text, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor]),
            inset: NSSize(width: 10, height: 12), selectable: false)
    }

    init(_ text: NSAttributedString, inset: NSSize, selectable: Bool) {
        self.text = text
        self.inset = inset
        self.selectable = selectable
    }

    final class Coordinator { var shown: NSAttributedString? }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        // The end of the text stops above the floating buttons.
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets.bottom = PaletteBar.space
        if let view = scroll.documentView as? NSTextView {
            // Fast for long entries, but the height shrinks for a moment when the text changes, which moves the place.
            view.layoutManager?.allowsNonContiguousLayout = !selectable
            view.isEditable = false
            view.isSelectable = selectable
            // Copies the selection without its fonts and colors.
            view.isRichText = false
            view.drawsBackground = false
            view.textContainerInset = inset
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        // The view replaces fonts in its own copy, such as for Japanese, so that one always differs.
        guard let view = scroll.documentView as? NSTextView, context.coordinator.shown != text else { return }
        context.coordinator.shown = text
        let selection = view.selectedRange()
        view.textStorage?.setAttributedString(text)
        if selectable, NSMaxRange(selection) <= text.length {
            view.setSelectedRange(selection)
        } else {
            view.scroll(.zero)
        }
    }
}
