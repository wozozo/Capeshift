import CommandAPI
import Combine

/// Chooses devices in the settings and in the panel: right away, or both directions together.
@MainActor public final class AudioSwitcher: ObservableObject {
    /// What is chosen but not applied yet.
    @Published private(set) var pending = [AudioDirection: String]()
    @Published var failure: String?
    /// Called with an error that occurs after `dismiss()`.
    public var lateFailure: (String) -> Void = { _ in }

    private let audio: AudioDevices
    private let switched: () -> Void
    private var applying = false
    private var dismissed = false
    private var changes: AnyCancellable?

    public init(_ audio: AudioDevices, switched: @escaping () -> Void) {
        self.audio = audio
        self.switched = switched
        changes = audio.$routes.sink { [weak self] in self?.dropDisconnected($0) }
    }

    /// The key that chooses the device at a position. Only the first nine have one.
    static func key(_ direction: AudioDirection, _ index: Int) -> String? {
        guard (0..<9).contains(index) else { return nil }
        return direction == .output ? String(index + 1) : String(UnicodeScalar(UInt8(65 + index)))
    }

    /// The chosen device, or the current one if none is chosen.
    func selected(_ direction: AudioDirection) -> AudioRoute? {
        audio.routes.first { device in
            device.direction == direction && (pending[direction].map { device.uid == $0 } ?? device.current)
        }
    }

    func choose(_ targets: [AudioDirection: String]) {
        guard !applying, !audio.busy else { return }
        if audio.preferences.immediate { apply(targets) } else { pending.merge(targets) { _, new in new } }
    }

    func choose(_ pair: AudioLink) {
        choose([.input: pair.input, .output: pair.output].compactMapValues { $0 })
    }

    func cancel() { pending.removeAll() }

    /// Switches to what is pending.
    public func accept() {
        if !pending.isEmpty { apply(pending) }
    }

    private func apply(_ targets: [AudioDirection: String]) {
        apply(AudioLink(title: "", output: targets[.output], input: targets[.input]))
    }

    func apply(_ profile: AudioLink) {
        guard !applying, !audio.busy else { return }
        applying = true
        failure = nil
        Task {
            defer { applying = false }
            do {
                try await audio.apply(profile)
                pending.removeAll()
                if !dismissed { switched() }
            } catch {
                if dismissed { lateFailure(error.localizedDescription) } else { failure = error.localizedDescription }
            }
        }
    }

    /// Returns whether the key belongs to a device. `character` is a lowercase Latin letter or a digit.
    public func handle(_ character: String, command: Bool) -> Bool {
        if command {
            guard let number = Int(character), audio.pairs.indices.contains(number - 1), number <= 9 else { return false }
            let pair = audio.pairs[number - 1]
            guard pair.available(in: audio.routes) else { return false }
            choose(pair)
            return true
        }
        for direction in AudioDirection.allCases {
            let devices = audio.listed(direction)
            guard let index = devices.indices.first(where: { Self.key(direction, $0)?.lowercased() == character })
            else { continue }
            choose([direction: devices[index].uid])
            return true
        }
        return false
    }

    /// Call when the view closes. A switch in progress goes on.
    public func dismiss() { dismissed = true }

    private func dropDisconnected(_ routes: [AudioRoute]) {
        guard pending.contains(where: { direction, uid in
            !routes.contains { $0.direction == direction && $0.uid == uid }
        }) else { return }
        pending.removeAll()
        failure = "A selected device disconnected. Choose again."
    }
}
