import Carbon
import SwiftUI

struct LayerState {
    typealias Effect = KeyEffect
    private var start: UInt64?
    private var used = false
    private var suppressed = Set<Int>()
    let bindings: [Int: String]
    let tap: String

    init(bindings: [Int: String], tap: String) {
        self.bindings = bindings
        self.tap = tap
    }

    mutating func handle(_ key: Int, down: Bool, repeating: Bool, time: UInt64) -> Effect {
        if key == kVK_F18 {
            if down {
                if !repeating && start == nil {
                    start = time
                    used = false
                }
            } else {
                defer { start = nil }
                if let start, !used, time >= start, time - start < 250_000_000 { return .invoke(tap) }
            }
            return .consume
        }
        if suppressed.contains(key) {
            if !down { suppressed.remove(key) }
            return .consume
        }
        guard down, start != nil else { return .pass }
        used = true
        guard !repeating, let command = bindings[key] else { return .pass }
        suppressed.insert(key)
        return .invoke(command)
    }

    mutating func cancelTap() { if pressed { used = true } }

    var pressed: Bool { start != nil }
    var holding: Bool { start != nil && !used }
    mutating func reset() {
        start = nil
        used = false
        suppressed.removeAll()
    }
}

@MainActor public final class Layer: ObservableObject {
    @Published public private(set) var enabled = false
    @Published fileprivate var error: String?
    public var onFailure: (String) -> Void = { _ in }
    private let monitor: KeyMonitor
    private let state: LayerState
    private let hint: (Bool) -> Void
    private let save: (Bool) throws -> Void

    public init(
        monitor: KeyMonitor, tap: String, capture: String, text: String, send: @escaping (String) -> Void,
        hint: @escaping (Bool) -> Void, save: @escaping (Bool) throws -> Void
    ) {
        self.monitor = monitor
        state = LayerState(bindings: [kVK_ANSI_S: capture, kVK_ANSI_T: text], tap: tap)
        self.hint = hint
        self.save = save
        monitor.onCommand = { [weak self] id in if self?.enabled == true { send(id) } }
        monitor.onHint = { [weak self] visible in if !visible || self?.enabled == true { hint(visible) } }
        monitor.onFailure { [weak self] in
            guard let self, self.enabled else { return }
            self.set(false, restoring: true)
            let message = "F18 paused. Check Accessibility access and re-enable it in Keyboard."
            self.error = message
            self.onFailure(message)
        }
    }

    public func set(_ on: Bool, restoring: Bool = false) {
        error = nil
        if on && !KeyMonitor.isTrusted(prompt: !restoring) {
            let message = "Allow Accessibility access, then turn the F18 layer on again."
            error = message
            if restoring { onFailure(message) }
            return
        }
        do { if !restoring { try save(on) } } catch {
            self.error = error.localizedDescription
            return
        }
        hint(false)
        enabled = on
        monitor.layer = on ? state : nil
    }
}

public struct LayerSettings: View {
    @ObservedObject var layer: Layer
    public init(_ layer: Layer) { self.layer = layer }
    public var body: some View {
        Section {
            Toggle(isOn: Binding(get: { layer.enabled }, set: { layer.set($0) })) {
                Text("Enable F18 Layer")
                Text(
                    "Tap F18 to search or hold it to see shortcuts. Press F18 + S to capture an area or F18 + T to copy text."
                )
            }
            if let error = layer.error { KeyMonitorError(message: error) }
        }
    }
}
