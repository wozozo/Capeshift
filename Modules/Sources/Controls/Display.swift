import AppKit

extension NSScreen {
    public var displayID: UInt32? { deviceDescription[.init("NSScreenNumber")] as? UInt32 }

    public static func display(_ id: UInt32) -> NSScreen? { screens.first { $0.displayID == id } }
}
