import Carbon
import Foundation

// How long typing may be held after a keyword, before and after the deletion is sent.
public enum HoldLimit {
    public static let match: TimeInterval = 0.5
    static let commit: TimeInterval = 1.5
}

// Finds a typed keyword and holds the keys that follow it. Knows nothing about events beyond their order.
struct ExpansionGate<Event> {
    enum Decision: Equatable {
        case pass
        case hold
        case drop
        case match(String)
        // The caller replays end() first, then delivers this event.
        case release
    }

    var keywords: Set<String> { didSet { longest = keywords.map(\.count).max() ?? 0 } }
    private(set) var holding = false
    private var longest = 0
    // The start of the current word, up to the longest keyword, and how many characters followed it.
    private var word = ""
    private var overflow = 0
    private var held = [Event]()
    private var committed = false
    // The keyword's last key while it is down, where its release sits in `held`,
    // and whether its press was dropped, which outlives the hold until the key is released.
    private var trigger: Int?
    private var triggerRelease: Int?
    private(set) var swallowing = false

    init(_ keywords: Set<String>) {
        self.keywords = keywords
        longest = keywords.map(\.count).max() ?? 0
    }

    mutating func handle(_ input: KeyInput, text: String, event: Event) -> Decision {
        if input.kind == .down || input.kind == .up, input.key == trigger,
            let decision = handleTrigger(input, event: event)
        {
            return decision
        }
        guard holding else { return record(input, text: text, event: event) }
        switch input.kind {
        case .modifier: return .pass
        case .pointer: return .release
        case .down where !input.modifiers.isDisjoint(with: Self.shortcut): return .release
        case .down, .up:
            held.append(event)
            return .hold
        }
    }

    mutating func commit() -> Bool {
        guard holding, !committed else { return false }
        if let triggerRelease { held.remove(at: triggerRelease) }
        held.removeFirst()
        triggerRelease = nil
        swallowing = trigger != nil
        committed = true
        return true
    }

    mutating func end() -> [Event] {
        defer {
            held.removeAll()
            holding = false
            committed = false
            triggerRelease = nil
            forget()
        }
        return held
    }

    mutating func forget() {
        word = ""
        overflow = 0
    }

    private static var shortcut: ModifierKeys { [.leftCommand, .rightCommand, .leftControl, .rightControl] }

    private mutating func handleTrigger(_ input: KeyInput, event: Event) -> Decision? {
        if input.kind == .down && input.repeating { return holding || swallowing ? .drop : nil }
        defer {
            trigger = nil
            swallowing = false
        }
        // A fresh press means the release was missed.
        guard input.kind == .up else { return nil }
        if swallowing { return .drop }
        guard holding else { return nil }
        triggerRelease = held.count
        held.append(event)
        return .hold
    }

    private mutating func record(_ input: KeyInput, text: String, event: Event) -> Decision {
        switch input.kind {
        case .modifier, .up: return .pass
        case .pointer:
            forget()
            return .pass
        case .down: break
        }
        let plain = input.modifiers.isDisjoint(with: Self.shortcut.union([.leftOption, .rightOption]))
        if input.key == kVK_Delete && plain {
            if overflow > 0 {
                overflow -= 1
            } else if !word.isEmpty {
                word.removeLast()
            }
        } else if !input.modifiers.isDisjoint(with: Self.shortcut) || text.isEmpty
            || text.unicodeScalars.contains(where: Self.endsWord)
        {
            forget()
        } else {
            for character in text {
                if word.count < longest { word.append(character) } else { overflow += 1 }
            }
            // One typed character per event, so the deletion count is right. A repeat never starts a hold.
            if overflow == 0, text.count == 1, !input.repeating, keywords.contains(word) {
                holding = true
                trigger = input.key
                swallowing = false
                held = [event]
                return .match(word)
            }
        }
        return .pass
    }

    // Spaces and line breaks end a word. Keys with no character, and arrows or function keys that type
    // a private-use character, may move the cursor.
    private static func endsWord(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value <= 0x20 || scalar.value == 0x7F || (0xE000...0xF8FF).contains(scalar.value)
    }
}
