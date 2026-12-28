import AppKit
import Carbon
import CommandAPI
import IOKit.hidsystem

@MainActor public final class MouseController: ObservableObject {
    @Published private(set) var preferences: MousePreferences
    @Published private(set) var state: MouseState?
    @Published private(set) var busy = false
    @Published private(set) var recovery: MouseRecovery
    @Published var error: String?
    @Published var selected: MouseButton = .gesture
    @Published private(set) var identifying = false
    @Published private(set) var undo: MousePreferences?
    private let monitor: KeyMonitor
    private let save: (MousePreferences) throws -> Void
    private let journal: (MouseRecovery) throws -> Void
    private let command: (String) -> Void
    private let recording: () -> Bool
    private var session: MouseSession?
    private var observers = [NSObjectProtocol]()
    private var timer: Timer?
    private var identifyTimer: Timer?
    private var sleeping = false
    private var locked = false
    private var lockObservers = [NSObjectProtocol]()
    private var quitting: (() -> Void)?
    private var toggles = 0
    private var comparing = false
    private(set) var retry = false
    public var enabled: Bool { preferences.enabled }
    var active: Bool { state?.active == true && !busy }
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
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [
            NSWorkspace.didActivateApplicationNotification, NSWorkspace.willSleepNotification,
            NSWorkspace.didWakeNotification, NSWorkspace.sessionDidResignActiveNotification,
            NSWorkspace.sessionDidBecomeActiveNotification, NSWorkspace.didLaunchApplicationNotification,
        ] {
            observers.append(
                workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.workspaceChanged(name) }
                })
        }
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            lockObservers.append(
                DistributedNotificationCenter.default().addObserver(
                    forName: Notification.Name(name), object: nil, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.locked = name == "com.apple.screenIsLocked"
                        if self.locked {
                            self.stop()
                        } else {
                            self.retry = true
                            self.check()
                        }
                    }
                })
        }
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        if enabled || recovery.needed { start() }
    }

    deinit {
        timer?.invalidate()
        for observer in lockObservers { DistributedNotificationCenter.default().removeObserver(observer) }
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        session?.stop()
    }

    private func workspaceChanged(_ name: Notification.Name) {
        switch name {
        case NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification:
            sleeping = true
            stop()
        case NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification:
            sleeping = false
            retry = true
            check()
        default:
            if comparing && !NSApp.isActive { comparePointer(false) }
            if enabled && session != nil && conflict {
                stop()
                error = MouseError.conflict.localizedDescription
            } else {
                update()
            }
        }
    }

    private func check() {
        guard !sleeping, !locked, quitting == nil else { return }
        if active && (conflict || !KeyMonitor.isTrusted(prompt: false)) {
            stop()
            retry = true
        }
        if retry && (enabled || recovery.needed) && session == nil && !conflict {
            start()
        }
    }

    private var configuration: MouseConfiguration {
        let front = NSWorkspace.shared.frontmostApplication
        return MouseConfiguration(
            settings: preferences, app: front?.bundleIdentifier ?? "", pid: front?.processIdentifier,
            identify: identifying, toggles: toggles, comparePointer: comparing)
    }

    func start(releaseShift: Bool = false) {
        guard session == nil, !sleeping, !locked, quitting == nil else { return }
        if enabled || recovery.needed {
            guard !conflict else {
                error = MouseError.conflict.localizedDescription
                return
            }
            guard !enabled || KeyMonitor.isTrusted(prompt: false) else {
                error = Failure.accessibility.localizedDescription
                return
            }
        }
        busy = true
        retry = false
        error = nil
        toggles = 0
        let worker = MouseSession(configuration, recovery: recovery, releaseShift: releaseShift, save: journal) {
            [weak self] event in
            DispatchQueue.main.async { self?.receive(event) }
        }
        session = worker
        worker.start()
    }

    private func update() { if enabled { session?.update(configuration) } }

    func edit(_ change: (inout MousePreferences) -> Void) {
        var next = preferences
        change(&next)
        guard next != preferences else { return }
        guard next.valid else {
            error = "Unsupported mouse setting or shortcut. The change was not saved."
            return
        }
        do {
            try save(next)
            undo = preferences
            preferences = next
            error = nil
            update()
        } catch { self.error = error.localizedDescription }
    }

    public func setEnabled(_ on: Bool) {
        if on {
            guard let state else {
                start()
                return
            }
            guard !conflict else {
                error = MouseError.conflict.localizedDescription
                return
            }
            guard KeyMonitor.isTrusted(prompt: true) else {
                error = Failure.accessibility.localizedDescription
                return
            }
            edit {
                $0.enabled = true
                $0.unit = state.unit
            }
            if enabled { start() }
        } else {
            edit { $0.enabled = false }
            stop()
        }
        undo = nil
    }

    public func terminate(_ completion: @escaping () -> Void) {
        guard session != nil else {
            completion()
            return
        }
        quitting = completion
        stop()
    }

    private func stop() {
        identifyTimer?.invalidate()
        identifying = false
        retry = !enabled && recovery.needed
        state = nil
        busy = session != nil
        session?.stop()
    }

    func discardRecovery() {
        guard !enabled, session == nil, recovery.needed else { return }
        do {
            try journal(MouseRecovery())
            recovery = MouseRecovery()
            retry = false
            error = nil
            state = nil
            start()
        } catch { self.error = error.localizedDescription }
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
        active && enabled && !locked && !sleeping && config.pid != nil
            && config.pid == NSWorkspace.shared.frontmostApplication?.processIdentifier
            && config.settings == preferences
    }

    func receive(_ event: MouseSession.Event) {
        switch event {
        case .state(let state):
            guard session?.stopping == false else { return }
            self.state = state
            if state.active { busy = false }
        case .finished(let recovery, let reason):
            let cancelled = session?.stopping == true
            session = nil
            busy = false
            self.recovery = recovery
            comparing = false
            identifyTimer?.invalidate()
            identifying = false
            if cancelled || reason != nil { state = nil }
            if cancelled && recovery.needed && reason is CancellationError {
                retry = true
            } else if let reason, !cancelled || recovery.needed {
                error = reason.localizedDescription
                retry = (reason as? MouseError)?.retryable == true
            }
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
                    do { try send(stroke) } catch { self.error = error.localizedDescription }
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
            let zoom = vertical != 0 && !modifiers.isEmpty ? Self.scrollZoomModifiers() : []
            Self.scrollEvents(
                y: vertical, x: x, settings: input.settings.vertical, flags: flags, zoomModifiers: zoom
            ) { $0.post(tap: .cgSessionEventTap) }
        }
    }

    static func scrollZoomModifiers() -> CGEventFlags {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard service != 0 else { return [] }
        defer { IOObjectRelease(service) }
        let parameters = IORegistryEntryCreateCFProperty(
            service, kIOHIDParametersKey as CFString, nil, 0
        )?.takeRetainedValue() as? [String: Any]
        return CGEventFlags(rawValue: parameters?[kIOHIDScrollZoomModifierMaskKey] as? UInt64 ?? 0)
    }

    static func scrollEvents(
        y: Int32, x: Int32, settings: MouseScroll, flags: CGEventFlags, zoomModifiers: CGEventFlags, send: (CGEvent) -> Void
    ) {
        let discrete = settings.discrete == true
        let required = zoomModifiers.intersection(MouseSession.scrollModifiers)
        let zoom = !required.isEmpty && flags.intersection(MouseSession.scrollModifiers) == required
        func emit(_ vertical: Int32, _ horizontal: Int32, asLines: Bool) {
            guard let event = CGEvent(
                scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                wheel1: vertical, wheel2: horizontal, wheel3: 0)
            else { return }
            // Keep Quartz's fractional line delta for movements smaller than one line.
            if asLines { event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 0) }
            event.flags = flags
            // Diverted wheel reports bypass the HID system's conversion to screen zoom.
            if zoom && vertical != 0 { event.type = CGEventType(rawValue: UInt32(NX_ZOOM))! }
            send(event)
        }
        // The continuous flag applies to the entire event, including the thumb wheel.
        if (discrete || zoom) && y != 0 {
            // Zoom follows the physical wheel, independent of the scroll direction preference.
            emit(zoom && settings.reversed ? -y : y, 0, asLines: discrete)
            if x != 0 { emit(0, x, asLines: false) }
        } else {
            emit(y, x, asLines: false)
        }
    }
}
