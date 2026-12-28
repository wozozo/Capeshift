import SwiftUI

/// Draws on an image where it is shown, such as a selected area of the screen.
@MainActor public protocol Markup: AnyObject {
    /// Shows the image. Lets the mouse through until a tool is chosen.
    var canvas: NSView { get }
    /// Buttons for the tools and for undo.
    var tools: AnyView { get }
    /// Colors and sizes, or nil if the chosen tool has none.
    var styles: AnyView? { get }
    /// Includes what is still being drawn or typed.
    var hasMarks: Bool { get }
    var isTyping: Bool { get }
    /// Called after a change to any of the above.
    var changed: () -> Void { get set }
    func undo()
    func redo()
    /// Returns the image with everything drawn on it.
    func finish() async throws -> Frame
}

extension NSEvent {
    /// The key pressed with Command, and with or without Shift. Nil with other modifiers.
    public var commandKey: (key: String, shift: Bool)? {
        let modifiers = modifierFlags.intersection([.command, .shift, .option, .control])
        // Applying Command gives the Latin key even in Japanese input modes.
        guard modifiers.subtracting(.shift) == .command,
            let key = characters(byApplyingModifiers: .command)?.lowercased()
        else { return nil }
        return (key, modifiers.contains(.shift))
    }
}
