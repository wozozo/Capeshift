import AppKit
import CommandAPI

@MainActor public final class ColorSampler {
    private var sampling = false

    public init() {}

    public func pick(_ format: PickFormat) async throws -> String {
        guard !sampling else { throw Failure.busy }
        sampling = true
        defer { sampling = false }
        try Task.checkCancellation()
        guard let color = await NSColorSampler().sample() else { throw CancellationError() }
        try Task.checkCancellation()
        return try format.string(color)
    }
}

/// Only share disabled picker formats. All other disabled commands belong to this Mac.
public struct PickerSettings: Codable, Equatable {
    private let disabled: [PickFormat]

    public init(disabled ids: Set<String>) {
        disabled = PickFormat.allCases.filter { ids.contains($0.rawValue) }
    }

    public func applying(to ids: Set<String>) -> Set<String> {
        ids.subtracting(PickFormat.allCases.map(\.rawValue)).union(disabled.map(\.rawValue))
    }
}

public enum PickFormat: String, CaseIterable, Codable, Sendable {
    case hex = "color.pick"
    case hexLower = "color.pick.hexLower"
    case hexBare = "color.pick.hexBare"
    case rgb = "color.pick.rgb"
    case hsl = "color.pick.hsl"
    case p3 = "color.pick.p3"

    public var info: Descriptor {
        let name = switch self {
        case .hex: "HEX"
        case .hexLower: "Lowercase HEX"
        case .hexBare: "HEX Without #"
        case .rgb: "RGB"
        case .hsl: "HSL"
        case .p3: "Display P3"
        }
        return Descriptor(
            rawValue, "Pick Color (\(name))", "eyedropper",
            aliases: self == .hex ? ["pick color", "color picker", "eyedropper", "スポイト", "採色"] : ["pick color \(name)"],
            group: "Color Picker")
    }

    func string(_ sample: NSColor) throws -> String {
        guard let color = sample.usingColorSpace(self == .p3 ? .displayP3 : .extendedSRGB) else {
            throw Failure.message("Couldn’t convert the sampled color.")
        }
        let channels = [color.redComponent, color.greenComponent, color.blueComponent].map { min(1, max(0, Double($0))) }
        let bytes = channels.map { Int(($0 * 255).rounded()) }
        switch self {
        case .hex, .hexLower, .hexBare:
            let hex = bytes.map { String(format: "%02X", $0) }.joined()
            if self == .hexBare { return hex }
            return "#" + (self == .hexLower ? hex.lowercased() : hex)
        case .rgb:
            return "rgb(\(bytes[0]), \(bytes[1]), \(bytes[2]))"
        case .p3:
            let values = channels.map { decimal($0, digits: 4) }.joined(separator: " ")
            return "color(display-p3 \(values))"
        case .hsl:
            let (r, g, b) = (channels[0], channels[1], channels[2])
            let high = max(r, g, b), low = min(r, g, b)
            let delta = high - low, lightness = (high + low) / 2
            var hue = 0.0, saturation = 0.0
            if delta > 0.000001 {
                saturation = delta / (1 - abs(2 * lightness - 1))
                if high == r { hue = (g - b) / delta }
                else if high == g { hue = (b - r) / delta + 2 }
                else { hue = (r - g) / delta + 4 }
                hue = (hue * 60 + 360).truncatingRemainder(dividingBy: 360)
            }
            let degrees = decimal(hue)
            return "hsl(\(degrees == "360" ? "0" : degrees), \(decimal(saturation * 100))%, \(decimal(lightness * 100))%)"
        }
    }

    private func decimal(_ value: Double, digits: Int = 2) -> String {
        value.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never).precision(.fractionLength(0...digits)))
    }
}
