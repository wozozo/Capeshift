import ApplicationServices
import CommandAPI

/// The text selected in the app, or nil if there is none or the app doesn’t tell.
@MainActor public func selectedText(in pid: pid_t) throws -> String? {
    guard KeyMonitor.isTrusted(prompt: false) else { throw Failure.accessibility }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 1)
    guard let focused = value(kAXFocusedUIElementAttribute, of: app), CFGetTypeID(focused) == AXUIElementGetTypeID()
    else { return nil }
    let element = focused as! AXUIElement
    AXUIElementSetMessagingTimeout(element, 1)
    guard let text = value(kAXSelectedTextAttribute, of: element) as? String, !text.isEmpty else { return nil }
    return text
}

private func value(_ attribute: String, of element: AXUIElement) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
    return value
}
