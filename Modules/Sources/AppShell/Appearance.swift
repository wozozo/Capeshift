import SwiftUI

/// The colors of Capeshift's windows.
public enum Appearance: String, CaseIterable {
    case light = "Light"
    case dark = "Dark"
    case auto = "Auto"

    static let key = "appearance"
    static let transparencyKey = "paletteTransparency"
    static let defaultTransparency = 0.5

    static func saved(in defaults: UserDefaults = .standard) -> Self {
        defaults.string(forKey: key).flatMap(Self.init) ?? .auto
    }

    @MainActor public static func applySaved() { saved().apply() }

    @MainActor func apply() { NSApp.appearance = name.flatMap(NSAppearance.init(named:)) }

    /// Without a name, the app follows macOS.
    var name: NSAppearance.Name? {
        switch self {
        case .light: .aqua
        case .dark: .darkAqua
        case .auto: nil
        }
    }
}

struct AppearanceSection: View {
    @AppStorage(Appearance.key) private var appearance = Appearance.auto
    @AppStorage(Appearance.transparencyKey) private var transparency = Appearance.defaultTransparency
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Section {
            Picker("Theme", selection: $appearance) {
                ForEach(Appearance.allCases, id: \.self) { Text($0.rawValue) }
            }
            .onChange(of: appearance) { appearance.apply() }
        }
        Section("Command Palette") {
            LabeledContent("Background Transparency") {
                HStack {
                    Slider(value: $transparency, in: 0...1, step: 0.05)
                        .accessibilityLabel("Background Transparency")
                    Text(transparency, format: .percent)
                        .monospacedDigit().frame(width: 48, alignment: .trailing)
                }
            }
            .disabled(reduceTransparency)
            if reduceTransparency {
                Text("The background stays opaque while Reduce Transparency is on in macOS Accessibility settings.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}
