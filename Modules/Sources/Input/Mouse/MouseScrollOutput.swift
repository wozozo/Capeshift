import CoreGraphics
import Foundation
import IOKit.hidsystem

/// Turns the movement of the wheels into scroll events.
enum MouseScrollOutput {
    /// The keys that zoom the screen while scrolling, or none if that is off.
    static func zoomModifiers() -> CGEventFlags {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard service != 0 else { return [] }
        defer { IOObjectRelease(service) }
        let parameters = IORegistryEntryCreateCFProperty(
            service, kIOHIDParametersKey as CFString, nil, 0
        )?.takeRetainedValue() as? [String: Any]
        return CGEventFlags(rawValue: parameters?[kIOHIDScrollZoomModifierMaskKey] as? UInt64 ?? 0)
    }

    static func events(
        y: Int32, x: Int32, settings: MouseScroll, flags: CGEventFlags, zoomModifiers: CGEventFlags, send: (CGEvent) -> Void
    ) {
        let discrete = settings.discrete == true
        let required = zoomModifiers.intersection(MouseSession.scrollModifiers)
        let zoom = !required.isEmpty && flags.intersection(MouseSession.scrollModifiers) == required
        func emit(_ vertical: Int32, _ horizontal: Int32, asLines: Bool) {
            guard let event = CGEvent(
                scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                wheel1: vertical, wheel2: horizontal, wheel3: 0)
            else { return }
            // Keep Quartz's fractional line delta for movements smaller than one line.
            if asLines { event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 0) }
            event.flags = flags
            // Diverted wheel reports bypass the HID system's conversion to screen zoom.
            if zoom && vertical != 0 { event.type = CGEventType(rawValue: UInt32(NX_ZOOM))! }
            send(event)
        }
        // The continuous flag applies to the entire event, including the thumb wheel.
        if (discrete || zoom) && y != 0 {
            // Zoom follows the physical wheel, independent of the scroll direction preference.
            emit(zoom && settings.reversed ? -y : y, 0, asLines: discrete)
            if x != 0 { emit(0, x, asLines: false) }
        } else {
            emit(y, x, asLines: false)
        }
    }
}
