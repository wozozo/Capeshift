import Carbon
import SwiftUI

public enum CleaningDuration: Int, Codable, CaseIterable {
    case ask = 0, fifteen = 15, thirty = 30, minute = 60, two = 120, five = 300

    public var label: String {
        switch self {
        case .ask: "Always Ask"
        case .fifteen, .thirty: "\(rawValue) seconds"
        case .minute: "1 minute"
        case .two, .five: "\(rawValue / 60) minutes"
        }
    }
}

public struct CleaningSettings: View {
    @State private var duration: CleaningDuration
    @State private var error: String?
    private let save: (CleaningDuration) throws -> Void

    public init(_ duration: CleaningDuration, save: @escaping (CleaningDuration) throws -> Void) {
        _duration = State(initialValue: duration)
        self.save = save
    }

    public var body: some View {
        Section("Clean Keyboard") {
            Picker("Duration", selection: Binding(get: { duration }, set: { next in
                do {
                    try save(next)
                    duration = next
                    error = nil
                } catch { self.error = error.localizedDescription }
            })) {
                ForEach(CleaningDuration.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            Text("Click Resume Keyboard or press ⌃U to finish early. Fn, media keys and Touch ID may still work.")
                .foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red) }
        }
    }
}

struct CleaningRequest {
    let id = UUID()
    let duration: CleaningDuration
    let requested = ProcessInfo.processInfo.systemUptime
}

enum CleaningUpdate {
    case started(TimeInterval)
    case ended(String?)
}

// Keep only the releases we owe, including those of the shortcut used to resume.
struct CleaningFilter {
    private(set) var deadline: TimeInterval?
    private var held = Set<Int>()
    private(set) var drainUntil: TimeInterval = 0

    var draining: Bool { !held.isEmpty }

    mutating func start(seconds: Int, now: TimeInterval) {
        held.removeAll()
        deadline = now + Double(seconds)
    }

    mutating func stop(now: TimeInterval) {
        deadline = nil
        drainUntil = now + 5
    }

    mutating func consume(_ input: KeyInput, now: TimeInterval) -> Bool {
        if let deadline, now >= deadline { stop(now: now) }
        if deadline == nil && now >= drainUntil { held.removeAll() }
        let key = input.key
        let active = deadline != nil
        switch input.kind {
        case .pointer: return false
        case .up: return held.remove(key) != nil || active
        case .modifier:
            guard let modifier = ModifierKeys(keyCode: key), input.modifiers.contains(modifier) else {
                return held.remove(key) != nil || active
            }
        case .down:
            if input.repeating {
                if active { return true }
                guard held.contains(key) else { return false }
                drainUntil = now + 5
                return true
            }
        }
        held.remove(key)
        guard active else { return false }
        held.insert(key)
        if input.kind == .down, key == kVK_ANSI_U, input.modifiers.mask == UInt32(controlKey) {
            stop(now: now)
        }
        return true
    }
}
