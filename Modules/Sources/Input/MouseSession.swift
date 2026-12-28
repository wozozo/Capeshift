import CoreGraphics
import Foundation

struct MouseState {
    var unit: [UInt8]
    var mode: Int
    var threshold: Int
    var torque: Int
    var dpi: Int
    var active: Bool
    var warning: String
}

struct MouseConfiguration: Equatable {
    var settings: MousePreferences
    var app: String
    var pid: pid_t?
    var identify: Bool
    var toggles = 0
    var comparePointer = false
}

struct ScrollAxis {
    enum Wheel { case vertical, thumb }
    let wheel: Wheel
    private var samples: [(time: Double, distance: Double)] = []
    private var smoothingReports = false
    private var last = 0.0
    private var pending = 0.0
    private(set) var modifiers: CGEventFlags = []
    private var sign = 0.0

    init(_ wheel: Wheel) { self.wheel = wheel }

    mutating func move(
        _ amount: Double, at now: Double, settings: MouseScroll, resolution: Double = 1, modifiers: CGEventFlags = []
    ) {
        guard amount != 0 else { return }
        let elapsed = now - last
        // Do not carry momentum or acceleration from scrolling into zoom, or vice versa.
        if amount * sign < 0 || modifiers != self.modifiers {
            self.modifiers = modifiers
            pending = 0
            samples.removeAll(keepingCapacity: true)
        }
        let rate: Double
        var movement = amount
        let filter = wheel == .vertical && settings.discrete == true && settings.smooth && resolution > 1
        if filter != smoothingReports {
            smoothingReports = filter
            samples.removeAll(keepingCapacity: true)
        }
        switch wheel {
        case .vertical where filter:
            // Smooth the last eight reports, starting from rest. Keep isolated single counts responsive.
            if elapsed > 0.2 { samples.removeAll(keepingCapacity: true) }
            let warmedUp = samples.count == 8
            if warmedUp { samples.removeFirst() }
            samples.append((now, abs(amount)))
            let distance = samples.reduce(0.0) { $0 + $1.distance }
            movement = copysign(max(distance / 8, 1 / resolution), amount)
            // Fit the initial ramp separately from sustained motion. Limit gain on large flicks.
            if warmedUp {
                let limit = min(2.6, max(2, 13 / distance))
                rate = min(limit, max(0, distance - 1.7) * 1.4)
            } else {
                rate = min(1.8, max(0, distance - 1.9) * 0.65)
            }
        case .vertical:
            // Measure detents over 100 ms so closely spaced HID reports don't spike the gain.
            // MX Master 4: 15 counts per detent, nearly constant gain up to ~350 counts/s.
            samples.removeAll { $0.time <= now - 0.1 }
            samples.append((now, abs(amount)))
            let detents = samples.reduce(0.0) { $0 + $1.distance }
            rate = min(4, max(0, detents - 35.0 / 15) / 2)
        case .thumb:
            if elapsed > 0.2 { pending = 0 }
            rate = elapsed > 0 && elapsed < 0.2 ? min(4, abs(amount) / (elapsed * 20)) : 0
        }
        // Raise the low-speed floor without increasing the maximum gain.
        let floor = wheel == .vertical ? min(settings.lowSpeedBoost ?? 0, 4 * settings.acceleration) : 0
        let gain = 1 + max(floor, settings.acceleration * rate)
        pending += movement * (settings.reversed ? -1 : 1) * 36 * settings.speed * gain
        pending = min(2000, max(-2000, pending))
        sign = amount
        last = now
    }

    mutating func take(smooth: Bool) -> Int32 {
        let fraction = wheel == .vertical ? 0.65 : 0.4
        let pixels = Int32(smooth && !smoothingReports && abs(pending) > 3 ? pending * fraction : pending)
        pending -= Double(pixels)
        return pixels
    }
}

// Synchronous HID++ requests pump this private run loop. Callbacks only enqueue input, never another request.
final class MouseSession: Thread {
    enum Event {
        case state(MouseState)
        case press(MouseButton, MouseConfiguration)
        case scroll(Int32, Int32, CGEventFlags, MouseConfiguration)
        case finished(MouseRecovery, Error?)
    }
    private let lock = NSLock()
    // Thread.cancel() can skip main entirely, leaving termination waiting for a completion.
    private var stopRequested = false
    var stopping: Bool { lock.withLock { stopRequested } }
    func stop() { lock.withLock { stopRequested = true } }

    private let releaseShift: Bool
    private var next: MouseConfiguration
    private var recovery: MouseRecovery
    private let save: (MouseRecovery) throws -> Void
    private let output: (Event) -> Void
    private var edges = MouseEdges()
    private var presses = [(MouseButton, MouseConfiguration)]()
    static let scrollModifiers: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand]
    private var vertical = ScrollAxis(.vertical)
    private var horizontal = ScrollAxis(.thumb)
    private var applied: MouseConfiguration?
    private var buttonsDeferred = false
    private var pointerWarning: String?
    private var dpiWarning: String?
    private var lastMode: Int?
    private var lastReport = 0.0
    private var multiplier = 1.0
    private var thumbScale = 1.0
    private var now: Double { ProcessInfo.processInfo.systemUptime }

    init(
        _ configuration: MouseConfiguration, recovery: MouseRecovery, releaseShift: Bool = false,
        save: @escaping (MouseRecovery) throws -> Void, output: @escaping (Event) -> Void
    ) {
        self.releaseShift = releaseShift
        next = configuration
        self.recovery = recovery
        self.save = save
        self.output = output
        super.init()
        name = "Capeshift.Mouse"
    }

    func update(_ config: MouseConfiguration) { lock.withLock { next = config } }

    override func main() {
        var failure: Error?
        do {
            guard !stopping else { throw CancellationError() }
            let receiver = try BoltReceiver()
            let initial = lock.withLock { next }
            let bound = initial.settings.enabled ? initial.settings.unit : nil
            try receiver.discover(bound: recovery.needed ? recovery.unit : bound) { self.stopping }
            guard !stopping else { throw CancellationError() }
            if recovery.changes.contains(where: { $0.field.isPointer }) {
                recovery.bindPointer(try receiver.openPointer().id)
                try save(recovery)
            }
            if recovery.needed { try recovery.restore(on: receiver, save: save) }
            recovery.unit = receiver.unit
            if initial.settings.enabled {
                guard initial.settings.unit == receiver.unit else { throw MouseError.disconnected }
                do { try run(receiver) } catch {
                    failure = error
                }
                applied = nil
                try recovery.restore(on: receiver, save: save)
            } else {
                try publish(receiver, active: false)
            }
        } catch { failure = error }
        output(.finished(recovery, failure))
    }

    private func publish(_ device: BoltReceiver, active: Bool) throws {
        let status = try device.read(0x2111, 1)
        lastMode = Int(status[0])
        output(
            .state(
                try MouseState(
                    unit: device.unit, mode: Int(status[0]), threshold: Int(status[1]),
                    torque: Int(status[2]), dpi: device.value(.dpi), active: active,
                    warning: [pointerWarning, dpiWarning].compactMap { $0 }.joined(separator: " "))))
    }

    private func run(_ device: BoltReceiver) throws {
        let count = try device.read(0x1b04, 0)[0]
        guard count <= 32 else { throw MouseError.invalid }
        var reserved = false
        var supported = Set<MouseButton>()
        for i in 0..<count {
            let data = try device.read(0x1b04, 1, [i])
            if let button = MouseButton(rawValue: data.word(0)), data[4] & 0x20 != 0 {
                supported.insert(button)
                if try device.value(.button(button)) != 0 {
                    guard button == .shift else { throw MouseError.conflict }
                    reserved = true
                }
            }
        }
        guard supported.count == MouseButton.allCases.count else { throw MouseError.invalid }
        let wheel = try device.read(0x2121, 0)
        let thumb = try device.read(0x2150, 0)
        multiplier = Double(max(1, wheel[0]))
        thumbScale = Double(thumb.word(0)) / Double(max(1, thumb.word(2)))
        guard try device.value(.vertical) == 0, try device.value(.horizontal) == 0 else {
            throw MouseError.conflict
        }
        if reserved {
            guard releaseShift, !stopping else { throw MouseError.shiftReserved }
            try device.apply(.button(.shift), 0)
            guard try device.value(.button(.shift)) == 0 else { throw MouseError.conflict }
        }
        device.notify = { [weak self] feature, data in self?.receive(feature, data) }
        var check = now + 5
        var fieldIndex = 0
        let interval = 1.0 / 60
        var frame = now
        var handled = 0
        while !stopping {
            guard !device.linkChanged else { throw MouseError.disconnected }
            let config = lock.withLock { next }
            // Only diversion changes wait for button release. Scrolling follows the focused app.
            if config != applied || (buttonsDeferred && edges.held.isEmpty) {
                let changed = config.settings != applied?.settings || config.comparePointer != applied?.comparePointer
                try configure(device, config)
                if config.pid != applied?.pid || config.settings.vertical != applied?.settings.vertical {
                    vertical = ScrollAxis(.vertical)
                }
                if config.pid != applied?.pid || config.settings.horizontal != applied?.settings.horizontal {
                    horizontal = ScrollAxis(.thumb)
                }
                applied = config
                if changed { try publish(device, active: true) }
            }
            var toggles = config.toggles - handled
            handled = config.toggles
            while !presses.isEmpty && !stopping {
                let (button, input) = presses.removeFirst()
                output(.press(button, input))
                if !input.identify && input.settings.action(button, input.app) == .toggle { toggles += 1 }
            }
            while toggles > 0 && !stopping {
                let mode = try device.value(.mode)
                try recovery.set(.mode, 3 - mode, on: device, save: save)
                try publish(device, active: true)
                toggles -= 1
            }
            if now >= check && (now - lastReport > 0.3 || now - check > 10) {
                var refresh = false
                if config.settings.pointer != nil && !config.comparePointer && pointerWarning == nil {
                    do { try device.verifyPointerOwner() } catch MouseError.sharedPointer {
                        try releasePointer(device)
                        pointerWarning = MouseError.sharedPointer.localizedDescription
                        refresh = true
                    }
                } else {
                    try device.verify()
                }
                if try device.value(.mode) != lastMode || refresh { try publish(device, active: true) }
                if recovery.needed {
                    let entry = recovery.changes[fieldIndex % recovery.changes.count]
                    fieldIndex += 1
                    if entry.field != .mode, try device.value(entry.field) != entry.owned {
                        throw MouseError.conflict
                    }
                }
                check = now + 5
            }
            let time = now
            if time >= frame {
                let y = vertical.take(smooth: config.settings.vertical.smooth)
                let x = horizontal.take(smooth: config.settings.horizontal.smooth)
                if x != 0 || y != 0 { output(.scroll(y, x, vertical.modifiers, config)) }
                frame += interval
                if frame <= time { frame = time + interval }
            }
            let wait = frame - now
            if wait > 0 { CFRunLoopRunInMode(.defaultMode, wait, true) }
        }
    }

    private func releasePointer(_ device: BoltReceiver) throws {
        for field in [MouseField.acceleration, .curve, .resolution, .linear] {
            try recovery.set(field, nil, on: device, save: save)
        }
    }

    private func configure(_ device: BoltReceiver, _ config: MouseConfiguration) throws {
        let p = config.settings
        func set(_ field: MouseField, _ target: Int?) throws {
            guard !stopping else { throw CancellationError() }
            if recovery.changes.first(where: { $0.field == field })?.owned != target {
                try recovery.set(field, target, on: device, save: save)
            }
        }
        buttonsDeferred = !edges.held.isEmpty
        if !buttonsDeferred {
            for button in MouseButton.allCases {
                try set(.button(button), config.identify || p.action(button, config.app) != .native ? 1 : nil)
            }
        }
        if p != applied?.settings {
            try set(.vertical, p.vertical.enabled ? 1 : nil)
            try set(.horizontal, p.horizontal.enabled ? 1 : nil)
            try set(.threshold, p.threshold)
            try set(.torque, p.torque)
        }
        if p.pointer != applied?.settings.pointer || config.comparePointer != applied?.comparePointer {
            pointerWarning = nil
            var tuning = config.comparePointer ? nil : p.pointer
            if tuning != nil {
                do { try device.verifyPointerOwner() } catch MouseError.sharedPointer {
                    tuning = nil
                    pointerWarning = MouseError.sharedPointer.localizedDescription
                }
            }
            if let tuning {
                let service = try device.openPointer()
                recovery.bindPointer(service.id)
                if recovery.changes.allSatisfy({ $0.field != .curve }), try service.value(.curve) != -1 {
                    throw MouseError.conflict
                }
                try set(.linear, 0)
                try set(.resolution, tuning.resolution)
                try set(.curve, tuning.curve)
                try set(.acceleration, tuning.index)
            } else {
                try releasePointer(device)
            }
        }
        if p.dpi != applied?.settings.dpi || config.comparePointer != applied?.comparePointer {
            let target = config.comparePointer ? nil : p.dpi
            dpiWarning = nil
            do { try set(.dpi, target) } catch MouseError.invalid where target != nil {
                try recovery.set(.dpi, nil, on: device, save: save)
                dpiWarning = "The mouse rejected the requested DPI. Using the original sensor setting."
            }
        }
    }

    private func receive(_ feature: Int, _ data: [UInt8]) {
        guard let config = applied, !stopping else { return }
        lastReport = now
        switch feature {
        case 0x1b04:
            for button in edges.presses(data) { presses.append((button, config)) }
        case 0x2121 where config.settings.vertical.enabled:
            let delta = Double(Int16(truncatingIfNeeded: data.word(1)))
            let resolution = data[0] & 16 == 0 ? 1 : multiplier
            vertical.move(
                delta / resolution, at: now, settings: config.settings.vertical, resolution: resolution,
                modifiers: CGEventSource.flagsState(.combinedSessionState).intersection(Self.scrollModifiers))
        case 0x2150 where config.settings.horizontal.enabled:
            let delta = Double(Int16(truncatingIfNeeded: data.word(0)))
            horizontal.move(delta * thumbScale, at: now, settings: config.settings.horizontal)
        default: break
        }
    }
}
