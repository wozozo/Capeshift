import AppKit
import ApplicationServices
import Carbon
import CommandAPI

public actor WindowLayout {
    private struct Display {
        let frame: CGRect
        let visible: CGRect
    }

    private var history = RestoreHistory<Window>()

    public init() {}

    public nonisolated var actions: [Action] {
        Placement.allCases.map { placement in
            Action(placement.info) { _, context in
                try await self.arrange(placement, context)
                return .none
            }
        }
    }

    public static let magnetKeys: [String: (key: UInt32, modifiers: UInt32)] = {
        let keys: [Placement: Int] = [
            .left: kVK_LeftArrow, .right: kVK_RightArrow, .top: kVK_UpArrow, .bottom: kVK_DownArrow,
            .topLeft: kVK_ANSI_U, .topRight: kVK_ANSI_I, .bottomLeft: kVK_ANSI_J, .bottomRight: kVK_ANSI_K,
            .firstThird: kVK_ANSI_D, .centerThird: kVK_ANSI_F, .lastThird: kVK_ANSI_G,
            .firstTwoThirds: kVK_ANSI_E, .lastTwoThirds: kVK_ANSI_T,
            .maximize: kVK_Return, .center: kVK_ANSI_C, .restore: kVK_Delete,
            .previousDisplay: kVK_LeftArrow, .nextDisplay: kVK_RightArrow,
        ]
        return Dictionary(uniqueKeysWithValues: keys.map { placement, key in
            let changesDisplay = placement == .previousDisplay || placement == .nextDisplay
            let modifiers = controlKey | optionKey | (changesDisplay ? cmdKey : 0)
            return (placement.info.id, (UInt32(key), UInt32(modifiers)))
        })
    }()

    private func arrange(_ placement: Placement, _ context: Invocation) async throws {
        guard AXIsProcessTrusted() else { throw Failure.accessibility }
        let displays = await Self.displays()
        guard let pid = context.frontPID, pid != ProcessInfo.processInfo.processIdentifier,
            let window = Window(focusedIn: pid), let current = window.frame,
            let index = displayIndex(of: current, in: displays.map(\.frame))
        else { throw Failure.message("No window to arrange.") }
        if window.isFullScreen { throw Failure.message("Exit full screen to arrange this window.") }
        guard window.canSet(kAXPositionAttribute) else { throw Window.immovable }

        let resizable = window.canSet(kAXSizeAttribute)
        var destination = index
        var visible = displays[index].visible
        var target: CGRect
        switch placement {
        case .center:
            target = centered(current.size, in: visible)
        case .previousDisplay, .nextDisplay:
            let offset = placement == .nextDisplay ? 1 : -1
            guard let next = neighbor(of: index, in: displays.map(\.frame), offset: offset) else {
                throw Failure.message("No other display is connected.")
            }
            target = transferred(current, from: visible, to: displays[next].visible)
            destination = next
            visible = displays[next].visible
        case .restore:
            guard let original = history.original(window),
                let home = displayIndex(of: original, in: displays.map(\.frame))
            else {
                throw Failure.message("No previous position for this window.")
            }
            target = original
            destination = home
            visible = displays[home].visible
            // Keep a deliberate off-edge position unless its display is gone.
            if displays[home].frame.intersects(original) { visible = visible.union(original) }
        default:
            guard let frame = placement.frame(in: visible) else { throw Failure.invalid }
            guard resizable else { throw Failure.message("This window can’t be resized.") }
            target = frame
        }
        if !resizable { target.size = current.size }
        let placed = try window.move(from: current, to: target, in: visible, changesDisplay: destination != index)
        if placement == .restore {
            history.forget(window)
        } else {
            history.record(window, from: current, to: placed)
        }
    }

    @MainActor private static func displays() -> [Display] {
        // AppKit measures from the bottom of the primary display, which is always first.
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        func flipped(_ rect: CGRect) -> CGRect {
            CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
        }
        return NSScreen.screens.map { Display(frame: flipped($0.frame), visible: flipped($0.visibleFrame)) }
    }
}

private extension Placement {
    var info: Descriptor {
        Descriptor(
            "window.\(rawValue)", title, symbol, aliases: ["window", "snap"], group: "Window",
            startsSection: startsSection)
    }

    var startsSection: Bool {
        switch self {
        case .topLeft, .firstThird, .maximize, .previousDisplay: true
        default: false
        }
    }

    var title: String {
        switch self {
        case .left: "Left Half"
        case .right: "Right Half"
        case .top: "Top Half"
        case .bottom: "Bottom Half"
        case .topLeft: "Top Left Quarter"
        case .topRight: "Top Right Quarter"
        case .bottomLeft: "Bottom Left Quarter"
        case .bottomRight: "Bottom Right Quarter"
        case .firstThird: "First Third"
        case .centerThird: "Center Third"
        case .lastThird: "Last Third"
        case .firstTwoThirds: "First Two Thirds"
        case .lastTwoThirds: "Last Two Thirds"
        case .maximize: "Maximize"
        case .center: "Center"
        case .restore: "Restore"
        case .previousDisplay: "Previous Display"
        case .nextDisplay: "Next Display"
        }
    }

    var symbol: String {
        switch self {
        case .left: "rectangle.lefthalf.filled"
        case .right: "rectangle.righthalf.filled"
        case .top: "rectangle.tophalf.filled"
        case .bottom: "rectangle.bottomhalf.filled"
        case .topLeft: "rectangle.inset.topleft.filled"
        case .topRight: "rectangle.inset.topright.filled"
        case .bottomLeft: "rectangle.inset.bottomleft.filled"
        case .bottomRight: "rectangle.inset.bottomright.filled"
        case .firstThird: "rectangle.leftthird.inset.filled"
        case .centerThird, .center: "rectangle.center.inset.filled"
        case .lastThird: "rectangle.rightthird.inset.filled"
        case .firstTwoThirds: "rectangle.leadinghalf.inset.filled"
        case .lastTwoThirds: "rectangle.trailinghalf.inset.filled"
        case .maximize: "rectangle.inset.filled"
        case .restore: "arrow.uturn.backward"
        case .previousDisplay: "arrow.left.to.line"
        case .nextDisplay: "arrow.right.to.line"
        }
    }
}

private struct Window: Hashable {
    static let immovable = Failure.message("This window can’t be moved.")
    private static let timeout: Float = 1
    private static let enhancedUserInterface = "AXEnhancedUserInterface"
    private let app: AXUIElement
    private let element: AXUIElement

    init?(focusedIn pid: pid_t) {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, Self.timeout)
        guard let value = Self.copy(kAXFocusedWindowAttribute, of: app),
            CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        self.app = app
        element = value as! AXUIElement
        AXUIElementSetMessagingTimeout(element, Self.timeout)
    }

    static func == (a: Window, b: Window) -> Bool { CFEqual(a.element, b.element) }
    func hash(into hasher: inout Hasher) { hasher.combine(CFHash(element)) }

    var isFullScreen: Bool { Self.copy("AXFullScreen", of: element) as? Bool == true }

    var frame: CGRect? {
        var rect = CGRect.zero
        guard let position = value(kAXPositionAttribute), let size = value(kAXSizeAttribute),
            AXValueGetValue(position, .cgPoint, &rect.origin), AXValueGetValue(size, .cgSize, &rect.size)
        else { return nil }
        return rect
    }

    func canSet(_ attribute: String) -> Bool {
        var settable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success
            && settable.boolValue
    }

    // Returns the final frame, which can differ from the target when the app limits its window size.
    func move(
        from current: CGRect, to target: CGRect, in visible: CGRect, changesDisplay: Bool
    ) throws -> CGRect {
        // Assistive apps turn this mode on. It animates changes, so each one cancels the one before.
        let animates = Self.copy(Self.enhancedUserInterface, of: app) as? Bool == true
        if animates { setEnhancedUserInterface(false) }
        defer { if animates { setEnhancedUserInterface(true) } }
        do {
            let resizes = target.size != current.size
            // The app can clamp the first size to the old display, so set it again after moving.
            if resizes { try set(target.size) }
            try set(target.origin)
            if resizes { try set(target.size) }
            guard var actual = frame else { throw Self.immovable }
            // Apps clamp the size to the old display until they notice the move, usually within 20 ms.
            for _ in 0..<3 where resizes && changesDisplay && actual.size != target.size {
                Thread.sleep(forTimeInterval: 0.05)
                try set(target.size)
                guard let next = frame else { throw Self.immovable }
                actual = next
            }
            let final = fitted(actual.size, at: target, in: visible)
            if final.origin != actual.origin { try set(final.origin) }
            return frame ?? final
        } catch {
            try? set(current.origin)
            if target.size != current.size { try? set(current.size) }
            throw error
        }
    }

    // Chrome reports an error even when the change takes effect, so the result is ignored.
    private func setEnhancedUserInterface(_ enabled: Bool) {
        _ = AXUIElementSetAttributeValue(app, Self.enhancedUserInterface as CFString, enabled as CFBoolean)
    }

    private func set(_ origin: CGPoint) throws {
        var origin = origin
        try set(kAXPositionAttribute, AXValueCreate(.cgPoint, &origin))
    }

    private func set(_ size: CGSize) throws {
        var size = size
        try set(kAXSizeAttribute, AXValueCreate(.cgSize, &size))
    }

    private func set(_ attribute: String, _ value: AXValue?) throws {
        guard let value, AXUIElementSetAttributeValue(element, attribute as CFString, value) == .success else {
            throw Self.immovable
        }
    }

    private func value(_ attribute: String) -> AXValue? {
        guard let value = Self.copy(attribute, of: element), CFGetTypeID(value) == AXValueGetTypeID() else {
            return nil
        }
        return (value as! AXValue)
    }

    private static func copy(_ attribute: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }
}
