import SwiftUI

/// Takes the first click even in a panel without the keyboard.
public final class ClickableView<Content: View>: NSHostingView<Content> {
    override public func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
