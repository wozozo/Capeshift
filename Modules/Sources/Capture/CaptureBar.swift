import Controls
import ImageAccess
import SwiftUI

/// The bar of buttons next to a selected area.
struct CaptureBar<Content: View>: View {
    /// Fits the buttons if nil.
    var width: CGFloat?
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 4) { content }
            .padding(.horizontal, width == nil ? 8 : 0).frame(width: width, height: 32)
            .background(Color(nsColor: .windowBackgroundColor), in: .capsule)
            .overlay(Capsule().strokeBorder(.primary.opacity(0.12)))
    }
}

struct BarButton: View {
    private let symbol: String
    private let help: String
    private let label: String
    private let color: Color
    private let action: () -> Void

    /// VoiceOver reads the `label`.
    init(
        _ symbol: String, help: String, label: String, color: Color = .primary, action: @escaping () -> Void
    ) {
        self.symbol = symbol
        self.help = help
        self.label = label
        self.color = color
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .semibold))
                .foregroundStyle(color).frame(width: 32, height: 28).contentShape(.rect)
        }
        .buttonStyle(.plain).hint(help).accessibilityLabel(label)
    }
}

/// Tells what the button under the pointer does.
struct HintLabel: View {
    let text: String

    var body: some View {
        Text(text).font(.system(size: 12, weight: .medium)).foregroundStyle(.white).fixedSize()
            .padding(.horizontal, 8).frame(height: 24).background(.black.opacity(0.88), in: .rect(cornerRadius: 6))
    }
}

/// Below the button and centered on it, or above it if there is no room. `screen` counts down from the top.
func hintFrame(_ size: CGSize, for button: CGRect, in screen: CGRect) -> CGRect {
    let below = button.maxY + 8
    let y = below + size.height <= screen.maxY ? below : button.minY - 8 - size.height
    let x = min(max(button.midX - size.width / 2, screen.minX + 4), screen.maxX - 4 - size.width)
    return CGRect(origin: CGPoint(x: x, y: y), size: size)
}
