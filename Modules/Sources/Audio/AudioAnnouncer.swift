import AVFoundation

/// Tells the user when the default devices change.
@MainActor final class AudioAnnouncer {
    private let busy: () -> Bool
    private let preferences: () -> AudioPreferences
    private let notice: (String) -> Void
    private var announced: [AudioDirection: String]?
    /// The devices whose switch already has its own notice.
    private var confirmed = [AudioDirection: String]()
    private var feedback: Task<Void, Never>?
    private lazy var speech = AVSpeechSynthesizer()

    /// While `busy`, nothing is announced, so the owner calls `update` again afterwards.
    init(
        busy: @escaping () -> Bool, preferences: @escaping () -> AudioPreferences, notice: @escaping (String) -> Void
    ) {
        self.busy = busy
        self.preferences = preferences
        self.notice = notice
    }

    /// Whether it knows which devices to compare with.
    var started: Bool { announced != nil }

    func confirm(_ route: AudioRoute) { confirmed[route.direction] = route.uid }

    /// Announces how the current devices differ from the last ones, once they stop changing. The first call only
    /// remembers them.
    func update(_ current: [AudioRoute]) {
        feedback?.cancel()
        let ids = Dictionary(uniqueKeysWithValues: current.map { ($0.direction, $0.uid) })
        guard let previous = announced else { announced = ids; return }
        guard !busy() else { return }
        feedback = Task {
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard !busy() else { return }
            announced = ids
            let changes = current.filter { previous[$0.direction] != $0.uid }
            let external = changes.filter { confirmed[$0.direction] != $0.uid }
            confirmed.removeAll()
            guard !changes.isEmpty else { return }
            let preferences = preferences()
            if preferences.notifications && !external.isEmpty { notice(Self.message(external)) }
            if preferences.speak {
                speech.stopSpeaking(at: .immediate)
                speech.speak(AVSpeechUtterance(string: Self.message(changes)))
            }
        }
    }

    private static func message(_ routes: [AudioRoute]) -> String {
        routes.map { $0.direction.label + " · " + $0.name }.joined(separator: "   ")
    }
}
