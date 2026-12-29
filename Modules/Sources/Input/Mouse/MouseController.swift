import AppKit
import Carbon
import CommandAPI

/// Why control doesn’t work, or why a change was not made.
enum MouseIssue: Equatable {
    case mouse(MouseError), accessibility, message(String)

    init(_ error: Error) {
        switch error {
        case let error as MouseError: self = .mouse(error)
        case Failure.accessibility: self = .accessibility
        default: self = .message(error.localizedDescription)
        }
    }

    var text: String {
        switch self {
        case .mouse(let error): error.localizedDescription
        case .accessibility: Failure.accessibility.localizedDescription
        case .message(let text): text
        }
    }
}

@MainActor public final class MouseController: ObservableObject {
    @Published private(set) var preferences: MousePreferences
    @Published private(set) var state: MouseState?
    @Published private(set) var lifecycle = MouseLifecycle()
    @Published private(set) var recovery: MouseRecovery
    @Published var issue: MouseIssue?
    @Published var selected: MouseButton = .gesture
    @Published private(set) var identifying = false
    @Published private(set) var undo: MousePreferences?
    private let monitor: KeyMonitor
    private let save: (MousePreferences) throws -> Void
    private let journal: (MouseRecovery) throws -> Void
    private let command: (String) -> Void
    private let recording: () -> Bool
    private var session: MouseSession?
    private var observers = [(NotificationCenter, NSObjectProtocol)]()
    private var timer: Timer?
    private var identifyTimer: Timer?
    private var quitting: (() -> Void)?
    private var toggles = 0
    private var comparing = false
    public var enabled: Bool { preferences.enabled }
    var active: Bool { lifecycle.phase == .active }
    var busy: Bool { lifecycle.phase == .starting || lifecycle.phase == .stopping }
    var conflict: Bool {
        NSWorkspace.shared.runningApplications.contains {
            let id = $0.bundleIdentifier?.lowercased() ?? ""
            return id == "jp.plentycom.boa.steermouse" || id.contains("logioptionsplus") || id == "com.logi.optionsplus"
                || id == "com.logi.cp-dev-mgr"
                || id.contains("openlogi")
        }
    }

    public init(
        _ settings: MousePreferences, recovery: MouseRecovery, monitor: KeyMonitor,
        save: @escaping (MousePreferences) throws -> Void,
        journal: @escaping (MouseRecovery) throws -> Void,
        recording: @escaping () -> Bool, command: @escaping (String) -> Void
    ) throws {
        guard settings.valid else { throw MouseError.invalid }
        preferences = settings
        self.recovery = recovery
        self.monitor = monitor
        self.save = save
        self.journal = journal
        self.command = command
        self.recording = recording
        let holds: [(Notification.Name, MouseLifecycle.Event)] = [
            (NSWorkspace.willSleepNotification, .hold(.asleep)), (NSWorkspace.didWakeNotification, .release(.asleep)),
            (NSWorkspace.sessionDidResignActiveNotification, .hold(.sessionInactive)),
            (NSWorkspace.sessionDidBecomeActiveNotification, .release(.sessionInactive)),
        ]
        let locks: [(Notification.Name, MouseLifecycle.Event)] = [
            (Notification.Name("com.apple.screenIsLocked"), .hold(.locked)),
            (Notification.Name("com.apple.screenIsUnlocked"), .release(.locked)),
        ]
        let workspace = NSWorkspace.shared.notificationCenter, distributed = DistributedNotificationCenter.default()
        for (name, event) in holds { observe(name, in: workspace) { $0.interrupted(event) } }
        for (name, event) in locks { observe(name, in: distributed) { $0.interrupted(event) } }
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didLaunchApplicationNotification] {
            observe(name, in: workspace) { $0.appsChanged() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.checkHolds()
                self?.send(.retry)
            }
        }
        if purpose != nil { start() }
    }

    deinit {
        timer?.invalidate()
        for (center, observer) in observers { center.removeObserver(observer) }
        session?.stop()
    }

    private func observe(
        _ name: Notification.Name, in center: NotificationCenter, _ run: @escaping @MainActor (MouseController) -> Void
    ) {
        let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                if let self { run(self) }
            }
        }
        observers.append((center, observer))
    }

    // MARK: Session

    var purpose: MouseLifecycle.Purpose? { enabled ? .control : recovery.needed ? .restore : nil }

    private func interrupted(_ event: MouseLifecycle.Event) {
        // Other utilities may have started or quit meanwhile.
        checkHolds()
        send(event)
    }

    private func appsChanged() {
        if comparing && !NSApp.isActive { comparePointer(false) }
        checkHolds()
        update()
    }

    /// Stops while another utility controls the mouse or the permission is missing, and resumes afterwards.
    private func checkHolds() {
        // Without a purpose, a session only reads the mouse, which needs neither.
        let found: [(hold: MouseLifecycle.Hold, issue: MouseIssue, applies: Bool)] = [
            (.conflict, .mouse(.conflict), purpose != nil && conflict),
            (.untrusted, .accessibility, enabled && !KeyMonitor.isTrusted(prompt: false)),
        ]
        // First, so that ending one doesn’t start a session that the other stops.
        for (hold, issue, applies) in found where applies && !lifecycle.holds.contains(hold) {
            send(.hold(hold))
            self.issue = issue
        }
        for (hold, _, applies) in found where !applies { send(.release(hold)) }
    }

    private func send(_ event: MouseLifecycle.Event, releaseShift: Bool = false) {
        var next = lifecycle
        let effect = next.handle(event, for: purpose)
        // Most retries change nothing, and the settings would draw again.
        if next != lifecycle { lifecycle = next }
        switch event {
        case .hold, .stop:
            identify(false)
            state = nil
        default: break
        }
        switch effect {
        case .start: startSession(releaseShift: releaseShift)
        case .stop: session?.stop()
        case nil: break
        }
    }

    private func startSession(releaseShift: Bool) {
        issue = nil
        toggles = 0
        let worker = MouseSession(configuration, recovery: recovery, releaseShift: releaseShift, save: journal) {
            [weak self] event in
            DispatchQueue.main.async { self?.receive(event) }
        }
        session = worker
        worker.start()
    }

    /// Starts control, or only reads the mouse while control is off.
    func start(releaseShift: Bool = false) {
        checkHolds()
        send(.start, releaseShift: releaseShift)
        if lifecycle.holds.contains(.conflict) {
            issue = .mouse(.conflict)
        } else if lifecycle.holds.contains(.untrusted) {
            issue = .accessibility
        }
    }

    func enable() {
        guard let state else { return start() }
        guard !conflict else {
            issue = .mouse(.conflict)
            return
        }
        guard KeyMonitor.isTrusted(prompt: true) else {
            issue = .accessibility
            return
        }
        edit {
            $0.enabled = true
            $0.unit = state.unit
        }
        if enabled { start() }
        undo = nil
    }

    /// Restores the mouse and leaves control off.
    public func stop() {
        edit { $0.enabled = false }
        send(.stop)
        undo = nil
    }

    public func terminate(_ completion: @escaping () -> Void) {
        guard session != nil else {
            completion()
            return
        }
        quitting = completion
        send(.hold(.quitting))
    }

    func discardRecovery() {
        guard !enabled, session == nil, recovery.needed else { return }
        do {
            try journal(MouseRecovery())
            recovery = MouseRecovery()
            state = nil
            start()
        } catch { issue = MouseIssue(error) }
    }

    // MARK: Settings

    private var configuration: MouseConfiguration {
        let front = NSWorkspace.shared.frontmostApplication
        return MouseConfiguration(
            settings: preferences, app: front?.bundleIdentifier ?? "", pid: front?.processIdentifier,
            identify: identifying, toggles: toggles, comparePointer: comparing)
    }

    private func update() { if enabled { session?.update(configuration) } }

    func edit(_ change: (inout MousePreferences) -> Void) {
        var next = preferences
        change(&next)
        guard next != preferences else { return }
        guard next.valid else {
            issue = .message("Unsupported mouse setting or shortcut. The change was not saved.")
            return
        }
        do {
            try save(next)
            undo = preferences
            preferences = next
            issue = nil
            update()
        } catch { issue = MouseIssue(error) }
    }

    func comparePointer(_ held: Bool) {
        guard comparing != held else { return }
        comparing = held
        update()
    }

    func toggleMode() {
        toggles += 1
        update()
    }

    func identify(_ value: Bool) {
        identifyTimer?.invalidate()
        identifying = value
        update()
        if value {
            identifyTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.identify(false) }
            }
        }
    }

    private func canSend(_ config: MouseConfiguration) -> Bool {
        active && enabled && config.pid != nil
            && config.pid == NSWorkspace.shared.frontmostApplication?.processIdentifier
            && config.settings == preferences
    }

    func receive(_ event: MouseSession.Event) {
        switch event {
        case .state(let state):
            guard lifecycle.phase != .stopping else { return }
            self.state = state
            if state.active { send(.activated) }
        case .finished(let recovery, let reason):
            let stopped = lifecycle.phase == .stopping
            session = nil
            self.recovery = recovery
            comparing = false
            identify(false)
            if stopped || reason != nil { state = nil }
            var failure: MouseLifecycle.Failure?
            // After a stop, it only matters whether the mouse got its settings back.
            if let reason, !stopped || recovery.needed {
                if reason is CancellationError {
                    failure = .temporary
                } else {
                    issue = MouseIssue(reason)
                    failure = (reason as? MouseError)?.retryable == true ? .temporary : .permanent
                }
            }
            send(.finished(failure))
            quitting?()
        case .press(let button, let input):
            guard active else { return }
            if selected != button { selected = button }
            if input.identify || identifying {
                identify(false)
                return
            }
            monitor.mouseBoundary { [weak self] in
                guard let self, self.canSend(input), !self.recording(), !IsSecureEventInputEnabled() else { return }
                switch input.settings.action(button, input.app) {
                case .key(let stroke):
                    do { try Input.send(stroke) } catch { issue = MouseIssue(error) }
                case .command(let id): self.command(id)
                default: break
                }
            }
        case .scroll(let y, let x, let modifiers, let input):
            guard canSend(input) else { return }
            let flags = CGEventSource.flagsState(.combinedSessionState)
            // Discard delayed vertical motion if the keys changed since the wheel report.
            let vertical = flags.intersection(MouseSession.scrollModifiers) == modifiers ? y : 0
            guard vertical != 0 || x != 0 else { return }
            let zoom = vertical != 0 && !modifiers.isEmpty ? MouseScrollOutput.zoomModifiers() : []
            MouseScrollOutput.events(
                y: vertical, x: x, settings: input.settings.vertical, flags: flags, zoomModifiers: zoom
            ) { $0.post(tap: .cgSessionEventTap) }
        }
    }
}
