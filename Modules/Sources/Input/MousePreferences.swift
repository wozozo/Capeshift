import Carbon
import Foundation

enum MouseButton: Int, CaseIterable, Codable {
    case middle = 0x52
    case back = 0x53
    case forward = 0x56
    case gesture = 0xc3
    case panel = 0x1a0
    case shift = 0xc4
    var name: String {
        switch self {
        case .middle: "Middle"
        case .back: "Back"
        case .forward: "Forward"
        case .gesture: "Gesture"
        case .panel: "Haptic panel"
        case .shift: "Top button"
        }
    }
    var bytes: [UInt8] { [UInt8(rawValue >> 8), UInt8(truncatingIfNeeded: rawValue)] }
}

enum MouseAction: Codable, Equatable {
    case native, ignore, toggle
    case key(KeyStroke)
    case command(String)
}

struct MouseScroll: Codable, Equatable {
    // Calibrated by replaying MX Master 4 reports against SteerMouse S −21 in NSScrollView.
    static let steerMouseVertical = MouseScroll(
        enabled: true, reversed: true, speed: 1.3, acceleration: 0.3125, discrete: true)

    var enabled = false
    var reversed = false
    var smooth = true
    var speed = 1.0
    var acceleration = 0.3125
    var lowSpeedBoost: Double?
    var discrete: Bool?
}

public struct MousePreferences: Codable, Equatable {
    public init() {}
    public var enabled = false
    var unit: [UInt8]?
    var rules = [String: [String: MouseAction]]()
    public var commandIDs: Set<String> {
        Set(rules.values.flatMap { $0.values }.compactMap { action in
            if case .command(let id) = action { return id }
            return nil
        })
    }
    var apps = [String: String]()
    var vertical = MouseScroll()
    var horizontal = MouseScroll()
    var pointer: PointerTuning?
    var dpi: Int?
    var threshold: Int?
    var torque: Int?

    func action(_ button: MouseButton, _ app: String) -> MouseAction {
        let key = String(button.rawValue)
        return rules[app]?[key] ?? rules[""]?[key] ?? .native
    }

    public var valid: Bool {
        guard pointer?.valid != false, unit == nil || unit?.count == 4, (1...255).contains(threshold ?? 1),
            (1...100).contains(torque ?? 1),
            (200...8000).contains(dpi ?? 1000), (dpi ?? 1000) % 50 == 0,
            [vertical, horizontal].allSatisfy({
                (0.1...4).contains($0.speed) && (0...2).contains($0.acceleration)
                    && (0...1).contains($0.lowSpeedBoost ?? 0)
            })
        else { return false }
        return rules.allSatisfy { app, map in
            (app.isEmpty || apps[app] != nil)
                && map.allSatisfy { key, action in
                    guard let id = Int(key), MouseButton(rawValue: id) != nil else { return false }
                    if case .key(let stroke) = action {
                        return stroke.key < 128
                            && stroke.modifiers & ~UInt32(cmdKey | shiftKey | controlKey | optionKey) == 0
                    }
                    return true
                }
        }
    }
}

struct MouseEdges {
    private(set) var held = Set<MouseButton>()
    mutating func presses(_ bytes: [UInt8]) -> Set<MouseButton> {
        guard bytes.count >= 8 else { return [] }
        let next = Set(
            stride(from: 0, to: 8, by: 2).compactMap { MouseButton(rawValue: bytes.word($0)) })
        defer { held = next }
        return next.subtracting(held)
    }
}

enum MouseField: Codable, Equatable {
    case button(MouseButton)
    case mode, threshold, torque, dpi, vertical, horizontal

    case acceleration, resolution, linear, curve

    var isPointer: Bool {
        switch self {
        case .acceleration, .resolution, .linear, .curve: true
        default: false
        }
    }

    func accepts(_ value: Int) -> Bool {
        switch self {
        case .resolution: (1...Int(Int32.max)).contains(value)
        case .acceleration: (-65536...Int(Int32.max)).contains(value)
        case .curve: (-1...300).contains(value)
        case .linear, .button, .vertical, .horizontal: (0...1).contains(value)
        case .mode: (1...2).contains(value)
        case .threshold: (1...255).contains(value)
        case .torque: (1...100).contains(value)
        case .dpi: (200...8000).contains(value) && value % 50 == 0
        }
    }
}

protocol MouseHardware {
    func value(_ field: MouseField) throws -> Int
    func apply(_ field: MouseField, _ value: Int) throws
}

public struct MouseRecovery: Codable {
    public init() {}
    struct Change: Codable {
        let field: MouseField
        let original: Int
        var owned: Int
        var pending: Int?
    }
    var unit = [UInt8]()
    var changes = [Change]()
    var pointerID: UInt64?

    mutating func bindPointer(_ id: UInt64) {
        // These overrides disappear with the event service. Never restore them onto a replacement.
        if pointerID != id { changes.removeAll { $0.field.isPointer } }
        pointerID = id
    }
    public var needed: Bool { !changes.isEmpty }

    // A missing acknowledgement may mean either the old or the new value is on the device.
    mutating func set(
        _ field: MouseField, _ target: Int?, on device: MouseHardware, save: (Self) throws -> Void
    ) throws {
        let i = changes.firstIndex { $0.field == field }
        if target == nil && i == nil { return }
        let current = try device.value(field)
        var entry = i.map { changes[$0] } ?? Change(field: field, original: current, owned: current)
        guard let desired = target ?? i.map({ changes[$0].original }), field.accepts(desired),
            field.accepts(current)
        else { throw MouseError.invalid }
        guard current == entry.owned || current == entry.pending || current == entry.original else {
            throw MouseError.conflict
        }
        if current != desired {
            // The last pending write may have succeeded before its acknowledgement was lost.
            entry.owned = current
            entry.pending = desired
            if let i { changes[i] = entry } else { changes.append(entry) }
            try save(self)
            try device.apply(field, desired)
            guard try device.value(field) == desired else { throw MouseError.invalid }
        } else if i == nil {
            return
        }
        changes.removeAll { $0.field == field }
        if desired != entry.original {
            changes.append(Change(field: field, original: entry.original, owned: desired))
        }
        try save(self)
    }

    mutating func restore(on device: MouseHardware, save: (Self) throws -> Void) throws {
        var failure: Error?
        for change in changes.reversed() {
            do { try set(change.field, nil, on: device, save: save) } catch { failure = error }
        }
        if let failure { throw failure }
    }
}

extension BoltReceiver: MouseHardware {
    func value(_ field: MouseField) throws -> Int {
        switch field {
        case .acceleration, .resolution, .linear, .curve: return try openPointer().value(field)
        case .button(let button):
            let data = try read(0x1b04, 2, button.bytes)
            guard data.word(0) == button.rawValue, data[2] & 0x54 == 0 else { throw MouseError.conflict }
            return Int(data[2] & 1)
        case .mode: return Int(try read(0x2111, 1)[0])
        case .threshold: return Int(try read(0x2111, 1)[1])
        case .torque: return Int(try read(0x2111, 1)[2])
        case .dpi: return try read(0x2201, 2).word(1)
        case .vertical: return Int(try read(0x2121, 1)[0] & 1)
        case .horizontal: return Int(try read(0x2150, 1)[0])
        }
    }

    func apply(_ field: MouseField, _ value: Int) throws {
        let byte = UInt8(truncatingIfNeeded: value)
        switch field {
        case .acceleration, .resolution, .linear, .curve:
            try openPointer().apply(field, value)
        case .button(let button): try write(0x1b04, 3, button.bytes + [2 | byte, 0, 0, 0])
        case .mode: try write(0x2111, 2, [byte, 0, 0])
        case .threshold: try write(0x2111, 2, [0, byte, 0])
        case .torque: try write(0x2111, 2, [0, 0, byte])
        case .dpi: try write(0x2201, 3, [0, UInt8(value >> 8), byte])
        case .vertical:
            var data = Array(try read(0x2121, 1).prefix(3))
            data[0] = data[0] & 0xfe | byte
            try write(0x2121, 2, data)
        case .horizontal: try write(0x2150, 2, [byte, try read(0x2150, 1)[1] & 1, 0])
        }
    }
}
