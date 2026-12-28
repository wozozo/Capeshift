import AppKit
import CommandAPI
import CoreAudio
import SwiftUI

enum HoldMode: String, Codable, CaseIterable {
    case talk = "Push to Talk"
    case mute = "Push to Mute"
}

/// Keep the original device even if macOS changes the default during a press.
struct MicrophoneEndpoint {
    let name: String
    let current: () -> Bool
    let read: () throws -> Bool
    let write: (Bool) throws -> Void
    var sample: (@Sendable () async -> Bool?)?

    static func input() throws -> Self {
        let control = try AudioControl(.input)
        guard control.supportsMute, let uid = stringProperty(control.device, kAudioDevicePropertyDeviceUID)
        else { throw Failure.message("This input doesn’t support microphone mute.") }
        let name = stringProperty(control.device, kAudioObjectPropertyName) ?? "Microphone"
        func present() -> Bool { stringProperty(control.device, kAudioDevicePropertyDeviceUID) == uid }
        return Self(name: name, current: { (try? AudioControl(.input).device) == control.device && present() },
            read: {
                guard present() else { throw Failure.message(name + " disconnected.") }
                return try control.muted()
            }, write: { muted in
                guard present(), muted || (try? AudioControl(.input).device) == control.device
                else { throw Failure.message("The microphone changed.") }
                try control.setMuted(muted)
            }, sample: {
                guard (try? AudioControl(.input).device) == control.device,
                    stringProperty(control.device, kAudioDevicePropertyDeviceUID) == uid else { return nil }
                return try? control.muted()
            })
    }
}

@MainActor public final class Microphone: ObservableObject {
    public static let shortcut = Candidate(Descriptor("audio.hold", "Hold Microphone Key", "mic.badge.plus",
        visible: false, group: "Audio"))
    public var registration: () -> UInt32? = { nil }
    public var keyDown: () -> Bool = { false }
    public var primaryDown: () -> Bool = { false }
    public var indicator: (String?, String) -> Void = { _, _ in }
    public var alert: (String) -> Void = { _ in }
    var endpoint = MicrophoneEndpoint.input
    private var device: MicrophoneEndpoint?
    private var token: UInt32?
    private var timer: Task<Void, Never>?
    private var revision = 0
    private var finalCheck: Task<Void, Never>?
    private var restoreLive = false
    private var missedRelease = false
    private var waitingForKeyUp = false
    private var resumeTalk = false
    private var recoveringRelease = false
    private var needsSecondRead = false
    private var pending: (target: Bool, deadline: ContinuousClock.Instant)?
    public var resetKey: () -> Void = {}
    @Published private(set) var mode: HoldMode?
    @Published private(set) var held = false
    @Published private(set) var muted: Bool?
    @Published private(set) var warning: String?
    @Published private(set) var name = "Default input"

    var status: String { pending != nil ? "Checking mute…" : muted.map { $0 ? "Muted" : "Live" } ?? "Mute unavailable" }

    func start() {
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification] {
            center.addObserver(self, selector: #selector(interrupted), name: name, object: nil)
        }
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(interrupted),
            name: .init("com.apple.screenIsLocked"), object: nil)
    }

    @objc private func interrupted() { interrupt("The session was interrupted.") }

    public func interrupt(_ reason: String) {
        stop(reason + " Hold mode stopped. Check the microphone before continuing.")
    }

    func refresh() {
        guard mode == nil else { check(); return }
        let input = try? endpoint()
        let newName = input?.name ?? (try? AudioControl(.input)).flatMap {
            stringProperty($0.device, kAudioObjectPropertyName)
        } ?? "Default input"
        let state = try? input?.read()
        if name != newName { name = newName }
        if muted != state { muted = state }
    }

    func arm(_ requested: HoldMode) throws {
        guard mode == nil, let registration = registration(), !keyDown() else {
            throw Failure.message("Check the Hold Microphone Key assignment, release the key and leave any secure input field.")
        }
        let input = try endpoint()
        guard input.current() else { throw Failure.message("The microphone changed. Try again.") }
        let previous = try input.read()

        finalCheck?.cancel()
        resetKey()
        name = input.name
        device = input
        token = registration
        muted = previous
        mode = requested
        warning = nil
        if requested == .talk {
            do { try set(true) }
            catch { stop(error.localizedDescription); throw error }
        }
        show()
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
                guard let self else { return }
                if let sample = self.device?.sample {
                    let revision = self.revision
                    let reading = await sample()
                    guard !Task.isCancelled, revision == self.revision else { continue }
                    guard let reading else { self.interrupt("The microphone changed."); return }
                    self.check(sample: reading)
                } else { self.check() }
            }
        }
    }

    public func handle(_ down: Bool) {
        guard let mode, let device else {
            if down { alert("Hold mode is off. Enable it in Audio settings.") }
            return
        }
        guard down != held else { return }
        revision &+= 1
        guard registration() == token, device.current() else {
            stop("Input or shortcut changed. Check the current microphone.")
            return
        }
        missedRelease = false
        waitingForKeyUp = false
        do {
            let actual = try device.read()
            guard pending != nil || actual == muted else { interrupt("Microphone mute changed outside Capeshift."); return }
            if down {
                guard keyDown() else {
                    resetKey()
                    if mode == .mute { alert("Press was too short to verify. Check microphone mute.") }
                    return
                }
                held = true
                if mode == .talk && pending != nil {
                    resumeTalk = true
                    return
                }
                if !recoveringRelease { restoreLive = mode == .mute && !(pending?.target ?? actual) }
                else { recoveringRelease = false; warning = nil }
                try set(mode == .mute)
                if mode == .talk && !keyDown() { try set(true); held = false }
            } else {
                resumeTalk = false
                if mode == .talk { try set(true) }
                else if restoreLive { try set(false) }
                held = false
                restoreLive = false
            }
            show()
        } catch { stop(error.localizedDescription) }
    }

    private func set(_ value: Bool) throws {
        guard let device else { throw Failure.invalid }
        if !value && !device.current() { throw Failure.message("The microphone changed.") }
        guard (pending?.target ?? muted) != value else { return }
        // Queue the opposite write immediately even if the previous change is still in flight.
        needsSecondRead = pending != nil
        pending = (value, .now + .milliseconds(300))
        try device.write(value)
        if try device.read() == value && !needsSecondRead {
            pending = nil
            muted = value
        } else { muted = nil }
    }

    func check(sample: Bool? = nil) {
        guard let device, let mode else { return }
        guard registration() == token, sample != nil || device.current() else {
            stop("Input or shortcut changed. Check the current microphone.")
            return
        }
        if waitingForKeyUp && !primaryDown() {
            waitingForKeyUp = false
            resetKey()
        }
        if held && !keyDown() {
            if mode == .talk {
                // A modifier can come up before Carbon sends the main key release.
                handle(false)
                waitingForKeyUp = primaryDown()
                if !waitingForKeyUp { resetKey() }
                return
            }
            if !primaryDown() {
                if missedRelease {
                    // Only a fresh, complete press and release may restore a previously live mic.
                    held = false
                    recoveringRelease = true
                    resetKey()
                    let message = "Release missed. Staying muted. Press and release the shortcut again."
                    warning = message
                    show()
                    alert(message)
                    return
                }
                missedRelease = true
            }
        } else { missedRelease = false }

        let actual = sample ?? (try? device.read())
        if let change = pending {
            if actual == change.target && !needsSecondRead {
                pending = nil
                muted = change.target
                if resumeTalk {
                    resumeTalk = false
                    if held && keyDown() && mode == .talk && change.target {
                        do { try set(false) }
                        catch { interrupt(error.localizedDescription); return }
                    }
                }
                show()
            } else if ContinuousClock.now >= change.deadline {
                interrupt("Couldn’t verify mute on " + device.name + ".")
            } else {
                needsSecondRead = actual != change.target
            }
        } else if actual == nil || actual != muted {
            interrupt("The microphone changed.")
        }
    }

    public func stop() { stop(nil) }

    private func stop(_ reason: String?) {
        guard let device, let mode else { return }
        timer?.cancel()
        timer = nil
        var message = reason
        if mode == .talk || held || pending != nil {
            do {
                if held || pending != nil { try device.write(true) }
                else if try !device.read() { try device.write(true) }
                if (try? device.read()) != true {
                    finalCheck = Task { [weak self] in
                        for _ in 0..<12 {
                            do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
                            if (try? device.read()) == true { self?.refresh(); return }
                        }
                        guard let self, !Task.isCancelled else { return }
                        let message = "Can’t verify mute on " + device.name + ". Check the microphone now."
                        self.warning = message
                        self.show()
                        self.alert(message)
                    }
                }
            } catch { message = "Can’t verify mute on " + device.name + ". Check the microphone now." }
        }
        resetKey()
        missedRelease = false
        waitingForKeyUp = false
        resumeTalk = false
        recoveringRelease = false
        needsSecondRead = false
        pending = nil
        self.device = nil
        self.mode = nil
        token = nil
        held = false
        restoreLive = false
        warning = message
        refresh()
        show()
        if let message { alert(message) }
    }

    func dismissWarning() { warning = nil; show() }

    private func show() {
        if let warning { indicator("exclamationmark.triangle.fill", warning) }
        else if let mode {
            indicator(pending != nil ? "hourglass" : muted == true ? "mic.slash.fill" : "mic.fill", mode.rawValue + " · " + name + " · " + status)
        } else { indicator(nil, "") }
    }
}
