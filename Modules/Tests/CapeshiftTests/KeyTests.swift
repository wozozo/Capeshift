import AppKit
import Carbon
import CommandAPI
import XCTest

@testable import AppShell
@testable import Input
@testable import Launcher
@testable import Preferences

final class KeyTests: XCTestCase {
    @MainActor func testRecordingEndsOnce() {
        var received = [Recorded]()
        let recording = KeyRecording()
        // 使えないキーの後も記録は続き、終わりは一度だけ伝わる
        recording.begin { received.append($0) }
        recording.receive(.tap(1))
        XCTAssertTrue(recording.active)
        recording.end()
        recording.end()
        recording.receive(.tap(2))
        XCTAssertEqual(received, [.tap(1), .cancel])
        XCTAssertFalse(recording.active)
        // Escapeを受け取った側が、続けて終わらせてもよい
        received = []
        recording.begin {
            received.append($0)
            recording.end()
        }
        recording.receive(.cancel)
        XCTAssertEqual(received, [.cancel])
        // 終わりの通知の中で、次の記録を始められる
        received = []
        recording.begin { _ in recording.begin { received.append($0) } }
        recording.end()
        XCTAssertTrue(recording.active)
        recording.receive(.tap(3))
        XCTAssertEqual(received, [.tap(3)])
    }

    func testKeyboardCleaning() {
        var filter = CleaningFilter()
        var now = 1.0
        func consume(_ kind: KeyInput.Kind, _ key: Int, _ modifiers: ModifierKeys = [], repeatKey: Bool = false) -> Bool {
            filter.consume(KeyInput(kind: kind, key: key, modifiers: modifiers, repeating: repeatKey, time: 0), now: now)
        }
        filter.start(seconds: 15, now: now)
        XCTAssertFalse(consume(.pointer, 0))
        XCTAssertTrue(consume(.down, kVK_F18))
        XCTAssertTrue(consume(.down, kVK_ANSI_U, [.leftControl, .leftShift]))
        XCTAssertTrue(consume(.up, kVK_ANSI_U))
        XCTAssertEqual(filter.deadline, 16)
        XCTAssertTrue(consume(.modifier, kVK_RightControl, .rightControl))
        XCTAssertTrue(consume(.down, kVK_ANSI_U, .rightControl))
        XCTAssertNil(filter.deadline)
        XCTAssertTrue(consume(.up, kVK_ANSI_U))
        XCTAssertTrue(consume(.modifier, kVK_RightControl))
        XCTAssertTrue(consume(.down, kVK_F18, repeatKey: true))
        XCTAssertTrue(consume(.up, kVK_F18))
        XCTAssertFalse(filter.draining)

        for click in [true, false] {
            filter.start(seconds: 30, now: now)
            XCTAssertTrue(consume(.down, kVK_ANSI_A))
            if click { filter.stop(now: now) } else { now += 30 }
            XCTAssertFalse(consume(.down, kVK_ANSI_B))
            XCTAssertNil(filter.deadline)
            for _ in 0..<3 {
                now += 4
                XCTAssertTrue(consume(.down, kVK_ANSI_A, repeatKey: true))
                XCTAssertEqual(filter.drainUntil, now + 5)
            }
            XCTAssertFalse(consume(.down, kVK_ANSI_A))
            XCTAssertFalse(consume(.up, kVK_ANSI_A))
        }
    }

    func testLayerChordsAndReleaseOrder() {
        var window = TimeoutWindow()
        XCTAssertEqual([0, 7, 11, 12].map { window.shouldRetry(at: $0) }, [true, true, true, false])
        var state = LayerState(bindings: [kVK_ANSI_T: "ocr"], tap: "open")
        func press(_ key: Int, _ down: Bool = true, _ time: UInt64 = 0) -> LayerState.Effect {
            state.handle(key, down: down, repeating: false, time: time)
        }
        XCTAssertEqual(press(kVK_F18), .consume)
        XCTAssertEqual(press(kVK_F18, false, 100_000_000), .invoke("open"))
        XCTAssertEqual(press(kVK_F18), .consume)
        XCTAssertEqual(press(kVK_ANSI_T), .invoke("ocr"))
        XCTAssertEqual(press(kVK_F18, false), .consume)
        XCTAssertEqual(press(kVK_ANSI_T, false), .consume)
        XCTAssertEqual(press(kVK_ANSI_T), .pass)
        XCTAssertEqual(press(kVK_F18), .consume)
        XCTAssertEqual(press(kVK_ANSI_A), .pass)
        XCTAssertEqual(press(kVK_F18, false), .consume)
        XCTAssertEqual(press(kVK_F18), .consume)
        XCTAssertEqual(press(kVK_F18, false, 300_000_000), .consume)
        let eisu = KeyStroke(kVK_JIS_Eisu), up = KeyStroke(kVK_UpArrow), tilde = KeyStroke(kVK_ANSI_Grave, shiftKey)
        var pipe = KeyPipeline(layer: LayerState(bindings: [kVK_ANSI_T: "ocr"], tap: "open"),
                               rules: RemapRule.defaults, recording: false)
        func send(_ kind: KeyInput.Kind, _ key: Int = 0, _ held: ModifierKeys = [],
                  repeating: Bool = false, ms: UInt64 = 0) -> KeyEffect {
            pipe.handle(KeyInput(kind: kind, key: key, modifiers: held, repeating: repeating, time: ms * 1_000_000))
        }
        func tapCommand(release: UInt64 = 499, _ between: () -> Void = {}) -> KeyEffect {
            XCTAssertEqual(send(.modifier, kVK_Command, .leftCommand), .pass)
            between()
            return send(.modifier, kVK_Command, ms: release)
        }
        // 単押し
        XCTAssertEqual(tapCommand(), .append(eisu))
        XCTAssertEqual(tapCommand(release: 500), .pass)
        XCTAssertEqual(tapCommand { _ = send(.down, kVK_ANSI_C, .leftCommand) }, .pass)
        XCTAssertEqual(tapCommand { _ = send(.pointer, 0, .leftCommand) }, .pass)
        XCTAssertEqual(tapCommand { _ = send(.modifier, kVK_Shift, [.leftCommand, .leftShift])
                                    _ = send(.modifier, kVK_Shift, .leftCommand) }, .pass)
        XCTAssertEqual(tapCommand { _ = send(.up, kVK_ANSI_A, .leftCommand) }, .append(eisu))
        // 組み合わせ、リピート、離す順序
        XCTAssertEqual(send(.down, kVK_ANSI_P, .rightControl), .replace(up))
        XCTAssertEqual(send(.down, kVK_ANSI_P, [], repeating: true), .replace(up))
        XCTAssertEqual(send(.up, kVK_ANSI_P), .replace(up))
        XCTAssertEqual(send(.up, kVK_ANSI_P), .pass)
        XCTAssertEqual(send(.down, kVK_ANSI_P, [.leftControl, .leftShift]), .pass)
        XCTAssertEqual(send(.down, kVK_ANSI_P, .leftControl, repeating: true), .pass)
        XCTAssertEqual(send(.down, kVK_Escape, .rightCommand), .pass)
        XCTAssertEqual(send(.down, kVK_Escape, ModifierKeys(.maskCommand)), .replace(tilde))
        XCTAssertEqual(send(.down, kVK_Escape), .pass)
        XCTAssertEqual(pipe.takeStale(), [tilde])
        XCTAssertEqual(pipe.takeStale(), [])
        XCTAssertEqual(send(.down, kVK_Escape, .leftCommand), .replace(tilde))
        XCTAssertEqual(pipe.reset(), [tilde])
        XCTAssertEqual(pipe.reset(), [])
        XCTAssertFalse(pipe.draining)
        // F18 が先
        XCTAssertEqual(send(.down, kVK_ANSI_P, .leftControl), .replace(up))
        XCTAssertEqual(send(.down, kVK_F18), .consume)
        XCTAssertEqual(pipe.releaseRemaps(), [up])
        XCTAssertEqual(pipe.layer?.holding, true)
        XCTAssertEqual(send(.up, kVK_ANSI_P), .consume)
        XCTAssertEqual(send(.down, kVK_ANSI_P, .leftControl), .pass)
        XCTAssertEqual(tapCommand(), .pass)
        XCTAssertEqual(tapCommand { _ = send(.up, kVK_F18) }, .pass)
        // 記録
        XCTAssertEqual(send(.down, kVK_ANSI_P, .leftControl), .replace(up))
        pipe.recording = true
        XCTAssertEqual(pipe.takeStale(), [up])
        XCTAssertEqual(send(.down, kVK_ANSI_P, .leftControl, repeating: true), .consume)
        XCTAssertEqual(send(.up, kVK_ANSI_P), .consume)
        XCTAssertEqual(tapCommand(release: 2_000), .recorded(.tap(kVK_Command)))
        XCTAssertEqual(send(.down, kVK_Escape, .leftCommand), .recorded(.stroke(KeyStroke(kVK_Escape, cmdKey))))
        pipe.recording = false
        XCTAssertEqual(send(.down, kVK_Escape, .leftCommand, repeating: true), .consume)
        XCTAssertTrue(pipe.draining)
        XCTAssertEqual(send(.up, kVK_Escape), .consume)
        XCTAssertFalse(pipe.draining)
        pipe.recording = true
        XCTAssertEqual(send(.down, kVK_Escape), .recorded(.cancel))
        // 重複
        func rule(_ side: RemapRule.Side) -> RemapRule { RemapRule(.chord(KeyStroke(kVK_ANSI_J, controlKey), side), up) }
        XCTAssertTrue(rule(.either).overlaps(rule(.left)))
        XCTAssertFalse(rule(.left).overlaps(rule(.right)))
    }

    @MainActor func testBindingsRoundTrip() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Store(directory: directory)
        let app = Descriptor("app.open", "Editor", "app", input: .app)
        let editor = Candidate(app, value: .app(URL(fileURLWithPath: "/Applications/Editor.app")))
        let other = Candidate(app, value: .app(URL(fileURLWithPath: "/Applications/Other.app")))
        let shortcut = Shortcut(key: UInt32(kVK_ANSI_C), modifiers: UInt32(optionKey), label: "⌥ C")
        var search = SearchPreferences()
        search.mode = .keyword
        search.keywords["Google"] = "gg"
        try store.save(search, as: "search")
        XCTAssertFalse(try store.load("search", default: SearchPreferences()).startInEnglish)
        let keys = HotKeys(
            [editor.id: shortcut], available: [other],
            save: { try store.save($0, as: "keys") }, send: { _ in })
        XCTAssertEqual(keys.missingApplications, [editor.id])
        XCTAssertThrowsError(try keys.change(other.id, shortcut))
        XCTAssertThrowsError(try keys.replaceBindings([:]) { throw Failure.invalid })
        XCTAssertEqual(keys.savedLabel(editor.id), shortcut.label)
        let file = directory.appending(path: "keys.json")
        for original in [Data("{".utf8), Data(#"{"version":2,"value":{}}"#.utf8)] {
            try original.write(to: file)
            XCTAssertThrowsError(try store.load("keys", default: HotKeys.Bindings()))
            XCTAssertThrowsError(try keys.change(editor.id, nil))
            XCTAssertTrue(keys.hasBinding(editor.id))
            XCTAssertEqual(try Data(contentsOf: file), original)
        }
        try FileManager.default.removeItem(at: file)
        try keys.change(editor.id, nil)
        XCTAssertTrue(keys.missingApplications.isEmpty)
        let all = UInt32(controlKey | optionKey | shiftKey | cmdKey)
        let free = Shortcut(key: UInt32(kVK_F19), modifiers: all, label: "F19")
        let commands = ["one", "two", "three"].map { Candidate(Descriptor($0, $0, "")) }
        var saves = 0
        var failing = true
        let bulk = HotKeys(["one": shortcut], available: commands, save: { _ in
            if failing { throw Failure.invalid }
            saves += 1
        }, send: { _ in })
        let preset = ["one": free, "two": free, "three": shortcut]
        XCTAssertThrowsError(try bulk.assign(preset))
        XCTAssertFalse(bulk.hasBinding("two"))
        failing = false
        let result = try bulk.assign(preset)
        XCTAssertEqual(result.added, 1)
        XCTAssertEqual(result.skipped.map { $0.prefix(while: { $0 != ":" }) }, ["one", "three"])
        XCTAssertEqual(bulk.savedLabel("one"), shortcut.label)
        XCTAssertEqual(bulk.savedLabel("two"), free.label)
        XCTAssertEqual(try bulk.assign(["two": free]).skipped, [])
        XCTAssertEqual(saves, 1)
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.control, .option, .function, .numericPad],
            timestamp: 0, windowNumber: 0, context: nil, characters: "\u{F702}",
            charactersIgnoringModifiers: "\u{F702}", isARepeat: false, keyCode: UInt16(kVK_LeftArrow)))
        XCTAssertEqual(try Shortcut.read(event).label, "⌃⌥ ←")
        let lock = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.control, .command], timestamp: 0, windowNumber: 0,
            context: nil, characters: "q", charactersIgnoringModifiers: "q", isARepeat: false,
            keyCode: UInt16(kVK_ANSI_Q)))
        XCTAssertThrowsError(try Shortcut.read(lock))
        let remapFile = directory.appending(path: "remaps.json")
        let remapper = Remapper(RemapPreferences(), monitor: KeyMonitor(),
                                save: { try store.save($0, as: "remaps") })
        let right = RemapRule(.chord(KeyStroke(kVK_ANSI_Grave, shiftKey), .right), KeyStroke(kVK_End))
        try remapper.put(right)
        XCTAssertEqual(try store.load("remaps", default: RemapPreferences()), remapper.preferences)
        XCTAssertEqual(remapper.preferences.rules.count, 6)
        for input in [RemapRule.Input.chord(KeyStroke(kVK_ANSI_P, controlKey), .left), .tap(kVK_Command),
                      .chord(KeyStroke(kVK_F13), .either), .tap(kVK_ANSI_A)] {
            XCTAssertThrowsError(try remapper.put(RemapRule(input, KeyStroke(kVK_End))))
        }
        try remapper.remove(right.id)
        XCTAssertEqual(remapper.preferences.rules, RemapRule.defaults)
        var broken = RemapPreferences()
        broken.rules.append(RemapRule(.tap(kVK_Command), KeyStroke(kVK_End)))
        try FileManager.default.removeItem(at: remapFile)
        try store.save(broken, as: "remaps")
        let invalid = try Data(contentsOf: remapFile)
        XCTAssertThrowsError(try store.load("remaps", default: RemapPreferences()))
        XCTAssertThrowsError(try remapper.put(right))
        XCTAssertEqual(remapper.preferences.rules, RemapRule.defaults)
        XCTAssertEqual(try Data(contentsOf: remapFile), invalid)
        XCTAssertEqual(bulk.title(using: KeyStroke(kVK_F19, Int(all))), "two")
        XCTAssertNil(bulk.title(using: KeyStroke(kVK_F19)))
        let spare = Shortcut(key: UInt32(kVK_F20), modifiers: all, label: "F20")
        try bulk.change("two", nil)
        var stored = Set<String>()
        var refusing = false
        let toggled = HotKeys(
            ["one": free, "palette.open": spare],
            available: commands + [Candidate(Descriptor("palette.open", "Palette", ""))],
            disabled: ["palette.open"], save: { _ in },
            saveDisabled: { if refusing { throw Failure.invalid }; stored = $0 }, send: { _ in })
        XCTAssertTrue(toggled.isEnabled("palette.open"))
        XCTAssertNotNil(toggled.label("palette.open"))
        refusing = true
        XCTAssertThrowsError(try toggled.setEnabled(["one"], false))
        XCTAssertTrue(toggled.isEnabled("one"))
        XCTAssertNotNil(toggled.label("one"))
        refusing = false
        toggled.record("one")
        try toggled.setEnabled(["one", "two", "palette.open"], false)
        XCTAssertNil(toggled.recording)
        XCTAssertEqual(stored, ["one", "two"])
        XCTAssertNil(toggled.label("one"))
        XCTAssertEqual(toggled.savedLabel("one"), free.label)
        XCTAssertNotNil(toggled.target("one"))  // The menu bar still runs it.
        XCTAssertThrowsError(try toggled.change("three", free))  // Its key stays reserved.
        XCTAssertThrowsError(try toggled.change("two", spare))
        toggled.record("two")
        XCTAssertNil(toggled.recording)
        XCTAssertEqual(try toggled.assign(["two": shortcut]).skipped, ["two: Turned off in Settings."])
        // Another owner takes the key while the item is off.
        try bulk.change("two", free)
        for synced in [false, true] {
            if synced { try toggled.replaceBindings(nil, disabled: ["two"]) {} }
            else { try toggled.setEnabled(["one"], true) }
            XCTAssertTrue(toggled.isEnabled("one"))
            XCTAssertNotNil(toggled.message(for: "one"))
            XCTAssertTrue(toggled.hasConflict)
            try toggled.setEnabled(["one"], false)
            XCTAssertFalse(toggled.hasConflict)
        }
        try bulk.change("two", nil)
        // Keys from another Mac are saved but stay silent.
        try toggled.replaceBindings(["two": free, "palette.open": spare]) {}
        XCTAssertNil(toggled.label("two"))
        XCTAssertEqual(toggled.savedLabel("two"), free.label)
        XCTAssertThrowsError(try toggled.replaceBindings(nil, disabled: ["one"]) { throw Failure.invalid })
        XCTAssertNil(toggled.label("two"))
        try toggled.replaceBindings(nil, disabled: ["one"]) {}
        XCTAssertEqual(toggled.label("two"), free.label)
        try toggled.setEnabled(["two"], false)
        try toggled.change("two", nil)
        XCTAssertFalse(toggled.hasBinding("two"))
        let left = Candidate(Descriptor("window.left", "Left Half", "", aliases: ["snap"], group: "Window"))
        let all4 = [editor, commands[0], left, Candidate(Descriptor("system.lock", "Lock Screen", "", group: "System"))]
        let resize = Candidate(Descriptor("shortcut.run", "Resize", "", group: "Shortcuts"), id: "shortcut:A")
        XCTAssertEqual(
            (all4 + [resize]).map(ShortcutCategory.init), [.applications, .capeshift, .window, .system, .shortcuts])
        // Deleting an AI command frees its key in the same save.
        let ai = Candidate(
            Descriptor("ai.run", "Fix", "", input: .text, allowsShortcut: true, group: "AI Commands"), id: "ai:A")
        XCTAssertEqual(ShortcutCategory(ai), .ai)
        XCTAssertTrue(ShortcutCategory.commandsPage.contains(.ai))
        var releases = [Bool]()
        let releasing = HotKeys(["ai:A": free], available: commands + [ai], save: { _ in }, send: { _ in })
        XCTAssertThrowsError(try releasing.release("ai:A") { _ in throw Failure.invalid })
        XCTAssertNotNil(releasing.label("ai:A"))
        releasing.record("ai:A")
        try releasing.release("ai:A") { releases.append($0 != nil) }
        XCTAssertNil(releasing.recording)
        XCTAssertFalse(releasing.hasBinding("ai:A"))
        try releasing.release("ai:A") { releases.append($0 != nil) }  // Without a key, there are no shortcuts to save.
        XCTAssertEqual(releases, [true, false])
        try releasing.change("one", free)
        try releasing.change("one", nil)
        // The key stays if the commands couldn't be read.
        let unread = HotKeys(["ai:A": free], available: commands, save: { _ in }, send: { _ in })
        XCTAssertEqual(unread.missingAICommands, ["ai:A"])
        XCTAssertTrue(unread.missingShortcuts.isEmpty)
        XCTAssertEqual(unread.title("ai:A"), "Unavailable AI Command")
        // The key of a deleted shortcut stays reserved until the user removes it.
        let gone = HotKeys(["shortcut:B": free], available: commands, save: { _ in }, send: { _ in })
        XCTAssertEqual(gone.missingShortcuts, ["shortcut:B"])
        XCTAssertTrue(gone.missingApplications.isEmpty)
        XCTAssertThrowsError(try gone.change("one", free)) {
            XCTAssertTrue($0.localizedDescription.contains("Unavailable Shortcut"))
        }
        try gone.change("shortcut:B", nil)
        XCTAssertTrue(gone.missingShortcuts.isEmpty)
        var filter = ShortcutFilter()
        filter.query = " SNAP "
        XCTAssertEqual(filter.items(all4) { _ in false }.map(\.id), ["window.left"])
        filter = ShortcutFilter(category: .system)
        XCTAssertEqual(filter.items(all4) { _ in false }.map(\.id), ["system.lock"])
        filter = ShortcutFilter(assignedOnly: true)
        XCTAssertEqual(filter.items(all4) { $0 == "one" }.map(\.id), ["one"])

        let tile = Shortcut(key: UInt32(kVK_F17), modifiers: all, label: "F17")
        let sleep = Shortcut(key: UInt32(kVK_F16), modifiers: all, label: "F16")
        let split = HotKeys(
            ["window.left": tile, "system.lock": sleep], available: all4, save: { _ in }, send: { _ in })
        XCTAssertFalse(split.conflictsOnlyInWindows)
        try split.setEnabled(split.targets.map(\.id).filter(split.isWindowCommand), false)
        XCTAssertEqual(split.disabled, ["window.left"])
        // Another owner takes the keys while the items are off.
        let owner = HotKeys(["one": tile], available: commands, save: { _ in }, send: { _ in })
        try split.setEnabled(["window.left"], true)
        XCTAssertTrue(split.conflictsOnlyInWindows)
        try split.setEnabled(["system.lock"], false)
        try owner.change("two", sleep)
        try split.setEnabled(["system.lock"], true)
        XCTAssertTrue(split.hasConflict)
        XCTAssertFalse(split.conflictsOnlyInWindows)
    }
}
