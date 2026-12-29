import AppKit
import Carbon
import CommandAPI
import SwiftUI

struct TimeoutWindow {
    private var times: [TimeInterval] = []

    mutating func shouldRetry(at now: TimeInterval) -> Bool {
        times.removeAll { now - $0 >= 10 }
        times.append(now)
        return times.count < 3
    }
}

private struct KeyConfiguration {
    var layer: LayerState? { didSet { layerRevision += 1 } }
    private(set) var layerRevision = 0
    var rules = [RemapRule]()
    var recording = false
    // nil while expansion isn't allowed. Every assignment makes the worker forget what was typed.
    var keywords: Set<String>? { didSet { keywordRevision += 1 } }
    private(set) var keywordRevision = 0
    // Read on the main thread, so the worker can tell what a remapped key types without waiting for it.
    var layout: KeyLayout?
    // Advanced when the front app or a Capeshift key window takes the keyboard,
    // so held typing is discarded instead of reaching it.
    var focusRevision = 0

    var cleaning: CleaningRequest?

    var needed: Bool { cleaning != nil || layer != nil || !rules.isEmpty || recording || keywords != nil }
}

// The event tap and its state live exclusively on a dedicated run loop.
private final class KeyWorker: Thread {
    struct Output {
        let command: (String) -> Void
        let hint: (Bool) -> Void
        let recorded: (Recorded) -> Void
        let match: ((UUID, String)) -> Void
        let discarded: () -> Void
        let cleaning: ((UUID, CleaningUpdate)) -> Void
        let failure: () -> Void
    }

    private struct Job {
        let run: () -> Void
        let abandon: () -> Void
    }

    private let lock = NSLock()
    private var pending: KeyConfiguration?
    private var jobs = [Job]()
    private var closed = false
    private var layerRevision: Int
    private var keywordRevision: Int
    private var focusRevision: Int
    private var pipeline: KeyPipeline
    private var gate: ExpansionGate<CGEvent>
    private var layout: KeyLayout?
    private var hold: UUID?
    private var holdTimer: Timer?
    private let output: Output
    private var timer: Timer?
    private var timeouts = TimeoutWindow()
    private var port: CFMachPort?
    private var finishing = false
    private var request: CleaningRequest?
    private var lastRequest: UUID?
    private var cleaning = CleaningFilter()
    private var cleaningTimer: Timer?
    private var watchdog: DispatchSourceTimer?
    private var heartbeat: TimeInterval = 0

    init(_ configuration: KeyConfiguration, output: Output) {
        request = configuration.cleaning
        layerRevision = configuration.layerRevision
        keywordRevision = configuration.keywordRevision
        focusRevision = configuration.focusRevision
        pipeline = KeyPipeline(
            layer: configuration.layer, rules: configuration.rules, recording: configuration.recording)
        gate = ExpansionGate(configuration.keywords ?? [])
        layout = configuration.layout
        self.output = output
        super.init()
        name = "Capeshift.Keys"
    }

    // Adopted on this thread as soon as it runs, or by the next event, so a change never drops the tap.
    func update(_ configuration: KeyConfiguration) {
        lock.withLock { pending = configuration }
        _ = submit({ [weak self] in self?.adoptPending(via: nil) }, abandon: {})
    }

    // A thread cancelled before it starts never runs main, so its jobs are abandoned here.
    func stop() {
        cancel()
        if !isExecuting { close() }
    }

    // Runs `job` on this thread between events, or `abandon` instead once the thread is done.
    // Returns false, running neither, when the thread has already ended.
    func submit(_ job: @escaping () -> Void, abandon: @escaping () -> Void) -> Bool {
        let accepted = lock.withLock {
            guard !closed else { return false }
            jobs.append(Job(run: job, abandon: abandon))
            return true
        }
        if accepted { perform(#selector(runJobs), on: self, with: nil, waitUntilDone: false) }
        return accepted
    }

    @objc private func runJobs() {
        for job in takeJobs() { isCancelled ? job.abandon() : job.run() }
    }

    private func takeJobs() -> [Job] {
        lock.withLock {
            defer { jobs.removeAll() }
            return jobs
        }
    }

    private func close() {
        let left = lock.withLock {
            closed = true
            defer { jobs.removeAll() }
            return jobs
        }
        for job in left { job.abandon() }
    }

    // A swallowed key's release must not reach other apps either.
    private var draining: Bool { pipeline.draining || gate.swallowing || cleaning.draining }

    override func main() {
        defer { close() }
        let types: [CGEventType] = [
            .keyDown, .keyUp, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel,
        ]
        guard
            let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                eventsOfInterest: types.reduce(0) { $0 | (1 << $1.rawValue) },
                callback: { proxy, type, event, pointer in
                    guard let pointer else { return Unmanaged.passUnretained(event) }
                    let worker = Unmanaged<KeyWorker>.fromOpaque(pointer).takeUnretainedValue()
                    return worker.filter(type, event, proxy)
                }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        else {
            output.failure()
            return
        }
        port = tap
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .defaultMode)
        CGEvent.tapEnable(tap: tap, enable: true)
        if let request { arm(request) }
        defer { cleaningTimer?.invalidate(); watchdog?.cancel() }
        while !isCancelled {
            autoreleasepool { _ = CFRunLoopRunInMode(.defaultMode, 1, false) }
        }
        clear()
        CFMachPortInvalidate(tap)
        port = nil
    }

    private func arm(_ next: CleaningRequest) {
        guard next.id != lastRequest, let port else { return }
        lastRequest = next.id
        request = next
        cleaningTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.checkCleaning()
        }
        let watch = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        lock.withLock { heartbeat = ProcessInfo.processInfo.systemUptime }
        watch.schedule(deadline: .now() + 1, repeating: 1)
        watch.setEventHandler { [weak self] in
            guard let self else { return }
            let stalled = lock.withLock {
                self.heartbeat > 0 && ProcessInfo.processInfo.systemUptime - self.heartbeat > 2
            }
            if stalled {
                CGEvent.tapEnable(tap: port, enable: false)
                cancel()
                output.failure()
            }
        }
        watchdog = watch
        watch.resume()
    }

    private func coversKeyboard() -> Bool {
        var count: UInt32 = 0
        guard CGGetEventTapList(0, nil, &count) == .success, count > 0 else { return false }
        var taps = Array(repeating: CGEventTapInformation(), count: Int(count))
        guard CGGetEventTapList(count, &taps, &count) == .success else { return false }
        let keys: [CGEventType] = [.keyDown, .keyUp, .flagsChanged]
        let mask = keys.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        return taps.contains {
            $0.tappingProcess == getpid() && $0.enabled && $0.tapPoint == .cgSessionEventTap
                && $0.options == .defaultTap && $0.eventsOfInterest & mask == mask
        }
    }

    private func checkCleaning() {
        guard let request else { return }
        let now = ProcessInfo.processInfo.systemUptime
        lock.withLock { heartbeat = now }
        guard let port, CGEvent.tapIsEnabled(tap: port), AXIsProcessTrusted(), !IsSecureEventInputEnabled() else {
            return resume("Keyboard monitoring unavailable. Check Accessibility and Secure Input.")
        }
        if let deadline = cleaning.deadline {
            if now >= deadline { resume() }
            return
        }
        guard now - request.requested < 3 else { return resume("Release all keys and try again.") }
        guard !(0..<128).contains(where: {
            $0 != kVK_CapsLock && CGEventSource.keyState(.combinedSessionState, key: CGKeyCode($0))
        }) else { return }
        guard coversKeyboard() else { return resume("Couldn’t monitor all keyboard events.") }
        discard()
        gate = ExpansionGate(gate.keywords)
        release(pipeline.reset(), via: nil)
        hideHint()
        cleaning.start(seconds: request.duration.rawValue, now: now)
        if let deadline = cleaning.deadline { output.cleaning((request.id, .started(deadline))) }
    }

    func resume(_ error: String? = nil) {
        guard let request else { return }
        self.request = nil
        cleaning.stop(now: ProcessInfo.processInfo.systemUptime)
        cleaningTimer?.invalidate()
        cleaningTimer = nil
        lock.withLock { heartbeat = 0 }
        watchdog?.cancel()
        watchdog = nil
        output.cleaning((request.id, .ended(error)))
    }

    // Stops now, or once consumed keys are released. A release can be missed, so the wait is bounded.
    @objc func finish() {
        adoptPending(via: nil)
        flush(via: nil)
        finishing = true
        if draining {
            finishAfterDrain(in: 5)
        } else {
            cancel()
        }
    }

    private func finishAfterDrain(in delay: TimeInterval) {
        Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            guard let self else { return }
            let remaining = cleaning.drainUntil - ProcessInfo.processInfo.systemUptime
            if cleaning.draining, remaining > 0 { finishAfterDrain(in: remaining) }
            else { cancel() }
        }
    }

    func mouseBoundary() {
        adoptPending(via: nil)
        flush(via: nil)
        _ = pipeline.handle(KeyInput(kind: .pointer, key: 0, modifiers: [], repeating: false, time: 0))
        pipeline.layer?.cancelTap()
        hideHint()
    }

    @objc func clear() {
        adoptPending(via: nil)
        flush(via: nil)
        release(pipeline.reset(), via: nil)
        hideHint()
    }

    // Deletes the typed keyword except its held last key, then pastes, with no event in between.
    func commit(_ id: UUID, deleting count: Int) -> Bool {
        guard id == hold,
            let events = pressing(Array(repeating: KeyStroke(kVK_Delete), count: count) + [.paste]),
            gate.commit()
        else { return false }
        post(events, via: nil)
        startHoldTimer(HoldLimit.commit)
        return true
    }

    func end(_ id: UUID, _ ending: Expander.Ending) {
        guard id == hold else { return }
        switch ending {
        case .replay: break
        case .moveLeft(let count): post(movingLeft(count), via: nil)
        case .retype(let text): post(typing(text), via: nil)
        }
        flush(via: nil)
    }

    private func startHold(_ keyword: String) {
        let id = UUID()
        hold = id
        startHoldTimer(HoldLimit.match)
        output.match((id, keyword))
    }

    private func startHoldTimer(_ interval: TimeInterval) {
        holdTimer?.invalidate()
        holdTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            // A front app change that isn't adopted yet must discard, not deliver.
            self?.adoptPending(via: nil)
            self?.flush(via: nil)
        }
    }

    private func stopHold() {
        holdTimer?.invalidate()
        holdTimer = nil
        hold = nil
    }

    // Ends any hold, delivering the held keys in order, and forgets what was typed.
    private func flush(via proxy: CGEventTapProxy?) {
        stopHold()
        post(gate.end(), via: proxy)
    }

    // The keys were meant for the app that was in front, so they must not reach the new one.
    private func discard() {
        stopHold()
        // Dropping the last key like a commit keeps its repeats out of the new app too.
        let dropped = gate.commit()
        if !gate.end().isEmpty || dropped { output.discarded() }
    }

    private func hideHint() {
        timer?.invalidate()
        timer = nil
        output.hint(false)
    }

    // Posted after this tap, so a released key is never remapped again.
    // Held keys go first through the same point, so a release never overtakes its press.
    private func release(_ strokes: [KeyStroke], via proxy: CGEventTapProxy?) {
        guard !strokes.isEmpty else { return }
        flush(via: proxy)
        post(strokes.compactMap { keyEvent($0, down: false) }, via: proxy)
    }

    private func adoptPending(via proxy: CGEventTapProxy?) {
        guard let next = lock.withLock({
            defer { pending = nil }
            return pending
        }) else { return }
        if let next = next.cleaning {
            if next.id != lastRequest { arm(next) }
        } else { resume() }
        if next.focusRevision != focusRevision {
            focusRevision = next.focusRevision
            discard()
        }
        if next.keywordRevision != keywordRevision {
            keywordRevision = next.keywordRevision
            flush(via: proxy)
            gate.keywords = next.keywords ?? []
        }
        layout = next.layout
        if next.rules != pipeline.rules {
            release(pipeline.releaseRemaps(), via: proxy)
            pipeline.rules = next.rules
        }
        if next.layerRevision != layerRevision {
            layerRevision = next.layerRevision
            pipeline.layer = next.layer
            hideHint()
        }
        // Recording bypasses expansion, so nothing may stay held behind it.
        if next.recording != pipeline.recording { flush(via: proxy) }
        pipeline.recording = next.recording
    }

    private func filter(_ type: CGEventType, _ event: CGEvent, _ proxy: CGEventTapProxy) -> Unmanaged<CGEvent>? {
        let original = Unmanaged.passUnretained(event)
        guard !isCancelled else {
            flush(via: proxy)
            return original
        }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            resume("Keyboard monitoring was interrupted.")
            clear()
            if type == .tapDisabledByTimeout, timeouts.shouldRetry(at: ProcessInfo.processInfo.systemUptime),
                let port
            {
                CGEvent.tapEnable(tap: port, enable: true)
            } else {
                cancel()
                output.failure()
            }
            return original
        }
        let held = pipeline.layer?.holding == true
        adoptPending(via: proxy)
        defer { if finishing && !draining { cancel() } }
        let kind: KeyInput.Kind =
            switch type {
            case .keyDown: .down
            case .keyUp: .up
            case .flagsChanged: .modifier
            default: .pointer
            }
        let input = KeyInput(
            kind: kind, key: Int(event.getIntegerValueField(.keyboardEventKeycode)),
            modifiers: ModifierKeys(event.flags),
            repeating: event.getIntegerValueField(.keyboardEventAutorepeat) != 0, time: event.timestamp)
        if cleaning.deadline != nil || cleaning.draining {
            let active = cleaning.deadline != nil
            let consumed = cleaning.consume(input, now: ProcessInfo.processInfo.systemUptime)
            if active && cleaning.deadline == nil { resume() }
            if consumed { return nil }
            if cleaning.deadline != nil { return original }
        }
        let effect = pipeline.handle(input)
        release(pipeline.takeStale(), via: proxy)
        let holding = pipeline.layer?.holding == true
        if !held && holding {
            timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) { [weak self] _ in
                self?.output.hint(true)
            }
        } else if held && !holding {
            hideHint()
        }
        switch effect {
        case .pass:
            let delivered = type == .scrollWheel || letThrough(input, event, text: typedText(event), via: proxy)
            return delivered ? original : nil
        case .consume: return nil
        case .invoke(let command):
            flush(via: proxy)
            output.command(command)
            return nil
        case .recorded(let recorded):
            output.recorded(recorded)
            // A modifier release must still reach other apps.
            return kind == .modifier ? original : nil
        case .replace(let stroke):
            guard let next = keyEvent(stroke, down: kind == .down, like: event) else { return original }
            // Expansion judges the key that apps will see. The new event's own text ignores its modifiers.
            let delivered = KeyInput(
                kind: kind, key: Int(stroke.key), modifiers: ModifierKeys(next.flags), repeating: input.repeating,
                time: input.time)
            let text = layout?.text(stroke) ?? ""
            return letThrough(delivered, next, text: text, via: proxy) ? Unmanaged.passRetained(next) : nil
        case .append(let stroke):
            flush(via: proxy)
            // Modifiers still arrive here during secure input, unlike other keys.
            guard !IsSecureEventInputEnabled(), let copy = event.copy() else { return original }
            copy.tapPostEvent(proxy)
            keyEvent(stroke, down: true)?.tapPostEvent(proxy)
            keyEvent(stroke, down: false)?.tapPostEvent(proxy)
            return nil
        }
    }

    // Returns whether `event`, which is about to reach other apps, should go on now.
    private func letThrough(
        _ input: KeyInput, _ event: CGEvent, text: @autoclosure () -> String, via proxy: CGEventTapProxy
    ) -> Bool {
        guard !gate.keywords.isEmpty && !pipeline.recording || gate.swallowing else { return true }
        let key = input.kind == .down || input.kind == .up
        switch gate.handle(input, text: input.kind == .down ? text() : "", event: key ? event.copy() ?? event : event) {
        case .pass: return true
        case .hold, .drop: return false
        case .match(let keyword):
            startHold(keyword)
            return false
        case .release:
            flush(via: proxy)
            return true
        }
    }
}

private func typedText(_ event: CGEvent) -> String {
    var length = 0
    var units = [UniChar](repeating: 0, count: 8)
    event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &length, unicodeString: &units)
    return String(utf16CodeUnits: units, count: min(length, units.count))
}

// Inside the tap callback, events go right after this tap. Otherwise they go past it.
// Either way neither remapping nor expansion sees them.
private func post(_ events: [CGEvent], via proxy: CGEventTapProxy?) {
    for event in events {
        if let proxy { event.tapPostEvent(proxy) } else { event.post(tap: .cgAnnotatedSessionEventTap) }
    }
}

// A press and release of each stroke, or nil if any can't be made, so nothing is sent half-way.
private func pressing(_ strokes: [KeyStroke]) -> [CGEvent]? {
    var events = [CGEvent]()
    for stroke in strokes {
        guard let down = keyEvent(stroke, down: true), let up = keyEvent(stroke, down: false) else { return nil }
        events += [down, up]
    }
    return events
}

private func movingLeft(_ count: Int) -> [CGEvent] {
    pressing(Array(repeating: KeyStroke(kVK_LeftArrow), count: count)) ?? []
}

private func typing(_ text: String) -> [CGEvent] {
    let units = Array(text.utf16)
    var events = [CGEvent]()
    // Longer strings may be cut short by the event system.
    for start in stride(from: 0, to: units.count, by: 20) {
        let chunk = Array(units[start..<min(start + 20, units.count)])
        for down in [true, false] {
            guard let event = keyEvent(KeyStroke(kVK_ANSI_A), down: down) else { continue }
            event.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
            events.append(event)
        }
    }
    return events
}

private extension KeyStroke {
    static let paste = KeyStroke(kVK_ANSI_V, cmdKey)
    static let copy = KeyStroke(kVK_ANSI_C, cmdKey)
}

private func keyEvent(_ stroke: KeyStroke, down: Bool, like original: CGEvent? = nil) -> CGEvent? {
    guard let event = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(stroke.key), keyDown: down) else {
        return nil
    }
    var flags = ModifierKeys.eventFlags(stroke.modifiers)
    switch Int(stroke.key) {
    case kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow:
        flags.formUnion([.maskNumericPad, .maskSecondaryFn])
    case kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown:
        flags.insert(.maskSecondaryFn)
    default: break
    }
    event.flags = flags
    if let original {
        event.timestamp = original.timestamp
        event.setIntegerValueField(
            .keyboardEventAutorepeat, value: original.getIntegerValueField(.keyboardEventAutorepeat))
    }
    return event
}

/// Sends ⌘V to the active app, past the event tap so remapping never sees it.
@MainActor public func sendPaste() throws { try send(.paste) }

/// Sends ⌘C to the active app, past the event tap.
@MainActor public func sendCopy() throws {
    guard !IsSecureEventInputEnabled() else {
        throw Failure.message("Text can’t be read while a password field is active.")
    }
    try send(.copy)
}

@MainActor func send(_ stroke: KeyStroke) throws {
    guard KeyMonitor.isTrusted(prompt: false) else { throw Failure.accessibility }
    guard let events = pressing([stroke]) else { throw Failure.invalid }
    post(events, via: nil)
}

/// Moves the cursor left in the active app, past the event tap.
@MainActor public func sendCursorLeft(_ count: Int) {
    post(movingLeft(count), via: nil)
}

@MainActor public final class KeyMonitor {
    var onCommand: (String) -> Void = { _ in }
    var onHint: (Bool) -> Void = { _ in }
    var onRecorded: (Recorded) -> Void = { _ in }
    var onMatch: (UUID, String) -> Void = { _, _ in }
    var onDiscard: () -> Void = {}
    private var failureHandlers = [() -> Void]()
    private var configuration = KeyConfiguration() { didSet { refresh() } }
    private var generation = UUID()
    private var worker: KeyWorker?
    private var observers = [(NotificationCenter, NSObjectProtocol)]()

    public var cleaning: Bool { configuration.cleaning != nil }
    public var cleaningStarted: (TimeInterval) -> Void = { _ in }
    public var cleaningEnded: (String?) -> Void = { _ in }

    public func clean(_ duration: CleaningDuration) throws {
        guard !cleaning, duration != .ask else { return }
        guard Self.isTrusted(prompt: true) else { throw Failure.accessibility }
        guard !IsSecureEventInputEnabled() else {
            throw Failure.message("Leave Secure Input before cleaning the keyboard.")
        }
        configuration.cleaning = CleaningRequest(duration: duration)
    }

    public func resumeKeyboard() {
        guard cleaning, let worker else { return }
        _ = worker.submit({ worker.resume() }, abandon: {})
    }

    private func interruptCleaning() {
        guard cleaning, let worker else { return }
        _ = worker.submit({ worker.resume("Keyboard cleaning interrupted.") }, abandon: {})
    }

    public init() {
        func observe(_ center: NotificationCenter, _ name: Notification.Name) {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.interruptCleaning()
                    if name != NSApplication.didChangeScreenParametersNotification { self?.clear() }
                }
            }
            observers.append((center, token))
        }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.willSleepNotification)
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.sessionDidResignActiveNotification)
        observe(.default, NSApplication.didChangeScreenParametersNotification)
    }

    deinit {
        worker?.stop()
        for (center, observer) in observers { center.removeObserver(observer) }
    }

    static func isTrusted(prompt: Bool) -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    var layer: LayerState? {
        get { configuration.layer }
        set { configuration.layer = newValue }
    }

    var rules: [RemapRule] {
        get { configuration.rules }
        set { configuration.rules = newValue }
    }

    var recording: Bool {
        get { configuration.recording }
        set { configuration.recording = newValue }
    }

    var keywords: Set<String>? { configuration.keywords }

    // One change, so the worker never sees the new keywords without the focus change.
    func expand(_ keywords: Set<String>?, layout: KeyLayout?, focusChanged: Bool) {
        var next = configuration
        next.keywords = keywords
        next.layout = layout
        if focusChanged { next.focusRevision += 1 }
        configuration = next
    }

    // Always returns, with false when the worker is gone or ends first.
    func commit(_ hold: UUID, deleting count: Int) async -> Bool {
        guard let worker else { return false }
        return await withCheckedContinuation { continuation in
            let accepted = worker.submit(
                { continuation.resume(returning: worker.commit(hold, deleting: count)) },
                abandon: { continuation.resume(returning: false) })
            if !accepted { continuation.resume(returning: false) }
        }
    }

    func end(_ hold: UUID, _ ending: Expander.Ending) {
        guard let worker else { return }
        _ = worker.submit({ worker.end(hold, ending) }, abandon: {})
    }

    func onFailure(_ handler: @escaping () -> Void) { failureHandlers.append(handler) }

    func mouseBoundary(_ completion: @escaping @MainActor () -> Void) {
        guard let worker else { completion(); return }
        let finish = { DispatchQueue.main.async { completion() } }
        let accepted = worker.submit({ [weak worker] in
            worker?.mouseBoundary()
            finish()
        }, abandon: finish)
        if !accepted { completion() }
    }

    private func clear() {
        guard let worker, worker.isExecuting else { return }
        worker.perform(#selector(KeyWorker.clear), on: worker, with: nil, waitUntilDone: false)
    }

    private func refresh() {
        guard configuration.needed else {
            if let worker, worker.isExecuting {
                worker.update(configuration)
                worker.perform(#selector(KeyWorker.finish), on: worker, with: nil, waitUntilDone: false)
            } else {
                worker?.stop()
            }
            worker = nil
            generation = UUID()
            return
        }
        if let worker {
            worker.update(configuration)
            return
        }
        let token = UUID()
        generation = token
        func deliver<T>(_ action: @escaping (KeyMonitor, T) -> Void) -> (T) -> Void {
            { [weak self] value in
                DispatchQueue.main.async {
                    guard let self, self.generation == token else { return }
                    action(self, value)
                }
            }
        }
        let failed = deliver { (monitor: KeyMonitor, _: Void) in monitor.fail() }
        let next = KeyWorker(
            configuration,
            output: .init(
                command: deliver { $0.onCommand($1) }, hint: deliver { $0.onHint($1) },
                recorded: deliver { $0.onRecorded($1) }, match: deliver { $0.onMatch($1.0, $1.1) },
                // Comes from a worker that is finishing, so it isn't tied to the current one.
                discarded: { [weak self] in DispatchQueue.main.async { self?.onDiscard() } },
                cleaning: deliver { monitor, update in
                    guard monitor.configuration.cleaning?.id == update.0 else { return }
                    switch update.1 {
                    case .started(let deadline): monitor.cleaningStarted(deadline)
                    case .ended(let error):
                        monitor.configuration.cleaning = nil
                        monitor.cleaningEnded(error)
                    }
                },
                failure: { failed(()) }))
        worker = next
        next.start()
    }

    private func fail() {
        let interrupted = cleaning
        configuration = KeyConfiguration()
        if interrupted { cleaningEnded("Keyboard monitoring failed. Check Accessibility access.") }
        for handler in failureHandlers { handler() }
    }
}

struct KeyMonitorError: View {
    let message: String

    var body: some View {
        LabeledContent {
            if !KeyMonitor.isTrusted(prompt: false) {
                Button("Open System Settings") {
                    // The prompt also adds Capeshift to the list in System Settings.
                    _ = KeyMonitor.isTrusted(prompt: true)
                    if let url = URL(
                        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
                    {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        } label: {
            Text(message).foregroundStyle(.red)
        }
    }
}
