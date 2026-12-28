import SwiftUI

/// The bar of buttons next to a selected area.
struct CaptureBar<Content: View>: View {
    let size: CGSize
    @ViewBuilder let content: Content

    var body: some View {
        HStack(spacing: 4) { content }
            .frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor), in: .capsule)
            .overlay(Capsule().strokeBorder(.primary.opacity(0.12)))
    }
}

struct BarButton: View {
    private let symbol: String
    private let title: String?
    private let help: String
    private let label: String
    private let color: Color
    private let action: () -> Void

    /// Pass a `label` for VoiceOver if there is no title.
    init(
        _ symbol: String, title: String? = nil, help: String, label: String = "", color: Color = .primary,
        action: @escaping () -> Void
    ) {
        self.symbol = symbol
        self.title = title
        self.help = help
        self.label = title ?? label
        self.color = color
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 14, weight: .semibold))
                if let title { Text(title).font(.system(size: 12, weight: .medium)) }
            }
            .foregroundStyle(color).padding(.horizontal, title == nil ? 0 : 8)
            .frame(minWidth: 32, minHeight: 28).contentShape(.rect)
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(label)
    }
}
