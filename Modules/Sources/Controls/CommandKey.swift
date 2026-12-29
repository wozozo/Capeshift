import AppKit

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
