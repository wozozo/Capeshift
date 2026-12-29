/// Decides when a session with the mouse starts and stops. A session only starts after the one before it has finished.
struct MouseLifecycle: Equatable {
    enum Phase { case idle, starting, active, stopping }

    /// What a session is for while the user asks for nothing.
    enum Purpose {
        /// The user left control on.
        case control
        /// Control is off, but the mouse still has settings to undo.
        case restore
    }

    /// Something that keeps sessions from running.
    enum Hold { case asleep, sessionInactive, locked, quitting, conflict, untrusted, stopped, failed }

    enum Failure { case temporary, permanent }

    enum Event: Equatable {
        case hold(Hold), release(Hold)
        /// The user starts or stops control. Starting without a purpose only reads the mouse.
        case start, stop
        /// Some time has passed, so a temporary failure may be over.
        case retry
        case activated
        case finished(Failure?)
    }

    enum Effect { case start, stop }

    private(set) var phase = Phase.idle
    private(set) var holds = Set<Hold>()

    /// Returns what to do with the session now.
    mutating func handle(_ event: Event, for purpose: Purpose?) -> Effect? {
        switch event {
        case .hold(let hold):
            holds.insert(hold)
            return stop()
        case .release(let hold):
            guard holds.remove(hold) != nil else { return nil }
            switch hold {
            // The mouse may have changed meanwhile, so another attempt can succeed.
            case .asleep, .sessionInactive, .locked: holds.remove(.failed)
            default: break
            }
            return resume(for: purpose)
        case .start:
            holds.subtract([.stopped, .failed])
            return holds.isEmpty ? start() : nil
        case .stop:
            holds.insert(.stopped)
            holds.remove(.failed)
            return stop()
        case .retry:
            return resume(for: purpose)
        case .activated:
            if phase == .starting { phase = .active }
            return nil
        case .finished(let failure):
            let stopped = phase == .stopping
            phase = .idle
            if failure == .permanent { holds.insert(.failed) }
            // Whatever stopped it may be over by now. A failure waits for the next retry instead.
            return stopped && failure == nil ? resume(for: purpose) : nil
        }
    }

    private mutating func resume(for purpose: Purpose?) -> Effect? {
        guard let purpose else { return nil }
        // Stopping control doesn’t stop the restoration.
        let holds = purpose == .restore ? holds.subtracting([.stopped]) : holds
        return holds.isEmpty ? start() : nil
    }

    private mutating func start() -> Effect? {
        guard phase == .idle else { return nil }
        phase = .starting
        return .start
    }

    private mutating func stop() -> Effect? {
        guard phase == .starting || phase == .active else { return nil }
        phase = .stopping
        return .stop
    }
}
