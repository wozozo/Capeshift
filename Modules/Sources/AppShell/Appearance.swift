import SwiftUI

/// The colors of Capeshift's windows.
public enum Appearance: String, CaseIterable {
    case light = "Light"
    case dark = "Dark"
    case auto = "Auto"

    static let key = "appearance"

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
