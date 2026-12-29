import SwiftUI

struct CommandIcon: View {
    let symbol: String
    let size: CGFloat

    private var tint: Color {
        switch symbol {
        case "viewfinder", "photo", "doc.text.magnifyingglass", "network", "globe", "arrow.triangle.2.circlepath": .blue
        case "text.viewfinder", "magnifyingglass", "character.bubble", "link", "keyboard", "keyboard.fill": .teal
        case "list.clipboard", "list.clipboard.fill", "pencil", "equal", "timer", "exclamationmark.triangle",
            "lock", "restart", "arrow.clockwise": .orange
        case "text.quote", "checkmark", "checkmark.circle.fill", "play", "waveform.path.ecg",
            "square.and.arrow.down", "eye": .green
        case "sparkles", "bubble.left.and.bubble.right", "text.line.3.summary",
            "square.stack.3d.up", "moon.zzz", "sparkles.tv": .purple
        case "waveform", "speaker.wave.2", "speaker.plus", "speaker.minus",
            "mic", "mic.badge.plus", "playpause", "forward.end", "backward.end": .pink
        case "calendar", "play.rectangle", "power", "stop.circle", "mic.slash", "speaker.slash",
            "trash.slash", "xmark.app", "xmark.rectangle", "rectangle.portrait.and.arrow.right": .red
        case "gearshape", "gearshape.fill", "gearshape.2", "slider.horizontal.3", "computermouse.fill",
            "trash", "eject", "eye.slash", "circle.lefthalf.filled": Color(red: 0.38, green: 0.46, blue: 0.57)
        default: .indigo
        }
    }

    var body: some View {
        let tile = RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)

        Image(systemName: symbol)
            .resizable().scaledToFit().fontWeight(.semibold)
            .foregroundStyle(.white)
            .frame(width: size * 0.68, height: size * 0.64)
            .frame(width: size, height: size)
            .background {
                if symbol == "eyedropper" {
                    tile.fill(LinearGradient(
                        colors: [.pink, .purple, .blue], startPoint: .topLeading, endPoint: .bottomTrailing))
                } else {
                    tile.fill(tint.gradient).brightness(-0.07)
                }
            }
            .overlay(tile.strokeBorder(.black.opacity(0.09), lineWidth: 0.5))
            .accessibilityHidden(true)
    }

    @MainActor private static var images: [String: NSImage] = [:]

    @MainActor static func menuImage(_ symbol: String) -> NSImage? {
        if let image = images[symbol] { return image }
        let renderer = ImageRenderer(content: CommandIcon(symbol: symbol, size: 18))
        renderer.scale = 2
        let image = renderer.nsImage
        images[symbol] = image
        return image
    }
}
