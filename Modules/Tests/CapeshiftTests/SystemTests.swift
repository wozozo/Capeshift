import AppKit
import CommandAPI
import CommandRuntime
import XCTest

@testable import AppShell
@testable import Input
@testable import Launcher
@testable import SystemCommands
@testable import WindowLayout

final class SystemTests: XCTestCase {
    @MainActor func testSystemCommands() {
        let infos = SystemCommand.allCases.map(\.info)
        for info in infos {
            XCTAssertNotNil(NSImage(systemSymbolName: info.symbol, accessibilityDescription: nil), info.id)
        }
        XCTAssertEqual(
            Set(SystemCommand.allCases.filter { $0.info.confirmation != nil }),
            [.restart, .shutDown, .logOut, .emptyTrash, .quitAll, .quitOthers])

        let apps = [
            RunningApp(pid: 1, bundleID: "com.apple.finder", regular: true),
            RunningApp(pid: 2, bundleID: "a", regular: true), RunningApp(pid: 3, bundleID: nil, regular: true),
            RunningApp(pid: 4, bundleID: "menu", regular: false), RunningApp(pid: 5, bundleID: "own", regular: true),
        ]
        XCTAssertEqual(quitTargets(apps, own: 5, keeping: nil), [2, 3])
        XCTAssertEqual(quitTargets(apps, own: 5, keeping: 2), [3])

        XCTAssertTrue(isEjectable(internal: false, removable: false, local: true))
        XCTAssertTrue(isEjectable(internal: nil, removable: false, local: true))  // Disk image
        XCTAssertTrue(isEjectable(internal: true, removable: true, local: true))  // Card in a built-in slot
        XCTAssertFalse(isEjectable(internal: true, removable: false, local: true))
        XCTAssertFalse(isEjectable(internal: nil, removable: true, local: false))  // Network

        XCTAssertEqual(
            scriptError("execution error: Not authorized to send Apple events. (-1743)") as? Failure, .automation)
        XCTAssertTrue(scriptError("execution error: User canceled. (-128)") is CancellationError)
        XCTAssertNotEqual(scriptError("execution error: Other (-1728)") as? Failure, .automation)

        // システム設定の画面は英語名でも日本語名でも見つかり、検索するまでは出ない
        XCTAssertEqual(Set(settingsScreens.map(\.id)).count, settingsScreens.count)
        XCTAssertNotNil(NSImage(systemSymbolName: openSettingsScreen.info.symbol, accessibilityDescription: nil))
        let launcher = Launcher()
        for query in ["keyboard", "キーボード"] {
            XCTAssertEqual(
                launcher.search(query, commands: infos, value: .none, links: settingsScreens).first?.id,
                "settings:com.apple.Keyboard-Settings.extension")
        }
        XCTAssertFalse(launcher.search("", commands: infos, value: .none, links: settingsScreens)
            .contains { $0.id.hasPrefix("settings:") })

        var answers = [Bool]()
        var model = ConfirmationModel { answers.append($0) }
        model.handle(.accept)  // Cancel is selected first.
        model.handle(.toggle)
        model.handle(.accept)  // Keys after the panel closes do nothing.
        XCTAssertEqual(answers, [false])
        model = ConfirmationModel { answers.append($0) }
        model.handle(.toggle)
        model.handle(.accept)
        model.finish(false)
        XCTAssertEqual(answers, [false, true])
    }

    @MainActor func testColorPicker() throws {
        let coral = NSColor(srgbRed: 1, green: 99 / 255, blue: 99 / 255, alpha: 1)
        let formats = PickFormat.allCases
        let values = try formats.map { try $0.string(coral) }
        XCTAssertEqual(values, [
            "#FF6363", "#ff6363", "FF6363", "rgb(255, 99, 99)", "hsl(0, 100%, 69.41%)",
            "color(display-p3 0.9283 0.4287 0.4096)",
        ])
        for value in values {
            let color = try XCTUnwrap(clipboardColor(value), value)
            let rgb = try XCTUnwrap(NSColor(color).usingColorSpace(.sRGB))
            XCTAssertEqual(try PickFormat.hex.string(rgb), "#FF6363", value)
        }
        let red = NSColor(displayP3Red: 1, green: 0, blue: 0, alpha: 1)
        XCTAssertEqual(try PickFormat.p3.string(red), "color(display-p3 1 0 0)")
        XCTAssertEqual(try PickFormat.hex.string(red), "#FF0000")
        XCTAssertEqual(try PickFormat.hex.string(.black), "#000000")
        XCTAssertEqual(try PickFormat.hsl.string(.white), "hsl(0, 0%, 100%)")
        XCTAssertNotNil(clipboardColor("123456"))
        for text in ["#ff00", "x#FF6363", "rgb(256, 0, 1)", "hsl(0, 101%, 0%)", "color(display-p3 1.1 0 0)",
                     "#FF6363\n", String(repeating: "0", count: 200)] {
            XCTAssertNil(clipboardColor(text), text)
        }
    }

    func testWindowPlacement() {
        let wide = CGRect(x: -1000, y: -20, width: 1000, height: 600)
        XCTAssertEqual(Placement.left.frame(in: wide), CGRect(x: -1000, y: -20, width: 500, height: 600))
        XCTAssertEqual(Placement.bottomRight.frame(in: wide), CGRect(x: -500, y: 280, width: 500, height: 300))
        XCTAssertEqual(Placement.maximize.frame(in: wide), wide)
        XCTAssertNil(Placement.center.frame(in: wide))
        // 端数があっても隣どうしに隙間や重なりを作らない
        let thirds = [Placement.firstThird, .centerThird, .lastThird].compactMap { $0.frame(in: wide) }
        XCTAssertEqual(thirds.map(\.minX), [-1000, -667, -333])
        XCTAssertEqual(thirds.map(\.maxX), [-667, -333, 0])
        XCTAssertEqual(Placement.lastTwoThirds.frame(in: wide)?.minX, -667)
        let tall = CGRect(x: 0, y: 0, width: 600, height: 900)
        XCTAssertEqual(Placement.firstThird.frame(in: tall), CGRect(x: 0, y: 0, width: 600, height: 300))
        XCTAssertEqual(Placement.lastTwoThirds.frame(in: tall), CGRect(x: 0, y: 300, width: 600, height: 600))

        XCTAssertEqual(centered(CGSize(width: 200, height: 100), in: tall), CGRect(x: 200, y: 400, width: 200, height: 100))
        let half = CGRect(x: 300, y: 0, width: 300, height: 900)
        XCTAssertEqual(fitted(CGSize(width: 400, height: 900), at: half, in: tall).origin, CGPoint(x: 200, y: 0))
        XCTAssertEqual(fitted(CGSize(width: 290, height: 890), at: half, in: tall).origin, CGPoint(x: 300, y: 0))
        XCTAssertEqual(fitted(CGSize(width: 700, height: 1000), at: half, in: tall).origin, .zero)
        XCTAssertEqual(transferred(CGRect(x: -500, y: -20, width: 500, height: 300), from: wide, to: tall),
                       CGRect(x: 300, y: 0, width: 300, height: 450))

        let screens = [tall, wide]
        XCTAssertEqual(displayIndex(of: CGRect(x: -300, y: 0, width: 400, height: 100), in: screens), 1)
        XCTAssertEqual(displayIndex(of: CGRect(x: -3000, y: 0, width: 10, height: 10), in: screens), 1)
        XCTAssertNil(displayIndex(of: tall, in: []))
        XCTAssertEqual(neighbor(of: 0, in: screens, offset: 1), 1)
        XCTAssertEqual(neighbor(of: 0, in: screens, offset: -1), 1)
        XCTAssertNil(neighbor(of: 0, in: [tall], offset: 1))

        var history = RestoreHistory<Int>()
        let start = CGRect(x: 10, y: 10, width: 100, height: 100)
        history.record(1, from: start, to: half)
        history.record(1, from: half, to: tall)
        XCTAssertEqual(history.original(1), start)
        let moved = tall.offsetBy(dx: 50, dy: 0)
        history.record(1, from: moved, to: half)
        XCTAssertEqual(history.original(1), moved)
        history.forget(1)
        XCTAssertNil(history.original(1))
    }
}
