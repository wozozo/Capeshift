import CommandAPI
import SwiftUI

public enum SettingsPage: String, CaseIterable, Identifiable {
    case general = "General"
    case appearance = "Appearance"
    case commands = "Apps & Commands"
    case keyboard = "Keyboard"
    case mouse = "Mouse"
    case sync = "Sync"
    case search = "Search"
    case audio = "Audio"
    case windows = "Windows"
    case calendar = "Calendar"
    case browsers = "Browsers"
    case clipboard = "Clipboard"
    case colorPicker = "Color Picker"
    case snippets = "Snippets"
    case quicklinks = "Quicklinks"
    case assistant = "AI"

    static let main: [Self] = [.general, .appearance, .commands, .keyboard, .mouse, .sync]
    static let features: [Self] = [
        .search, .windows, .audio, .calendar, .browsers, .clipboard, .colorPicker, .snippets, .quicklinks, .assistant,
    ]

    public var id: Self { self }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .appearance: "circle.lefthalf.filled"
        case .commands: "command"
        case .keyboard: "keyboard.fill"
        case .mouse: "computermouse.fill"
        case .sync: "arrow.triangle.2.circlepath"
        case .search: "magnifyingglass"
        case .audio: "waveform"
        case .windows: "rectangle.split.2x1.fill"
        case .calendar: "calendar"
        case .browsers: "globe"
        case .clipboard: "list.clipboard.fill"
        case .colorPicker: "eyedropper"
        case .snippets: "text.quote"
        case .quicklinks: "link"
        case .assistant: "sparkles"
        }
    }

    /// Introduces a feature at the top of its page.
    var summary: String {
        switch self {
        case .general: "Manage launch at login and review app permissions."
        case .appearance: "Choose a theme and adjust the transparency of the command palette."
        case .commands: "Assign shortcuts to open apps and run commands."
        case .keyboard: "Remap keys and customize the F18 layer."
        case .mouse: "Customize mouse buttons, scrolling, and pointer speed."
        case .sync: "Sync settings across Macs and manage local backups."
        case .search: "Choose how the palette opens and searches the web."
        case .audio: "Choose speakers and a microphone, or switch both together."
        case .windows: "Arrange windows with a shortcut or from the palette."
        case .calendar: "See your next event and join meetings as they start."
        case .browsers: "Open each link in the right browser or Chrome profile."
        case .clipboard: "Find and reuse the text and images you copied."
        case .colorPicker: "Choose a format, then click a pixel on screen to copy its color. Press Esc to cancel."
        case .snippets: "Insert text you use often with a few keys."
        case .quicklinks: "Open saved links from the palette."
        case .assistant: "Translate and summarize text with an AI model."
        }
    }

    /// The names of the settings on the page, for the search.
    var settings: [String] {
        switch self {
        case .general: ["Launch at Login", "Screen Recording", "Accessibility", "Automation"]
        case .appearance: ["Theme", "Background Transparency"]
        case .commands: ["Assigned Only", "All Categories"]
        case .mouse: ["MX Master 4", "Buttons", "Wheel", "SmartShift", "Pointer", "Sensitivity", "Acceleration", "DPI",
            "Customize Scrolling", "Reverse Direction", "Smooth Scrolling", "Speed", "Low-Speed Boost",
            "Pointer Motion", "Custom Curve", "Mouse Sensor", "Review SteerMouse Setup"]
        case .keyboard: ["Enable Key Remapping", "Rules", "Enable F18 Layer", "Clean Keyboard", "Duration"]
        case .sync: ["Sync on This Mac", "Create Sync Folder", "Connect Existing Folder", "Local Backups", "Check Now", "Disconnect", "Restore", "Review Changes"]
        case .search: ["Input Mode on Open", "Web Search", "Default Engine", "Search Keywords"]
        case .audio: ["Output", "Input", "Linked Devices", "Audio Profiles", "Default Volume", "Push to Talk", "Push to Mute", "Microphone Mute", "Favorites", "Speak Device Changes", "Show Notifications",
            "Link Selection", "New Profile", "Hold Mode", "Change devices immediately",
            "Notify when other apps or macOS change devices", "Speak audio device changes"]
        case .windows: ["Enable Window Commands", "Assign Magnet Shortcuts"]
        case .calendar: ["Show Upcoming Events", "Show in Menu Bar"]
        case .browsers: ["Set as Default", "Open Links In", "Shown in Prompt", "Chrome Profiles", "Rules"]
        case .clipboard: ["Save Clipboard History", "Keep History For", "Excluded Apps", "Delete Entries"]
        case .colorPicker: ["HEX", "Lowercase HEX", "HEX Without #", "RGB", "HSL", "Display P3"]
        case .snippets: ["Expand Keywords Automatically", "Excluded Apps", "New Snippet", "Import"]
        case .quicklinks: ["New Quicklink", "Import"]
        case .assistant: 
            [
                "AI Commands for Selected Text", "API Key", "Check Connection", "Default Model",
                "New AI Command", "Web Search in Chats",
                "Read Pages with Raycast Companion",
            ]
        }
    }

    /// Other names the search finds the page by, such as those of earlier pages. It doesn't show them.
    private var formerNames: [String] {
        switch self {
        case .colorPicker: ["Pick Color", "Eyedropper", "スポイト", "採色", "カラーピッカー"]
        case .audio: ["Sound", "Speakers", "Headphones"]
        case .general: ["Privacy", "Permissions"]
        case .commands, .windows: ["Shortcuts"]
        case .keyboard: ["Key Remapping", "Key Layer"]
        case .assistant: ["Translate and Summarize Selected Text"]
        default: []
        }
    }

    static func matches(_ query: String, shortcuts: [SettingsMatch] = []) -> [SettingsMatch] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return [] }
        func found(_ name: String) -> Bool { name.localizedCaseInsensitiveContains(term) }
        let pages = (main + features).flatMap { page in
            (([page.rawValue] + page.formerNames).contains(where: found) ? [SettingsMatch(page: page, setting: nil)] : [])
                + page.settings.filter(found).map { SettingsMatch(page: page, setting: $0) }
        }
        return pages + shortcuts.filter { match in
            match.setting.map(found) == true || match.aliases.contains(where: found)
        }
    }
}

/// A page, or one setting on it, that matches a search.
public struct SettingsMatch: Identifiable, Hashable {
    let page: SettingsPage
    let setting: String?
    let target: String?
    let aliases: [String]
    public var id: Self { self }

    init(page: SettingsPage, setting: String?) {
        self.page = page
        self.setting = setting
        target = nil
        aliases = []
    }

    public init(shortcut: Candidate, isWindowCommand: Bool) {
        page = isWindowCommand ? .windows : .commands
        setting = shortcut.info.title
        target = shortcut.id
        aliases = shortcut.info.aliases
    }
}

struct SettingsIcon: View {
    let page: SettingsPage
    let size: CGFloat
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        // On the selected row, the symbol and its tile have to stand out from the accent color.
        // Elsewhere the tile is a fixed gray, because `.primary` fades into the translucent sidebar.
        let selected = prominence == .increased
        Image(systemName: page.symbol).font(.system(size: size * 0.54, weight: .medium))
            .foregroundStyle(selected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary.opacity(0.75)))
            .frame(width: size, height: size)
            .background(
                selected ? AnyShapeStyle(.white.opacity(0.2)) : AnyShapeStyle(Color.gray.opacity(0.27)),
                in: .rect(cornerRadius: size * 0.24)
            )
            .accessibilityHidden(true)
    }
}
