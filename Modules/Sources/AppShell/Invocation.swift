import AppKit
import CommandAPI
import Controls

extension Invocation {
    /// The display with the pointer and the app in front, now.
    @MainActor public static func current() -> Invocation {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let id = screen?.displayID ?? CGMainDisplayID()
        return Invocation(display: id, frontPID: NSWorkspace.shared.frontmostApplication?.processIdentifier)
    }
}
