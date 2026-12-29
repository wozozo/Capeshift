import CommandAPI
import Foundation

enum SystemCommand: String, CaseIterable {
    case missionControl
    case appearance, sleep, sleepDisplays, screenSaver, lock, restart, shutDown, logOut
    case mute, volumeUp, volumeDown, volume0, volume25, volume50, volume75, volume100
    case playPause, nextTrack, previousTrack
    case openTrash, emptyTrash, ejectDisks
    case hideOthers, showHidden, quitAll, quitOthers, restartFrontmost

    var info: Descriptor {
        switch self {
        case .missionControl: describe("Mission Control", "rectangle.3.group")
        case .appearance:
            describe("Toggle Appearance", "circle.lefthalf.filled", ["dark mode", "light mode", "theme"])
        case .sleep: describe("Sleep", "moon.zzz")
        case .sleepDisplays: describe("Sleep Displays", "display", ["screen off", "monitor"])
        case .screenSaver: describe("Start Screen Saver", "sparkles.tv")
        case .lock: describe("Lock Screen", "lock")
        case .restart:
            describe("Restart", "restart", ["reboot"], confirm: ("Restart your Mac?", "Restart"))
        case .shutDown:
            describe("Shut Down", "power", ["power off"], confirm: ("Shut down your Mac?", "Shut Down"))
        case .logOut:
            describe(
                "Log Out", "rectangle.portrait.and.arrow.right", ["sign out"],
                confirm: ("Log out of your Mac?", "Log Out"))
        case .mute: describe("Toggle Output Mute", "speaker.slash", ["toggle mute", "unmute", "sound"])
        case .volumeUp: describe("Volume Up", "speaker.plus", ["sound", "louder"])
        case .volumeDown: describe("Volume Down", "speaker.minus", ["sound", "quieter"])
        case .volume0: volume(0)
        case .volume25: volume(25)
        case .volume50: volume(50)
        case .volume75: volume(75)
        case .volume100: volume(100)
        case .playPause: describe("Play / Pause", "playpause", ["play", "pause", "music"])
        case .nextTrack: describe("Next Track", "forward.end", ["skip", "music"])
        case .previousTrack: describe("Previous Track", "backward.end", ["music"])
        case .openTrash: describe("Open Trash", "trash", ["trash", "bin"])
        case .emptyTrash:
            describe(
                "Empty Trash", "trash.slash", ["bin"], completion: "Trash emptied",
                confirm: ("Empty the Trash? This can’t be undone.", "Empty Trash"))
        case .ejectDisks: describe("Eject All Disks", "eject", ["unmount"], completion: "Disks ejected")
        case .hideOthers: describe("Hide Other Apps", "eye.slash")
        case .showHidden: describe("Show Hidden Apps", "eye", ["unhide"])
        case .quitAll: describe("Quit All Apps", "xmark.app", confirm: ("Quit all apps?", "Quit All"))
        case .quitOthers:
            describe(
                "Quit Other Apps", "xmark.rectangle",
                confirm: ("Quit all apps except the one in front?", "Quit Others"))
        case .restartFrontmost: describe("Restart Frontmost App", "arrow.clockwise", ["relaunch"])
        }
    }

    private var group: String {
        switch self {
        case .mute, .volumeUp, .volumeDown, .volume0, .volume25, .volume50, .volume75, .volume100,
            .playPause, .nextTrack, .previousTrack: "Audio"
        default: "System"
        }
    }

    private var startsSection: Bool {
        switch self {
        case .missionControl, .playPause, .openTrash, .hideOthers: true
        default: false
        }
    }

    private func describe(
        _ title: String, _ symbol: String, _ aliases: [String] = [], completion: String? = nil,
        confirm: (message: String, action: String)? = nil
    ) -> Descriptor {
        Descriptor(
            "system." + rawValue, title, symbol, aliases: aliases, completion: completion, group: group,
            startsSection: startsSection,
            confirmation: confirm.map { Confirmation(message: $0.message, action: $0.action) })
    }

    private func volume(_ percent: Int) -> Descriptor {
        describe("Set Volume to \(percent)%", "speaker.wave.2", ["volume \(percent)", "sound"])
    }
}

struct RunningApp: Equatable {
    let pid: Int32
    let bundleID: String?
    /// Whether the app appears in the Dock.
    let regular: Bool
}

func quitTargets(_ apps: [RunningApp], own: Int32, keeping front: Int32?) -> [Int32] {
    apps.filter { $0.regular && $0.bundleID != "com.apple.finder" && $0.pid != own && $0.pid != front }.map(\.pid)
}

/// Moves to the nearest sixteenth, like the volume keys.
func steppedVolume(_ volume: Float, by steps: Int) -> Float {
    min(max((volume * 16).rounded() + Float(steps), 0), 16) / 16
}

/// Disk images don’t report whether they are internal. A card in a built-in slot is internal but removable.
func isEjectable(internal: Bool?, removable: Bool, local: Bool?) -> Bool {
    local == true && (`internal` != true || removable)
}

func scriptError(_ output: String) -> Error {
    if output.contains("(-128)") { return CancellationError() }
    return output.contains("(-1743)") ? Failure.automation : Failure.message("macOS couldn’t complete this action.")
}
