import SwiftUI

struct ColorSwatch: View {
    let color: Color
    let radius: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: radius).fill(color)
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(.primary.opacity(0.25)))
            .accessibilityHidden(true)
    }
}

/// Only recognize a complete color, never a fragment of a clipboard entry.
func clipboardColor(_ text: String) -> Color? {
    guard text.utf8.count <= 64 else { return nil }
    if text.utf8.count == 6 || text.utf8.count == 7 {
        let hex = text.hasPrefix("#") ? text.dropFirst() : text[...]
        guard hex.utf8.count == 6, hex.allSatisfy(\.isHexDigit), let value = Int(hex, radix: 16) else { return nil }
        return Color(.sRGB, red: Double(value >> 16) / 255, green: Double(value >> 8 & 255) / 255,
                     blue: Double(value & 255) / 255)
    }
    if text.hasPrefix("rgb("),
        let match = text.wholeMatch(of: #/rgb\(([0-9]{1,3}), ([0-9]{1,3}), ([0-9]{1,3})\)/#),
        let r = Double(match.1), let g = Double(match.2), let b = Double(match.3), max(r, g, b) <= 255 {
        return Color(.sRGB, red: r / 255, green: g / 255, blue: b / 255)
    }
    if text.hasPrefix("color("),
        let match = text.wholeMatch(of: #/color\(display-p3 ([01](?:\.[0-9]{1,4})?) ([01](?:\.[0-9]{1,4})?) ([01](?:\.[0-9]{1,4})?)\)/#),
        let r = Double(match.1), let g = Double(match.2), let b = Double(match.3), max(r, g, b) <= 1 {
        return Color(.displayP3, red: r, green: g, blue: b)
    }
    if text.hasPrefix("hsl("),
        let match = text.wholeMatch(of: #/hsl\(([0-9]{1,3}(?:\.[0-9]{1,2})?), ([0-9]{1,3}(?:\.[0-9]{1,2})?)%, ([0-9]{1,3}(?:\.[0-9]{1,2})?)%\)/#),
        let h = Double(match.1), let s = Double(match.2), let l = Double(match.3), h < 360, max(s, l) <= 100 {
        let lightness = l / 100
        let amplitude = s / 100 * min(lightness, 1 - lightness)
        func channel(_ offset: Double) -> Double {
            let k = (offset + h / 30).truncatingRemainder(dividingBy: 12)
            return lightness - amplitude * max(-1, min(k - 3, 9 - k, 1))
        }
        return Color(.sRGB, red: channel(0), green: channel(8), blue: channel(4))
    }
    return nil
}
