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
        .buttonStyle(.plain).help(help).accessibilityLabel(label)
    }
}
