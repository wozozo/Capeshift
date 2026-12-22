import Carbon
import CoreGraphics
import Foundation

// Modifiers use the same Carbon mask as Shortcut.
struct KeyStroke: Codable, Hashable {
    let key: UInt32
    let modifiers: UInt32

    static let escape = KeyStroke(kVK_Escape)

    init(_ key: Int, _ modifiers: Int = 0) {
        self.key = UInt32(key)
        self.modifiers = UInt32(modifiers)
    }
}

public struct RemapRule: Codable, Equatable, Identifiable {
    enum Side: String, Codable, CaseIterable {
        case either, left, right
    }

    enum Input: Codable, Equatable {
        case tap(Int)
        case chord(KeyStroke, Side)

        static let requirement = "Hold ⌘, ⌥, ⌃, or ⇧ and press a key, or tap a modifier by itself."

        var isValid: Bool {
            switch self {
            case .tap(let key): ModifierKeys(keyCode: key) != nil
            case .chord(let stroke, _):
                stroke.key < 128 && stroke.modifiers & UInt32(controlKey | optionKey | shiftKey | cmdKey) != 0
            }
        }
    }

    public let id: UUID
    var enabled: Bool
    var input: Input
    var output: KeyStroke

    init(_ input: Input, _ output: KeyStroke) {
        id = UUID()
        enabled = true
        self.input = input
        self.output = output
    }

    static let defaults = [
        RemapRule(.tap(kVK_Command), KeyStroke(kVK_JIS_Eisu)),
        RemapRule(.tap(kVK_RightCommand), KeyStroke(kVK_JIS_Kana)),
        RemapRule(.chord(KeyStroke(kVK_ANSI_P, controlKey), .either), KeyStroke(kVK_UpArrow)),
        RemapRule(.chord(KeyStroke(kVK_ANSI_N, controlKey), .either), KeyStroke(kVK_DownArrow)),
        RemapRule(.chord(KeyStroke(kVK_Escape, cmdKey), .left), KeyStroke(kVK_ANSI_Grave, shiftKey)),
    ]

    func overlaps(_ other: RemapRule) -> Bool {
        switch (input, other.input) {
        case (.tap(let key), .tap(let otherKey)):
            key == otherKey
        case (.chord(let stroke, let side), .chord(let otherStroke, let otherSide)):
            stroke == otherStroke && (side == otherSide || side == .either || otherSide == .either)
        default: false
        }
    }
}

struct ModifierKeys: OptionSet {
    let rawValue: UInt8
    static let leftControl = Self(rawValue: 1 << 0)
    static let leftOption = Self(rawValue: 1 << 1)
    static let leftShift = Self(rawValue: 1 << 2)
    static let leftCommand = Self(rawValue: 1 << 3)
    static let rightControl = Self(rawValue: 1 << 4)
    static let rightOption = Self(rawValue: 1 << 5)
    static let rightShift = Self(rawValue: 1 << 6)
    static let rightCommand = Self(rawValue: 1 << 7)

    private static let kinds: [(mask: Int, flag: CGEventFlags, left: Self, leftBit: Int32, right: Self, rightBit: Int32)] = [
        (controlKey, .maskControl, .leftControl, NX_DEVICELCTLKEYMASK, .rightControl, NX_DEVICERCTLKEYMASK),
        (optionKey, .maskAlternate, .leftOption, NX_DEVICELALTKEYMASK, .rightOption, NX_DEVICERALTKEYMASK),
        (shiftKey, .maskShift, .leftShift, NX_DEVICELSHIFTKEYMASK, .rightShift, NX_DEVICERSHIFTKEYMASK),
        (cmdKey, .maskCommand, .leftCommand, NX_DEVICELCMDKEYMASK, .rightCommand, NX_DEVICERCMDKEYMASK),
    ]

    init(rawValue: UInt8) { self.rawValue = rawValue }

    // Events posted by other tools may carry no side; they count as the left key.
    init(_ flags: CGEventFlags) {
        self = []
        for kind in Self.kinds where flags.contains(kind.flag) {
            let right = flags.rawValue & UInt64(kind.rightBit) != 0
            if right { insert(kind.right) }
            if !right || flags.rawValue & UInt64(kind.leftBit) != 0 { insert(kind.left) }
        }
    }

    init?(keyCode: Int) {
        switch keyCode {
        case kVK_Control: self = .leftControl
        case kVK_Option: self = .leftOption
        case kVK_Shift: self = .leftShift
        case kVK_Command: self = .leftCommand
        case kVK_RightControl: self = .rightControl
        case kVK_RightOption: self = .rightOption
        case kVK_RightShift: self = .rightShift
        case kVK_RightCommand: self = .rightCommand
        default: return nil
        }
    }

    var mask: UInt32 {
        Self.kinds.reduce(0) { $0 | (isDisjoint(with: [$1.left, $1.right]) ? 0 : UInt32($1.mask)) }
    }

    func matches(_ mask: UInt32, _ side: RemapRule.Side) -> Bool {
        guard self.mask == mask else { return false }
        switch side {
        case .either: return true
        case .left: return isDisjoint(with: [.rightControl, .rightOption, .rightShift, .rightCommand])
        case .right: return isDisjoint(with: [.leftControl, .leftOption, .leftShift, .leftCommand])
        }
    }

    static func eventFlags(_ mask: UInt32) -> CGEventFlags {
        kinds.reduce(into: CGEventFlags()) { flags, kind in
            guard mask & UInt32(kind.mask) != 0 else { return }
            flags.insert(kind.flag)
            flags.insert(CGEventFlags(rawValue: UInt64(kind.leftBit)))
        }
    }
}
