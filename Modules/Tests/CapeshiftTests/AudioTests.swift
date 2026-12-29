import CommandAPI
import XCTest

@testable import SystemCommands

final class AudioTests: XCTestCase {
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
        actor Devices: AudioRouting {
            var speaker = "old"
            var steps: Float = 16
            func useCoarseSteps() { steps = 4 }
            var volume: Float = 0.75
            var gain: Float = 0.5
            func inventory() -> [AudioRoute] {
                [AudioRoute(uid: "old", name: "Old", direction: .output, current: speaker == "old"),
                 AudioRoute(uid: "new", name: "New", direction: .output, current: speaker == "new", supportsVolume: true),
                 AudioRoute(uid: "mic", name: "Mic", direction: .input, current: true, supportsVolume: true)]
            }
            func select(_ direction: AudioDirection, uid: String) async throws -> String {
                if direction == .output { speaker = uid }
                return uid
            }
            func level(_ route: AudioRoute) -> Float { route.direction == .input ? gain : volume }
            func setLevel(_ value: Float, on route: AudioRoute) throws {
                if route.direction == .input {
                    gain = value
                    if value > 0.7 { throw Failure.invalid }
                } else { volume = (value * steps).rounded() / steps }
            }
        }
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
