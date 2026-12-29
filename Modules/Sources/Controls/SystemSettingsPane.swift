import AppKit

/// A page of Privacy & Security in System Settings.
public enum SystemSettingsPane: String {
    case accessibility = "Privacy_Accessibility"
    case automation = "Privacy_Automation"
    case calendars = "Privacy_Calendars"
    case clipboard = "Privacy_Pasteboard"
    case filesAndFolders = "Privacy_FilesAndFolders"
    case screenRecording = "Privacy_ScreenCapture"

    @MainActor public func open() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?" + rawValue) else { return }
        NSWorkspace.shared.open(url)
    }
}
