import AppKit
import CommandAPI
import CommandRuntime
import XCTest

@testable import Audio
@testable import SystemCommands

private actor Devices: AudioRouting {
    var speaker = "old"
    var steps: Float = 16
    func useCoarseSteps() { steps = 4 }
    var volume: Float = 0.75
    var gain: Float = 0.5
    private var missing = Set<String>()
    private var fails = false
    func disconnect(_ uids: Set<String>) { missing = uids }
    func setFails(_ on: Bool) { fails = on }
    private var twins = false
    func useTwins() { twins = true }
    func inventory() -> [AudioRoute] {
        [AudioRoute(uid: "old", name: twins ? "Twin" : "Old", direction: .output, current: speaker == "old"),
         AudioRoute(uid: "new", name: twins ? "Twin" : "New", direction: .output, transport: "USB", current: speaker == "new", supportsVolume: true),
         AudioRoute(uid: "mic", name: "Mic", direction: .input, current: true, supportsVolume: true)].filter { !missing.contains($0.uid) }
    }
    func select(_ direction: AudioDirection, uid: String) async throws -> String {
        if fails { throw Failure.invalid }
        if direction == .output { speaker = uid }
        return uid
    }
    func toggleInput() -> String { "" }
    func level(_ route: AudioRoute) -> Float { route.direction == .input ? gain : volume }
    func setLevel(_ value: Float, on route: AudioRoute) throws {
        if route.direction == .input {
            gain = value
            if value > 0.7 { throw Failure.invalid }
        } else { volume = (value * steps).rounded() / steps }
    }
}

final class AudioTests: XCTestCase {
    @MainActor func testAudioDevices() async throws {
        let output = AudioRoute(uid: "a/b", name: "Headset", direction: .output)
        let input = AudioRoute(uid: "a/b", name: "Headset", direction: .input)
        let other = AudioRoute(uid: "other", name: "Headset", direction: .output)
        XCTAssertNotEqual(output.candidate.id, input.candidate.id)
        XCTAssertNotEqual(output.candidate.id, other.candidate.id)
        XCTAssertEqual(output.candidate.id, AudioRoute(uid: "a/b", name: "New", direction: .output).candidate.id)
        XCTAssertTrue(output.candidate.allowsShortcut)
        XCTAssertEqual(output.candidate.info.id, "audio.setOutput")
        XCTAssertEqual(input.candidate.info.id, "audio.setInput")
        var active = output
        active.current = true
        active.relatedInput = input.uid
        let devices = AudioDevices.ordered([other, active, input])
        let pairs = AudioDevices.related(in: devices)
        XCTAssertEqual(pairs.map(\.output), [output.uid])
        XCTAssertTrue(AudioDevices.related(in: [active, other]).isEmpty)
        XCTAssertEqual(pairs.first?.id, AudioDevices.related(in: [input, active]).first?.id)
        XCTAssertTrue(devices[0].current)
        XCTAssertEqual(Set(devices.map { $0.name }).count, 3)
        func makeDevices(_ labels: AudioLabels, bound: Set<String>, mouse: Set<String> = []) -> AudioDevices {
            AudioDevices(AudioPreferences(), labels: labels, bound: bound, mouse: mouse)
        }
        let legacy = try JSONDecoder().decode(AudioLabels.self, from: JSONEncoder().encode([output, input]))
        var audio = makeDevices(legacy, bound: [output.candidate.id])
        XCTAssertEqual(audio.shortcutTargets.map(\.id), [Microphone.shortcut.id, output.candidate.id])
        XCTAssertTrue(audio.candidates.isEmpty)
        XCTAssertFalse(audio.contains(output.candidate))
        let pair = try XCTUnwrap(pairs.first).candidate
        let labels = AudioLabels(titles: [pair.id: pair.info.title])
        audio = makeDevices(try JSONDecoder().decode(AudioLabels.self, from: JSONEncoder().encode(labels)), bound: [pair.id])
        XCTAssertEqual(audio.shortcutTargets.last?.id, pair.id)
        XCTAssertEqual(audio.shortcutTargets.last?.info.title, pair.info.title + " · Disconnected")
        var failures = 0, saved: AudioLabels?
        audio = makeDevices(labels, bound: [], mouse: [pair.id])
        audio.saveLabels = { _ in throw Failure.invalid }
        audio.labelError = { _ in failures += 1 }
        audio.remember([])
        XCTAssertEqual(audio.shortcutTargets.last?.info.title, pair.info.title + " · Disconnected")
        XCTAssertEqual(failures, 0)
        audio.rememberMouse([])
        XCTAssertEqual(failures, 1)
        XCTAssertEqual(audio.shortcutTargets.map(\.id), [Microphone.shortcut.id])
        // 保存に失敗した名前は次の機会に保存する。同じ失敗は繰り返し知らせない。
        audio.remember([])
        XCTAssertEqual(failures, 1)
        audio.saveLabels = { saved = $0 }
        audio.remember([])
        XCTAssertEqual(saved?.titles, [:])
        saved = nil
        audio.remember([])
        XCTAssertNil(saved)
        audio.choose = { _, _ in XCTAssertTrue(Thread.isMainThread) }
        audio.showSwitcher = { _ in XCTAssertTrue(Thread.isMainThread) }
        let runtime = Runtime(audio.actions, workflows: [], authorize: { false })
        for command in ["audio.chooseOutput", "audio.chooseInput", "audio.settings"] {
            _ = try await runtime.execute(command, context: Invocation(display: 0, frontPID: nil))
        }
        audio.save = { _ in throw Failure.invalid }
        XCTAssertThrowsError(try audio.update { $0.speak = true })
        XCTAssertFalse(audio.preferences.speak)

        XCTAssertEqual(steppedVolume(0.5, by: 1), 0.5625)
        XCTAssertEqual(steppedVolume(0.52, by: -1), 0.4375)
        XCTAssertEqual(steppedVolume(0.99, by: 1), 1)
        XCTAssertEqual(steppedVolume(0.01, by: -1), 0)
    }

    @MainActor func testAudioSwitcher() async throws {
        func wait(_ condition: () -> Bool, line: UInt = #line) async throws {
            for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(condition(), line: line)
        }
        XCTAssertEqual(AudioSwitcher.key(.output, 0), "1")
        XCTAssertEqual(AudioSwitcher.key(.input, 8), "I")
        XCTAssertNil(AudioSwitcher.key(.input, 9))

        let hardware = Devices()
        let audio = AudioDevices(
            AudioPreferences(), labels: AudioLabels(), bound: [], mouse: [], hardware: hardware)
        var switches = 0, late = [String]()
        let switcher = AudioSwitcher(audio) { switches += 1 }
        switcher.lateFailure = { late.append($0) }
        func current() -> String? { switcher.selected(.output)?.uid }
        audio.reload()
        try await wait { audio.routes.count == 3 }

        // お気に入り、名前の順。現在の機器でも先頭には来ない
        XCTAssertEqual(audio.listed(.output).map(\.uid), ["new", "old"])
        let old = try XCTUnwrap(audio.listed(.output).last), mic = try XCTUnwrap(audio.listed(.input).first)
        try audio.update { $0.favorites = [old.id] }
        XCTAssertEqual(audio.listed(.output).map(\.uid), ["old", "new"])
        try audio.update { $0.favorites = [] }

        for (key, command) in [("9", false), ("z", false), ("1", true)] {
            XCTAssertFalse(switcher.handle(key, command: command), key)
        }
        // すぐ切り替える。終わるまで、ほかのキーは無視する
        XCTAssertTrue(switcher.handle("1", command: false))
        XCTAssertTrue(switcher.handle("2", command: false))
        try await wait { switches == 1 && current() == "new" }
        XCTAssertNil(switcher.failure)
        XCTAssertEqual(audio.listed(.output).map(\.uid), ["new", "old"])

        try audio.update { $0.links = [AudioLink(output: old, input: mic)] }
        XCTAssertTrue(switcher.handle("1", command: true))
        try await wait { switches == 2 && current() == "old" }

        // 選んでから、まとめて切り替える
        try audio.update { $0.immediate = false }
        switcher.accept()
        XCTAssertTrue(switcher.handle("1", command: false))
        XCTAssertTrue(switcher.handle("a", command: false))
        XCTAssertEqual(switcher.pending, [.output: "new", .input: "mic"])
        let speaker = await hardware.speaker
        XCTAssertEqual(speaker, "old")
        switcher.accept()
        try await wait { switches == 3 && audio.routes.contains { $0.uid == "new" && $0.current } }
        XCTAssertEqual(switcher.pending, [:])

        // 選んだ機器が外れたら、選び直してもらう
        XCTAssertTrue(switcher.handle("2", command: false))
        await hardware.disconnect(["old"])
        audio.reload()
        try await wait { switcher.pending.isEmpty }
        XCTAssertEqual(switcher.failure, "A selected device disconnected. Choose again.")
        XCTAssertFalse(switcher.handle("1", command: true))
        await hardware.disconnect([])
        audio.reload()
        try await wait { audio.routes.count == 3 }

        // 失敗は画面に出し、閉じた後なら通知する
        try audio.update { $0.immediate = true }
        await hardware.setFails(true)
        switcher.failure = nil
        XCTAssertTrue(switcher.handle("2", command: false))
        try await wait { switcher.failure != nil }
        XCTAssertEqual(late, [])
        XCTAssertTrue(switcher.handle("2", command: false))
        switcher.dismiss()
        try await wait { late.count == 1 }
        XCTAssertEqual(switches, 3)

        // 同じ名前の機器でも、切り替えで番号が入れ替わらない。閉じた後の成功は、開き直した画面に伝えない
        await hardware.setFails(false)
        await hardware.useTwins()
        audio.reload()
        try await wait { audio.listed(.output).map(\.name) == ["Twin", "Twin"] }
        let order = audio.listed(.output).map(\.uid)
        for uid in ["old", "new"] {
            let closed = AudioSwitcher(audio) { XCTFail("Closed") }
            closed.choose([.output: uid])
            closed.dismiss()
            try await wait { current() == uid && !audio.busy }
            XCTAssertEqual(audio.listed(.output).map(\.uid), order, uid)
        }
    }

    /// 保存済みのショートカットが使う ID と、メニューに並ぶ順。
    @MainActor func testAudioCommands() {
        let audio = AudioDevices(AudioPreferences(), labels: AudioLabels(), bound: [], mouse: []), system = SystemCommands()
        let commands = (system.actions + audio.outputActions + system.playbackActions + audio.actions).map(\.info)
        XCTAssertEqual(
            commands.filter { $0.group == "Audio" && $0.visible }.map(\.id),
            [
                "system.mute", "system.volumeUp", "system.volumeDown", "system.volume0", "system.volume25",
                "system.volume50", "system.volume75", "system.volume100", "system.playPause", "system.nextTrack",
                "system.previousTrack", "audio.chooseOutput", "audio.chooseInput", "audio.settings",
                "audio.toggleInputMute",
            ])
        XCTAssertEqual(commands.filter { $0.group == "System" }.count, SystemCommand.allCases.count - 3)
        let switcher = commands.first { $0.id == "audio.settings" }
        XCTAssertEqual(switcher?.title, "Switch Audio Devices")
        XCTAssertEqual(switcher?.aliases.contains("audio settings"), true)
        for info in audio.outputActions.map(\.info) {
            XCTAssertNotNil(NSImage(systemSymbolName: info.symbol, accessibilityDescription: nil), info.id)
        }
    }

    @MainActor func testMicrophoneHold() throws {
        let mic = Microphone()
        var muted = false, down = false, current = true
        mic.registration = { 1 }
        mic.keyDown = { down }
        mic.endpoint = { MicrophoneEndpoint(name: "Test", current: { current }, read: { muted }, write: { muted = $0 }) }
        try mic.arm(.talk)
        mic.handle(true)
        XCTAssertEqual(mic.mode, .talk)
        XCTAssertTrue(muted)
        down = true
        mic.handle(true)
        mic.handle(true)
        XCTAssertFalse(muted)
        down = false
        mic.handle(false)
        XCTAssertTrue(muted)
        down = true
        mic.handle(true)
        down = false
        mic.primaryDown = { true }
        mic.check()
        XCTAssertTrue(muted)
        mic.handle(false)
        XCTAssertEqual(mic.mode, .talk)
        mic.interrupt("Sleep")
        XCTAssertNotNil(mic.warning)
        muted = false
        try mic.arm(.mute)
        down = true
        mic.handle(true)
        XCTAssertTrue(muted)
        down = false
        mic.check()
        mic.check()
        XCTAssertTrue(muted)
        mic.handle(false)
        XCTAssertEqual(mic.mode, .mute)
        XCTAssertFalse(muted)
        down = true
        mic.handle(true)
        mic.primaryDown = { false }
        down = false
        mic.check()
        mic.check()
        mic.handle(false)
        XCTAssertTrue(muted)
        XCTAssertEqual(mic.mode, .mute)
        down = true
        mic.handle(true)
        down = false
        mic.handle(false)
        XCTAssertFalse(muted)
        down = true
        mic.handle(true)
        current = false
        mic.handle(false)
        XCTAssertTrue(muted)
        XCTAssertNil(mic.mode)

        var writes = [Bool]()
        mic.endpoint = { MicrophoneEndpoint(name: "Slow", current: { true }, read: { muted }, write: { writes.append($0) }) }
        down = false
        try mic.arm(.talk)
        down = true
        mic.handle(true)
        mic.check()
        down = false
        mic.handle(false)
        XCTAssertEqual(writes, [false, true])
        mic.check()
        down = true
        mic.handle(true)
        muted = false
        mic.check()
        muted = true
        mic.check()
        mic.check()
        XCTAssertEqual(writes, [false, true, false])
        muted = false
        mic.check()
        down = false
        mic.handle(false)
        muted = true
        mic.check()
        mic.check()
        XCTAssertEqual(mic.mode, .talk)
        XCTAssertEqual(mic.muted, true)
        mic.stop()
    }

    func testAudioProfiles() async throws {
        let hardware = Devices()
        var profile = AudioLink(title: " Desk ", output: "new", input: "mic")
        profile.outputLevel = 28
        profile.inputLevel = 80
        var preferences = AudioPreferences()
        try preferences.store(profile)
        XCTAssertEqual(preferences.links.first?.title, "Desk")
        XCTAssertThrowsError(try preferences.store(AudioLink(title: "desk", output: "new", input: nil)))
        do { try await hardware.apply(profile, levels: [:]); XCTFail("Input write should fail") } catch {}
        let reverted = await hardware.speaker, restored = await hardware.volume
        XCTAssertEqual(reverted, "old")
        XCTAssertEqual(restored, 0.75)
        let oldGain = await hardware.gain
        XCTAssertEqual(oldGain, 0.5)
        profile.input = "missing"
        do {
            try await hardware.apply(profile, levels: [:]) { XCTFail("Preflight must precede hold cancellation") }
            XCTFail("Device missing")
        } catch {}
        profile.input = nil
        let key = await hardware.inventory()[1].id
        try await hardware.apply(profile, levels: [key: 40])
        let level = await hardware.volume
        XCTAssertEqual(level, 0.25)
        profile.outputLevel = nil
        try await hardware.apply(profile, levels: [key: 40])
        let fallback = await hardware.volume
        XCTAssertEqual(fallback, 0.375)
        await hardware.useCoarseSteps()
        try await hardware.apply(profile, levels: [key: 75])
        try await hardware.apply(profile, levels: [key: 37])
        let coarse = await hardware.volume
        XCTAssertEqual(coarse, 0.25)
    }
}
