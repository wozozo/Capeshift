import SwiftUI

struct CommandIcon: View {
    let symbol: String
    let size: CGFloat

    private var page: SettingsPage? {
        switch symbol {
        case "gearshape", "slider.horizontal.3": .general
        case "command": .commands
        case "keyboard", "keyboard.fill": .keyboard
        case "computermouse.fill": .mouse
        case "arrow.triangle.2.circlepath": .sync
        case "magnifyingglass": .search
        case "macwindow": .windows
        case "waveform": .audio
        case "calendar": .calendar
        case "globe": .browsers
        case "list.clipboard", "list.clipboard.fill": .clipboard
        case "eyedropper": .colorPicker
        case "text.quote": .snippets
        case "link": .quicklinks
        case "sparkles": .assistant
        default: nil
        }
    }

    private var artwork: String? {
        switch symbol {
        case "bubble.left.and.bubble.right": "CommandChat"
        case "text.line.3.summary": "CommandSummarize"
        case "doc.text.magnifyingglass": "CommandSummarizePage"
        case "play.rectangle": "CommandSummarizeVideo"
        case "character.bubble": "CommandTranslate"
        case "viewfinder": "CommandCapture"
        case "text.viewfinder": "CommandCopyText"
        case "rectangle.on.rectangle": "CommandCopyArea"
        default: nil
        }
    }

    private var color: TileColor {
        switch symbol {
        case "text.viewfinder", "character.bubble", "network": .teal
        case "pencil", "equal", "timer", "exclamationmark.triangle", "restart", "arrow.clockwise",
            "text.line.3.summary": .orange
        case "checkmark", "checkmark.circle.fill", "play", "waveform.path.ecg", "square.and.arrow.down", "eye": .green
        case "speaker.wave.2", "speaker.plus", "speaker.minus", "headphones", "mic", "mic.badge.plus",
            "playpause", "forward.end", "backward.end": .pink
        case "play.rectangle", "power", "stop.circle", "mic.slash", "speaker.slash", "trash",
            "trash.slash", "xmark.app", "xmark.rectangle", "rectangle.portrait.and.arrow.right": .red
        case "bubble.left.and.bubble.right", "square.stack.3d.up", "moon.zzz", "sparkles.tv", "lock": .black
        case "gearshape.2", "switch.2", "eject", "eye.slash", "clock", "doc.text": .graphite
        default: .blue
        }
    }

    var body: some View {
        if let page {
            SettingsIcon(page: page, size: size)
        } else {
            IconTile(color: color, size: size) {
                if let artwork {
                    Image(artwork, bundle: .module).resizable()
                } else {
                    TileSymbol(name: symbol == "sparkles.tv" ? "tv" : symbol, color: color, size: size)
                }
            }
        }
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

struct SettingsIcon: View {
    let page: SettingsPage
    let size: CGFloat

    private var color: TileColor {
        switch page {
        case .general, .mouse: .graphite
        case .appearance, .colorPicker, .assistant: .black
        case .commands, .calendar: .red
        case .keyboard, .search, .windows, .quicklinks: .blue
        case .sync, .snippets: .green
        case .audio: .pink
        case .clipboard: .orange
        case .browsers: .teal
        }
    }

    var body: some View {
        IconTile(color: color, size: size) { Image(page.iconName, bundle: .module).resizable() }
    }
}

private enum TileColor {
    case blue, teal, orange, green, pink, red, graphite, black

    var gradient: Gradient {
        switch self {
        case .blue: gradient(0x3B9BFF, 0x0A66F5)
        case .teal: gradient(0x14BDD4, 0x008CAB)
        case .orange: gradient(0xFF9F1C, 0xF26B00)
        case .green: gradient(0x2FC558, 0x0E9A3A)
        case .pink: gradient(0xFF4F87, 0xE3175A)
        case .red: gradient(0xFF5B4D, 0xE0231C)
        case .graphite: gradient(0x7B8089, 0x4A4E56)
        case .black: gradient(0x45464A, 0x1B1B1E)
        }
    }

    /// The second color of a symbol.
    var accent: Color {
        switch self {
        case .blue: color(0xA6D6FF)
        case .teal, .green, .pink: color(0xFFE15A)
        case .orange: color(0x7A3206)
        case .red: color(0xFFD54A)
        case .graphite: color(0xFFB626)
        case .black: color(0x3B9BFF)
        }
    }

    private func gradient(_ top: Int, _ bottom: Int) -> Gradient {
        Gradient(colors: [color(top), color(bottom)])
    }

    private func color(_ hex: Int) -> Color {
        Color(.sRGB, red: Double(hex >> 16) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
}

/// A colored tile that looks the same in light and dark and on selected rows.
private struct IconTile<Content: View>: View {
    let color: TileColor
    let size: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
        content
            .frame(width: size, height: size)
            .background(LinearGradient(gradient: color.gradient, startPoint: .top, endPoint: .bottom), in: shape)
            // Keeps dark tiles visible on dark backgrounds.
            .overlay(shape.strokeBorder(.white.opacity(0.16), lineWidth: size / 40))
            .accessibilityHidden(true)
    }
}

private struct TileSymbol: View {
    let name: String
    let color: TileColor
    let size: CGFloat

    /// These draw a mark on a filled shape, so the shape stays white and the tile shows through the mark.
    private var hasMark: Bool {
        ["checkmark.circle.fill", "xmark.app", "xmark.rectangle", "exclamationmark.triangle", "stop.circle",
            "square.and.arrow.down", "rectangle.portrait.and.arrow.right"].contains(name)
    }

    var body: some View {
        Image(systemName: name)
            .resizable().scaledToFit().symbolVariant(.fill).fontWeight(.semibold)
            .symbolRenderingMode(hasMark ? .monochrome : .palette)
            .foregroundStyle(.white, color.accent)
            .frame(width: size * 0.66, height: size * 0.6)
    }
}
