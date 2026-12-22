struct KeyInput {
    enum Kind { case down, up, modifier, pointer }
    var kind: Kind
    var key: Int
    var modifiers: ModifierKeys
    var repeating: Bool
    var time: UInt64
}

enum Recorded: Equatable {
    case cancel
    case tap(Int)
    case stroke(KeyStroke)
}

enum KeyEffect: Equatable {
    case pass, consume
    case invoke(String)
    case replace(KeyStroke)
    // Deliver the original event, then press and release this key.
    case append(KeyStroke)
    case recorded(Recorded)
}

// Detects a modifier pressed and released with nothing else in between.
private struct ModifierTap {
    private var candidate: (key: Int, time: UInt64)?

    mutating func handle(_ input: KeyInput) -> (key: Int, duration: UInt64)? {
        switch input.kind {
        case .up: return nil
        case .down, .pointer:
            candidate = nil
            return nil
        case .modifier:
            let previous = candidate
            candidate = nil
            guard let modifier = ModifierKeys(keyCode: input.key) else { return nil }
            if input.modifiers == modifier {
                candidate = (input.key, input.time)
                return nil
            }
            guard let previous, previous.key == input.key, input.modifiers.isEmpty,
                input.time >= previous.time
            else { return nil }
            return (input.key, input.time - previous.time)
        }
    }
}

struct KeyPipeline {
    var layer: LayerState?
    var rules: [RemapRule]
    var recording: Bool {
        didSet {
            guard recording != oldValue else { return }
            stale = releaseRemaps()
            layer?.reset()
        }
    }
    private var tap = ModifierTap()
    private var active = [Int: KeyStroke]()
    private var stale = [KeyStroke]()
    private var swallowed = Set<Int>()

    // True while a consumed key is still held and its release must not reach other apps.
    var draining: Bool { !swallowed.isEmpty }

    init(layer: LayerState?, rules: [RemapRule], recording: Bool) {
        self.layer = layer
        self.rules = rules
        self.recording = recording
    }

    mutating func handle(_ input: KeyInput) -> KeyEffect {
        let tapped = tap.handle(input)
        if layer?.pressed == true { tap = ModifierTap() }
        switch input.kind {
        case .pointer: return .pass
        case .modifier:
            guard let tapped else { return .pass }
            if recording { return .recorded(.tap(tapped.key)) }
            guard layer?.pressed != true, tapped.duration < 500_000_000,
                let rule = rules.first(where: { $0.enabled && $0.input == .tap(tapped.key) })
            else { return .pass }
            return .append(rule.output)
        case .down, .up: return handleKey(input)
        }
    }

    private mutating func handleKey(_ input: KeyInput) -> KeyEffect {
        let key = input.key
        if input.kind == .down && !input.repeating {
            // A fresh press means the previous release was never delivered.
            if let output = active.removeValue(forKey: key) { stale.append(output) }
            swallowed.remove(key)
        } else if let output = active[key] {
            if input.kind == .up { active[key] = nil }
            return .replace(output)
        } else if swallowed.contains(key) {
            if input.kind == .up { swallowed.remove(key) }
            return .consume
        }
        if recording {
            guard input.kind == .down else { return .pass }
            guard !input.repeating else { return .consume }
            swallowed.insert(key)
            let stroke = KeyStroke(key, Int(input.modifiers.mask))
            return .recorded(stroke == .escape ? .cancel : .stroke(stroke))
        }
        if let effect = layer?.handle(
            key, down: input.kind == .down, repeating: input.repeating, time: input.time), effect != .pass
        {
            return effect
        }
        guard input.kind == .down, !input.repeating, layer?.pressed != true else { return .pass }
        for rule in rules where rule.enabled {
            guard case .chord(let stroke, let side) = rule.input, Int(stroke.key) == key,
                input.modifiers.matches(stroke.modifiers, side)
            else { continue }
            active[key] = rule.output
            return .replace(rule.output)
        }
        return .pass
    }

    // Outputs whose physical release was missed; they must be released before anything else is sent.
    mutating func takeStale() -> [KeyStroke] {
        defer { stale.removeAll() }
        return stale
    }

    // Returns the outputs to release. Their physical keys stay consumed until released.
    mutating func releaseRemaps() -> [KeyStroke] {
        defer { active.removeAll() }
        swallowed.formUnion(active.keys)
        tap = ModifierTap()
        return takeStale() + active.values
    }

    // For interruptions such as sleep, where releases may never arrive.
    mutating func reset() -> [KeyStroke] {
        let held = releaseRemaps()
        swallowed.removeAll()
        layer?.reset()
        return held
    }
}
