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

    private var tint: Color {
        switch symbol {
        case "viewfinder", "photo", "doc.text.magnifyingglass", "network": .blue
        case "text.viewfinder", "character.bubble": .teal
        case "pencil", "equal", "timer", "exclamationmark.triangle", "lock", "restart", "arrow.clockwise": .orange
        case "checkmark", "checkmark.circle.fill", "play", "waveform.path.ecg", "square.and.arrow.down", "eye": .green
        case "bubble.left.and.bubble.right", "text.line.3.summary", "square.stack.3d.up", "moon.zzz", "sparkles.tv": .purple
        case "speaker.wave.2", "speaker.plus", "speaker.minus", "mic", "mic.badge.plus",
            "playpause", "forward.end", "backward.end": .pink
        case "play.rectangle", "power", "stop.circle", "mic.slash", "speaker.slash",
            "trash.slash", "xmark.app", "xmark.rectangle", "rectangle.portrait.and.arrow.right": .red
        case "gearshape.2", "switch.2", "trash", "eject", "eye.slash": .gray
        default: .indigo
        }
    }

    var body: some View {
        if let page {
            SettingsIcon(page: page, size: size)
        } else {
            Image(systemName: symbol == "checkmark.circle.fill" ? "checkmark.circle" : symbol)
                .resizable().scaledToFit().fontWeight(.medium)
                .frame(width: size * 0.84, height: size * 0.84)
                .modifier(IconStyle(tint: tint, size: size))
        }
    }

    @MainActor private static var images: [String: NSImage] = [:]

    @MainActor static func menuImage(_ symbol: String) -> NSImage? {
        if let image = images[symbol] { return image }
        func render(_ scheme: ColorScheme) -> NSImage? {
            let icon = CommandIcon(symbol: symbol, size: 18).environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: icon)
            renderer.scale = 2
            return renderer.nsImage
        }

        // A menu can change appearance after its items have been installed.
        guard let light = render(.light), let dark = render(.dark) else { return nil }
        let image = NSImage(size: light.size, flipped: false) { rect in
            let appearance = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua])
            (appearance == .darkAqua ? dark : light).draw(in: rect)
            return true
        }
        images[symbol] = image
        return image
    }
}

struct SettingsIcon: View {
    let page: SettingsPage
    let size: CGFloat

    private var tint: Color {
        switch page {
        case .general, .mouse: .gray
        case .appearance, .assistant: .purple
        case .commands, .windows: .indigo
        case .keyboard, .search, .quicklinks: .teal
        case .sync, .browsers: .blue
        case .audio, .colorPicker: .pink
        case .calendar: .red
        case .clipboard: .orange
        case .snippets: .green
        }
    }

    var body: some View {
        Image(page.iconName, bundle: .module)
            .resizable()
            .modifier(IconStyle(tint: tint, size: size))
    }
}

private struct IconStyle: ViewModifier {
    let tint: Color
    let size: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.backgroundProminence) private var prominence

    func body(content: Content) -> some View {
        let selected = prominence == .increased
        content
            .foregroundStyle(selected ? Color.primary : tint)
            .brightness(selected ? 0 : (scheme == .dark ? 0.18 : -0.05))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
