import CommandAPI
import Foundation

public struct RemapPreferences: Codable, Equatable {
    var enabled = false
    var rules = RemapRule.defaults

    public init() {}

    // Reported as a decoding error so that Store never overwrites a file with invalid rules.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decode(Bool.self, forKey: .enabled)
        rules = try values.decode([RemapRule].self, forKey: .rules)
        do { try validate() } catch {
            throw DecodingError.dataCorruptedError(
                forKey: .rules, in: values, debugDescription: error.localizedDescription)
        }
    }

    /// What other Macs can use. Remapping needs access on each Mac, so whether it is on stays.
    public struct Shared: Codable, Equatable {
        var rules: [RemapRule]
    }

    public var shared: Shared { Shared(rules: rules) }

    public func applying(_ shared: Shared) throws -> Self {
        var next = self
        next.rules = shared.rules
        try next.validate()
        return next
    }

    fileprivate func validate() throws {
        guard Set(rules.map(\.id)).count == rules.count else {
            throw Failure.message("Two rules share the same identifier.")
        }
        for (index, rule) in rules.enumerated() {
            guard rule.input.isValid, rule.output.key < 128 else {
                throw Failure.message(RemapRule.Input.requirement)
            }
            guard !rules[..<index].contains(where: rule.overlaps) else {
                throw Failure.message("This input is already used by another rule.")
            }
        }
    }
}

@MainActor public final class Remapper: ObservableObject {
    @Published public private(set) var preferences: RemapPreferences
    @Published private(set) var active = false
    @Published public private(set) var recording = false
    @Published private(set) var error: String?
    public var onFailure: (String) -> Void = { _ in }
    private let monitor: KeyMonitor
    private let keys = KeyRecording()
    private let save: (RemapPreferences) throws -> Void

    public init(
        _ initial: RemapPreferences, monitor: KeyMonitor, save: @escaping (RemapPreferences) throws -> Void
    ) {
        preferences = initial
        self.monitor = monitor
        self.save = save
        monitor.onFailure { [weak self] in
            guard let self, self.active || self.recording else { return }
            let remapping = self.active
            self.stopRecording()
            guard remapping else { return self.report("Couldn’t record the key. Check Accessibility access.") }
            self.activate(false)
            self.report("Key remapping paused. Check Accessibility access and turn it on again in Keyboard.")
        }
    }

    public func restore() {
        guard preferences.enabled else { return }
        if KeyMonitor.isTrusted(prompt: false) { activate(true) } else { report(Self.accessMessage) }
    }

    func setEnabled(_ on: Bool) {
        error = nil
        if on && !KeyMonitor.isTrusted(prompt: true) {
            error = Self.accessMessage
            return
        }
        var next = preferences
        next.enabled = on
        do { try commit(next) } catch {
            self.error = error.localizedDescription
            return
        }
        activate(on)
    }

    func put(_ rule: RemapRule) throws {
        var next = preferences
        if let index = next.rules.firstIndex(where: { $0.id == rule.id }) {
            next.rules[index] = rule
        } else {
            next.rules.append(rule)
        }
        try commit(next)
    }

    func remove(_ id: UUID) throws {
        var next = preferences
        next.rules.removeAll { $0.id == id }
        try commit(next)
    }

    /// `done` gets each key until the recording ends, which it learns from a final `.cancel`.
    func record(_ done: @escaping (Recorded) -> Void) {
        error = nil
        guard !monitor.cleaning else { error = "Resume the keyboard before recording."; return }
        guard KeyMonitor.isTrusted(prompt: true) else {
            error = "Allow Accessibility access, then record the key again."
            return
        }
        stopRecording()
        keys.begin { [weak self] key in
            if key == .cancel {
                self?.monitor.recording = false
                self?.recording = false
            }
            done(key)
        }
        monitor.onRecorded = { [keys] in keys.receive($0) }
        monitor.recording = true
        recording = true
    }

    func stopRecording() { keys.end() }

    private static let accessMessage = "Allow Accessibility access, then turn key remapping on again."

    private func commit(_ next: RemapPreferences) throws {
        try next.validate()
        try replace(next) { try save(next) }
    }

    /// Takes settings that `commit` saves, possibly together with others.
    public func replace(_ next: RemapPreferences, commit: () throws -> Void) throws {
        try commit()
        preferences = next
        if active { monitor.rules = next.rules }
    }

    private func activate(_ on: Bool) {
        active = on
        monitor.rules = on ? preferences.rules : []
    }

    private func report(_ message: String) {
        error = message
        onFailure(message)
    }
}
