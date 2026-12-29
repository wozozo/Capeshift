import AppKit
import Carbon
import XCTest

@testable import Input

final class MouseTests: XCTestCase {
    @MainActor func testMouseAssignmentsAndRecovery() throws {
        var p = MousePreferences()
        p.apps["app"] = "Example"
        p.rules = ["": ["416": .ignore], "app": ["416": .native, "82": .key(KeyStroke(kVK_Return))]]
        XCTAssertTrue(p.valid)
        XCTAssertEqual(p.action(.panel, "other"), .ignore)
        XCTAssertEqual(p.action(.panel, "app"), .native)
        XCTAssertEqual(p.action(.middle, "app"), .key(KeyStroke(kVK_Return)))
        let tuning = PointerTuning(sensitivity: 2, acceleration: 0.4)
        XCTAssertEqual(tuning.index, 26214)
        XCTAssertEqual(tuning.resolution, 200 << 16)
        for n in [0, 40, 300] {
            XCTAssertEqual(try PointerTuning.strength([PointerTuning.coefficients(n)]), n)
        }
        XCTAssertThrowsError(try PointerTuning.strength([["HIDAccelGainLinear": 200]]))
        p.pointer = tuning
        XCTAssertEqual(try JSONDecoder().decode(MousePreferences.self, from: JSONEncoder().encode(p)), p)
        p.pointer?.sensitivity = 0
        XCTAssertFalse(p.valid)
        p.pointer = nil
        p.dpi = 1001
        XCTAssertFalse(p.valid)

        let link: [UInt8] = [0x10, 2, 0x41, 0x10, 2, 0, 0]
        XCTAssertTrue(BoltReceiver.isLinkNotification(link, slot: 2))
        XCTAssertFalse(BoltReceiver.isLinkNotification(link, slot: 1))
        XCTAssertFalse(BoltReceiver.isLinkNotification([0x10, 2, 0x41, 0x11, 0, 0, 0], slot: 2))
        for (kind, code, retry) in [(0x8f, 8, true), (0x8f, 9, true), (0xff, 8, true), (0xff, 2, false)] {
            let reply: [UInt8] = [0x10, 2, UInt8(kind), 1, 3, UInt8(code), 0]
            XCTAssertThrowsError(try BoltReceiver.featureResponse(reply, index: 1)) {
                XCTAssertEqual(($0 as? MouseError)?.retryable, retry)
            }
        }

        let emptySlot: [UInt8] = [0x10, 0xff, 0x8f, 0x83, 0xb5, 8, 0]
        try BoltReceiver.checkSlot(emptySlot, number: 1, mouse: 2)
        var busySlot = emptySlot
        busySlot[5] = 7
        XCTAssertThrowsError(try BoltReceiver.checkSlot(busySlot, number: 1, mouse: 2)) {
            XCTAssertEqual($0 as? MouseError, .busy)
        }
        let paired: [UInt8] = [0x11, 0xff, 0x83, 0xb5, 0x51, 2, 0x42, 0xb0] + Array(repeating: 0, count: 12)
        XCTAssertThrowsError(try BoltReceiver.checkSlot(paired, number: 1, mouse: 2)) {
            XCTAssertEqual($0 as? MouseError, .sharedPointer)
        }

        var edges = MouseEdges()
        let report: [UInt8] = [1, 160, 0, 195, 0, 0, 0, 0]
        XCTAssertEqual(edges.presses(report), [.gesture, .panel])
        XCTAssertTrue(edges.presses(report).isEmpty)
        XCTAssertTrue(edges.presses([0]).isEmpty)
        XCTAssertTrue(edges.presses([0, 195, 0, 0, 0, 0, 0, 0]).isEmpty)
        XCTAssertEqual(edges.presses(report), [.panel])

        var axis = ScrollAxis(.thumb)
        axis.move(1, at: 1, settings: p.vertical)
        XCTAssertEqual(axis.take(smooth: true), 14)
        axis.move(-1, at: 2, settings: p.vertical)
        XCTAssertEqual(axis.take(smooth: false), -36)
        axis = ScrollAxis(.vertical)
        axis.move(1, at: 3, settings: p.vertical, modifiers: .maskControl)
        XCTAssertEqual(axis.take(smooth: true), 23)
        axis.move(1, at: 3.01, settings: p.vertical)
        XCTAssertEqual(axis.take(smooth: false), 36)

        func travel(_ count: Int, spacing: Double, smooth: Bool = true) -> Int {
            var wheel = ScrollAxis(.vertical)
            var total = 0
            var frame = 0.0
            for i in 0..<count {
                let time = Double(i) * spacing
                if frame <= time {
                    total += Int(wheel.take(smooth: smooth))
                    frame = time + 1.0 / 60
                }
                wheel.move(-1.0 / 15, at: time, settings: .steerMouseVertical)
            }
            for _ in 0..<10 { total += Int(wheel.take(smooth: smooth)) }
            return total
        }
        XCTAssertEqual(MouseScroll.steerMouseVertical.discrete, true)
        XCTAssertEqual(travel(60, spacing: 0.3), 187)
        XCTAssertEqual(travel(60, spacing: 0.005), 187)
        XCTAssertEqual(travel(15, spacing: 0), 46)
        XCTAssertEqual(travel(1000, spacing: 0.001), 5100, accuracy: 200)
        XCTAssertEqual(travel(60, spacing: 0.005, smooth: false), 187)

        // Replay two MX Master 4 gestures, including the ramp from rest and a reversal.
        var discrete = ScrollAxis(.vertical)
        func replay(_ counts: [Int], at start: Double) -> Int {
            var total = 0
            for (i, count) in counts.enumerated() {
                discrete.move(
                    Double(count) / 15, at: start + Double(i) * 0.01, settings: .steerMouseVertical, resolution: 15)
                total += Int(discrete.take(smooth: true))
            }
            return total
        }
        XCTAssertEqual(replay([3, 2, 6, 6, 6, 9, 6, 7, 5, 4, 5, 4], at: 1), -195, accuracy: 6)
        XCTAssertEqual(replay([5, 6, 12, 14, 16, 17, 13, 17, 16, 11, 5, 6], at: 2), -491, accuracy: 6)
        XCTAssertEqual(replay([-1], at: 2.12), 3)

        let fast = MouseScroll(speed: 4, acceleration: 1.5)
        var boosted = fast
        boosted.lowSpeedBoost = 0.25
        func pixels(_ amount: Double, _ settings: MouseScroll) -> Int32 {
            var wheel = ScrollAxis(.vertical)
            wheel.move(amount, at: 1, settings: settings)
            return wheel.take(smooth: false)
        }
        XCTAssertEqual(pixels(1, fast), 144)
        XCTAssertEqual(pixels(1, boosted), 180)
        XCTAssertEqual(pixels(-3, boosted), pixels(-3, fast))

        var events = [NSEvent]()
        MouseController.scrollEvents(y: -5, x: 7, settings: .steerMouseVertical, flags: .maskControl, zoomModifiers: []) {
            events.append(NSEvent(cgEvent: $0)!)
        }
        XCTAssertEqual(events.map(\.hasPreciseScrollingDeltas), [false, true])
        XCTAssertEqual(events.map(\.scrollingDeltaY), [-0.5, 0])
        XCTAssertEqual(events.map(\.scrollingDeltaX), [0, 7])
        events.removeAll()
        MouseController.scrollEvents(
            y: -5, x: 7, settings: fast, flags: [.maskControl, .maskShift], zoomModifiers: .maskControl
        ) {
            events.append(NSEvent(cgEvent: $0)!)
        }
        XCTAssertEqual(events.map(\.type), [.scrollWheel])
        XCTAssertEqual(events.map(\.scrollingDeltaY), [-5])

        for settings in [fast, .steerMouseVertical] {
            for direction in [-1.0, 1.0] {
                var output = [CGEvent]()
                MouseController.scrollEvents(
                    y: pixels(direction, settings), x: 7, settings: settings,
                    flags: [.maskControl, .maskAlphaShift], zoomModifiers: .maskControl
                ) { output.append($0) }
                XCTAssertEqual(output.map(\.type), [CGEventType(rawValue: UInt32(NX_ZOOM))!, .scrollWheel])
                let delta = output.first?.getIntegerValueField(.scrollWheelEventPointDeltaAxis1)
                XCTAssertEqual(delta?.signum(), Int64(direction))
            }
        }

        final class Device: MouseHardware {
            var dpi = 1000
            var loseReply = false
            var unplugged = false
            func value(_ field: MouseField) -> Int { dpi }
            func apply(_ field: MouseField, _ value: Int) throws {
                if unplugged { throw MouseError.disconnected }
                dpi = value
                if loseReply { throw MouseError.timeout }
            }
        }
        let device = Device()
        var recovery = MouseRecovery()
        var disk = recovery
        try recovery.set(.dpi, 1200, on: device) { disk = $0 }
        device.loseReply = true
        XCTAssertThrowsError(try recovery.set(.dpi, 1400, on: device) { disk = $0 })
        device.loseReply = false
        var restarted = disk
        restarted.bindPointer(1)
        restarted.changes.append(.init(field: .curve, original: -1, owned: 40))
        restarted.bindPointer(2)
        XCTAssertEqual(restarted.changes.map(\.field), [.dpi])
        device.dpi = 1600
        XCTAssertThrowsError(try restarted.restore(on: device) { disk = $0 })
        XCTAssertEqual(device.dpi, 1600)
        device.dpi = 1400
        device.unplugged = true
        XCTAssertThrowsError(try restarted.restore(on: device) { disk = $0 })
        device.unplugged = false
        restarted = disk
        let mouse = try MouseController(
            MousePreferences(), recovery: MouseRecovery(), monitor: KeyMonitor(), save: { _ in },
            journal: { _ in }, recording: { false }, command: { _ in })
        mouse.receive(.finished(disk, MouseError.disconnected))
        mouse.setEnabled(false)
        XCTAssertTrue(mouse.retry)
        try restarted.restore(on: device) { disk = $0 }
        XCTAssertEqual(device.dpi, 1000)
        XCTAssertFalse(disk.needed)
    }
}
