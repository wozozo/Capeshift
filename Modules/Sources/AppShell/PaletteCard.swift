import CommandAPI
import SwiftUI

/// A calculation with its input on the left and its result on the right.
struct PaletteCard: View {
    static let height: CGFloat = 124

    let card: Card
    let active: Bool

    var body: some View {
        HStack(spacing: 0) {
            side(Text(dimmed(card.input)), label: card.inputLabel)
            VStack(spacing: 6) {
                line
                Image(systemName: "arrow.right").font(.system(size: 14, weight: .semibold))
                if let note = card.note {
                    Text(note).font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).fixedSize()
                }
                line
            }
            // Only the arrow takes up width, so a note doesn’t push the two sides apart.
            .frame(width: 24)
            side(Text(card.result), label: card.resultLabel)
        }
        .frame(height: Self.height)
        .background(.primary.opacity(active ? 0.12 : 0.05), in: .rect(cornerRadius: 10))
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(card.input) = \(card.result)")
        .accessibilityAddTraits(active ? [.isButton, .isSelected] : .isButton)
    }

    private var line: some View { Rectangle().fill(.primary.opacity(0.15)).frame(width: 1) }

    private func side(_ text: Text, label: String) -> some View {
        VStack(spacing: 14) {
            text.font(.system(size: 26, weight: .bold)).lineLimit(1).minimumScaleFactor(0.4)
            Text(label).font(.system(size: 11)).lineLimit(1)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(.primary.opacity(0.1), in: .rect(cornerRadius: 5))
        }
        .padding(.horizontal, 44).padding(.top, 10).frame(maxWidth: .infinity)
    }

    /// Operators in a lighter color, so the numbers stand out.
    private func dimmed(_ input: String) -> AttributedString {
        input.reduce(into: AttributedString()) { result, character in
            var part = AttributedString(String(character))
            if "+-−*×/÷^%()".contains(character) { part.foregroundColor = .secondary }
            result += part
        }
    }
}
