import AppKit
import Carbon
import CommandAPI
import SwiftUI
import XCTest

@testable import AppShell
@testable import Clipboard
@testable import Input

final class PanelTests: XCTestCase {
    private let context = Invocation(display: 1, frontPID: nil)

    @MainActor func testHistoryPanel() async throws {
        var stored = (1...3).map { ClipboardEntry(id: Int64($0), title: "\($0)", isImage: false, source: nil, date: .now) }
        var deleted = [[Int64]]()
        var used = [(Int64, Bool)]()
        var closes = 0
        var slow: CheckedContinuation<Void, Never>?
        let actions = HistoryActions(
            search: { query in
                if query == "slow" { await withCheckedContinuation { slow = $0 } }
                return query == "3" ? stored.filter { $0.id == 3 } : stored
            },
            content: { _ in .text("") },
            ids: { $0 == .fiveMinutes ? [] : stored.map(\.id) },
            delete: { ids in
                deleted.append(ids)
                stored.removeAll { ids.contains($0.id) }
            },
            use: { used.append(($0.id, $2)) }, settings: {})
        var model = HistoryModel(actions, invocation: context) { closes += 1 }

        model.query = "slow"
        let stale = Task { await model.reload() }
        while slow == nil { await Task.yield() }
        model.query = "3"
        await model.reload()
        slow?.resume()
        await stale.value
        XCTAssertEqual(model.entries.map(\.id), [3])
        await model.handle(.cancel)
        XCTAssertEqual(model.query, "")
        XCTAssertEqual(model.entries.count, 3)

        // A new query selects its first result, even when Return arrives before the results.
        model.selection = 2
        model.query = "all"
        await model.handle(.copy)
        XCTAssertEqual(used.map(\.0), [1])
        // A closed panel ignores keys that were still waiting.
        await model.handle(.accept)
        XCTAssertEqual(used.count, 1)
        XCTAssertEqual(closes, 1)
        model = HistoryModel(actions, invocation: context) { closes += 1 }
        slow = nil
        model.query = "slow"
        let waiting = Task { await model.handle(.accept) }
        while slow == nil { await Task.yield() }
        model.dismiss()
        slow?.resume()
        await waiting.value
        XCTAssertEqual(used.count, 1)
        used = []
        closes = 0
        model = HistoryModel(actions, invocation: context) { closes += 1 }
        await model.reload()

        // A copy recorded while the list is open appears without moving the selection.
        stored.insert(ClipboardEntry(id: 9, title: "9", isImage: false, source: nil, date: .now), at: 0)
        await model.reload()
        XCTAssertEqual(model.entries.first?.id, 9)
        XCTAssertEqual(model.selection, 1)
        stored.removeFirst()
        await model.reload()

        model.selection = 2
        await model.handle(.delete)
        XCTAssertEqual(model.selection, 3)
        await model.handle(.delete)
        XCTAssertEqual(model.selection, 1)

        await model.handle(.deleteEntries)
        XCTAssertEqual(model.counts[.fiveMinutes], 0)
        XCTAssertEqual(model.period, .fifteenMinutes)  // 0 件は選べない
        await model.handle(.up)
        XCTAssertEqual(model.period, .all)
        await model.handle(.accept)
        XCTAssertEqual(model.mode, .confirm(.all, [1]))
        stored.append(ClipboardEntry(id: 4, title: "4", isImage: false, source: nil, date: .now))
        await model.handle(.accept)  // 初期選択はキャンセル
        XCTAssertEqual(model.mode, .periods)
        XCTAssertEqual(deleted, [[2], [3]])
        stored.removeLast()
        await model.handle(.accept)
        stored.append(ClipboardEntry(id: 4, title: "4", isImage: false, source: nil, date: .now))
        await model.handle(.down)
        await model.handle(.accept)
        XCTAssertEqual(deleted.last, [1])
        XCTAssertEqual(model.mode, .list)
        XCTAssertEqual(model.entries.map(\.id), [4])

        await model.handle(.accept)
        XCTAssertEqual(used.map(\.1), [true])
        XCTAssertEqual(closes, 1)

        let lines = displayable("short\r\n" + String(repeating: "x", count: 5_000) + "\nend")
            .components(separatedBy: .newlines)
        XCTAssertLessThanOrEqual(lines.map(\.count).max() ?? 0, 2_000)
        XCTAssertEqual(lines.joined(), "short" + String(repeating: "x", count: 5_000) + "end")
        XCTAssertEqual(displayable("a\n\nb"), "a\n\nb")
    }

    @MainActor func testVisiblePanelTakesShortcutsFirst() {
        let shortcut = Shortcut(key: UInt32(kVK_ANSI_X), modifiers: UInt32(cmdKey | shiftKey), label: "⇧⌘ X")
        var sent = [String]()
        var taken = true
        let keys = HotKeys(["one": shortcut], available: [], save: { _ in }, send: { sent.append($0) })
        keys.intercept = { $0 == shortcut && taken }
        keys.pressed("one")
        XCTAssertEqual(sent, [])
        taken = false
        keys.pressed("one")
        XCTAssertEqual(sent, ["one"])
    }

    @MainActor func testConfirmationIgnoresDoubleClick() {
        // 前の画面でのダブルクリックの2回目を、確認への回答にしない
        let opened = Date(timeIntervalSince1970: 100), interval = NSEvent.doubleClickInterval
        let clicks = DoubleClickGuard(opened: opened)
        XCTAssertFalse(clicks.accepts(at: opened))
        XCTAssertFalse(clicks.accepts(at: opened + interval))
        XCTAssertTrue(clicks.accepts(at: opened + interval + 0.01))
    }

    @MainActor func testPanelPosition() throws {
        // A quarter of the free height is above the panel, whatever the size of the display.
        let laptop = CGRect(x: 0, y: 49, width: 1470, height: 874)
        XCTAssertEqual(KeyPanel.frame(in: laptop), CGRect(x: 360, y: 349, width: 750, height: 475))
        // A lower panel starts at the same height, because it replaces the palette.
        XCTAssertEqual(KeyPanel.frame(in: laptop, height: 190).maxY, KeyPanel.frame(in: laptop).maxY)
        let small = CGRect(x: 0, y: 0, width: 640, height: 400)
        XCTAssertEqual(KeyPanel.frame(in: small), CGRect(x: 18, y: 18, width: 604, height: 364))
        // A long reason from another app wraps instead of leaving the display.
        func notice(_ text: String) -> CGSize { NSHostingView(rootView: Notice(text, symbol: "circle")).fittingSize }
        let short = notice("失敗"), long = notice(String(repeating: "失敗", count: 100))
        XCTAssertLessThan(short.width, 120)
        XCTAssertLessThanOrEqual(long.width, 560)
        XCTAssertGreaterThan(long.height, short.height * 2)

        // A moved panel keeps its distance from the initial position, inside the display.
        let home = KeyPanel.frame(in: laptop)
        XCTAssertEqual(KeyPanel.frame(in: laptop, offset: CGVector(dx: 100, dy: -60)), home.offsetBy(dx: 100, dy: -60))
        let far = CGVector(dx: 5_000, dy: -5_000)
        XCTAssertEqual(KeyPanel.frame(in: laptop, offset: far).origin, CGPoint(x: 702, y: 67))
        // Each direction snaps on its own.
        XCTAssertEqual(PanelPosition.offset(of: home.offsetBy(dx: 9, dy: 40), from: home), CGVector(dx: 0, dy: 40))

        let suite = "CapeshiftTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        PanelPosition.save(CGVector(dx: 1, dy: 2), for: "one", in: defaults)
        PanelPosition.save(CGVector(dx: 3, dy: 4), for: "two", in: defaults)
        PanelPosition.save(.zero, for: "one", in: defaults)
        XCTAssertEqual(PanelPosition.saved(for: "one", in: defaults), .zero)
        XCTAssertEqual(PanelPosition.saved(for: "two", in: defaults), CGVector(dx: 3, dy: 4))
    }

    @MainActor func testPreviewKeepsPlace() throws {
        // 日本語は表示のときにフォントが置き換わる。それを変更とみなして先頭へ戻さない
        let text = String(repeating: "日本語の長い履歴\n", count: 200)
        let host = NSHostingView(rootView: TextPreview(text: text))
        host.frame = CGRect(x: 0, y: 0, width: 300, height: 200)
        host.layoutSubtreeIfNeeded()
        func find(_ view: NSView) -> NSTextView? { view as? NSTextView ?? view.subviews.lazy.compactMap(find).first }
        let view = try XCTUnwrap(find(host))
        view.layoutManager?.ensureLayout(for: try XCTUnwrap(view.textContainer))
        view.scroll(CGPoint(x: 0, y: 500))
        let place = view.visibleRect.minY
        XCTAssertGreaterThan(place, 100)
        host.rootView = TextPreview(text: text)
        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.visibleRect.minY, place)
        host.rootView = TextPreview(text: text + "別")
        host.layoutSubtreeIfNeeded()
        XCTAssertLessThan(view.visibleRect.minY, 100)

        // 回答の続きが届いても、読んでいる位置から動かさない
        func answer(_ count: Int) -> TextPreview {
            let text = String(repeating: "- **要点** 二行以上に折り返す長さの説明文を、ここに書いておく\n", count: count)
            return TextPreview(answerText(text, markdown: true), inset: .zero, selectable: true)
        }
        let answers = NSHostingView(rootView: answer(300))
        answers.frame = host.frame
        answers.layoutSubtreeIfNeeded()
        let reading = try XCTUnwrap(find(answers))
        reading.layoutManager?.ensureLayout(for: try XCTUnwrap(reading.textContainer))
        reading.scroll(CGPoint(x: 0, y: reading.frame.height - 200))
        let line = reading.visibleRect.minY
        XCTAssertGreaterThan(line, 10_000)
        answers.rootView = answer(301)
        answers.layoutSubtreeIfNeeded()
        XCTAssertEqual(reading.visibleRect.minY, line)
    }

    @MainActor func testPanelHost() throws {
        final class Owner {}
        let host = PanelHost(), first = Owner(), second = Owner()
        var closed = [String](), keys = [String]()
        func open(_ name: String, _ owner: Owner, question: Bool = false) throws {
            let window = try XCTUnwrap(KeyPanel.make(on: 0))
            window.alphaValue = 0
            host.open(
                owner, window, content: EmptyView(), question: question,
                shortcut: { _ in
                    keys.append(name)
                    return true
                },
                closed: {
                    closed.append(name)
                    // 閉じた後の後片付けは、次に開いたパネルに触れない
                    host.close(owner)
                })
        }
        let key = UInt32(kVK_ANSI_X), command = UInt32(cmdKey)
        XCTAssertFalse(host.handle(key: key, modifiers: command))

        try open("A", first)
        try open("B", second)
        XCTAssertEqual(closed, ["A"])
        host.close(first)
        XCTAssertFalse(host.isOpen(first))
        XCTAssertTrue(host.isOpen(second))
        XCTAssertTrue(host.handle(key: key, modifiers: command))
        XCTAssertEqual(keys, ["B"])

        // コマンド自身が開閉するパネルは残し、ほかは閉じる
        host.close(unless: second)
        XCTAssertTrue(host.isOpen(second))
        host.close(unless: nil)
        XCTAssertEqual(closed, ["A", "B"])
        XCTAssertFalse(host.handle(key: key, modifiers: command))
        XCTAssertEqual(keys, ["B"])

        // 質問は、別のコマンドでは閉じず、次のパネルが開くと閉じる
        try open("C", first, question: true)
        host.close(unless: nil)
        XCTAssertTrue(host.isOpen(first))
        try open("D", first)
        XCTAssertEqual(closed, ["A", "B", "C"])
        XCTAssertTrue(host.isOpen(first))
        host.close(first)
        XCTAssertEqual(closed, ["A", "B", "C", "D"])

        for (code, modifiers, expected) in [
            (kVK_ANSI_1, 0, .character("1", command: false)), (kVK_ANSI_A, 0, .character("a", command: false)),
            (kVK_ANSI_1, cmdKey, .character("1", command: true)), (kVK_Return, 0, .accept),
            (kVK_ANSI_KeypadEnter, 0, .accept), (kVK_Escape, 0, .cancel), (kVK_ANSI_A, optionKey, nil),
            (kVK_ANSI_1, cmdKey | shiftKey, nil),
        ] as [(Int, Int, SwitcherPanel.Key?)] {
            let event = try XCTUnwrap(KeyPanel.event(key: UInt32(code), modifiers: UInt32(modifiers)))
            XCTAssertEqual(SwitcherPanel.key(for: event), expected)
        }
        // かな入力でも同じキーで選べる。押し続けたキーでは、選びも閉じもしない
        var log = [String]()
        let actions = SwitcherPanel.Actions(
            key: { key, _ in log.append(key); return key == "a" }, accept: { log.append("accept") }, settings: {},
            closed: {})
        for (code, repeats, handled) in [
            (kVK_ANSI_A, false, true), (kVK_ANSI_Z, false, false), (kVK_ANSI_A, true, true), (kVK_Escape, true, true),
            (kVK_Return, false, true), (kVK_Escape, false, true),
        ] {
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                characters: "ち", charactersIgnoringModifiers: "ち", isARepeat: repeats, keyCode: UInt16(code)))
            XCTAssertEqual(SwitcherPanel.handle(event, actions) { log.append("close") }, handled)
        }
        XCTAssertEqual(log, ["a", "z", "accept", "close"])
    }

    func testNoticeQueue() {
        var queue = NoticeQueue()
        XCTAssertFalse(queue.postpone("A"))
        queue.show(.message)
        XCTAssertFalse(queue.postpone("A"))  // ふつうの通知は、すぐ置き換える
        XCTAssertNil(queue.ended())

        // エラーとレイヤーの表示中に届いた通知は待ち、終わった後に1回だけ出す。同じ通知は続けて積まない
        for shown in [NoticeQueue.Shown.error, .layer] {
            queue.show(shown)
            for message in ["A", "A", "B", "A"] { XCTAssertTrue(queue.postpone(message)) }
            XCTAssertEqual(queue.ended(), "A\nB\nA")
            XCTAssertEqual(queue.shown, .nothing)
            XCTAssertNil(queue.ended())
        }

        // 別の通知に置き換わっても、待っている通知は失わない
        queue.show(.error)
        XCTAssertTrue(queue.postpone("A"))
        queue.show(.message)
        XCTAssertEqual(queue.ended(), "A")
    }

    @MainActor func testPanelReturnsFocus() throws {
        let settings = SettingsPanel(
            contentRect: CGRect(x: 0, y: 0, width: 80, height: 40), styleMask: [.titled, .nonactivatingPanel],
            backing: .buffered, defer: false)
        settings.isReleasedWhenClosed = false
        settings.alphaValue = 0
        defer { settings.close() }
        let panel = try XCTUnwrap(KeyPanel.make(on: 0))
        panel.alphaValue = 0

        // AppKit picks the next key window while the panel closes.
        var offered = [Bool]()
        let observer = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: nil
        ) { _ in MainActor.assumeIsolated { offered.append(settings.canBecomeKey) } }
        defer { NotificationCenter.default.removeObserver(observer) }

        // Settings open behind another app must not take the keyboard from it.
        settings.orderFrontRegardless()
        panel.present(EmptyView())
        panel.orderOut(nil)
        XCTAssertEqual(offered, [false])

        // Settings that were in use get it back.
        settings.makeKeyAndOrderFront(nil)
        panel.present(EmptyView())
        panel.orderOut(nil)
        XCTAssertEqual(offered, [false, true])
        settings.close()

        // チャットも、背後にあればキー入力を奪わない。Dockには、設定かチャットが開いている間だけ出る
        let policy = NSApp.activationPolicy()
        defer { NSApp.setActivationPolicy(policy) }
        let windows = AppWindows()
        windows.showChat { EmptyView() }
        windows.chat?.alphaValue = 0
        windows.configure(issues: [], prompt: EmptyModifier()) { _, _ in EmptyView() }
        windows.settings?.alphaValue = 0
        // 表示は次の順番に回されるので、ここで済ませる
        for window in [windows.chat, windows.settings] { window?.orderFrontRegardless() }
        XCTAssertEqual(NSApp.activationPolicy(), .regular)
        windows.settings?.close()
        XCTAssertEqual(NSApp.activationPolicy(), .regular)
        windows.chat?.close()
        XCTAssertEqual(NSApp.activationPolicy(), .accessory)
        let content = windows.chat?.contentView
        windows.showChat { EmptyView() }
        XCTAssertTrue(windows.chat?.contentView === content)  // 開き直しても同じ画面に戻る
        windows.chat?.close()
    }

    @MainActor func testSettingsPages() {
        XCTAssertEqual(Set(SettingsPage.main + SettingsPage.features), Set(SettingsPage.allCases))
        XCTAssertEqual(
            SettingsPage.matches("magnet"), [SettingsMatch(page: .windows, setting: "Assign Magnet Shortcuts")])
        XCTAssertEqual(SettingsPage.matches("linked devices").map(\.page), [.audio])
        for query in ["スポイト", "Color Picker", "Display P3"] {
            XCTAssertEqual(SettingsPage.matches(query).map(\.page), [.colorPicker])
        }
        let shortcuts = ["1Password", "1Password for Safari"].map { name in
            SettingsMatch(shortcut: Candidate(Descriptor("app.open", name, "app", input: .app),
                value: .app(URL(fileURLWithPath: "/Applications/" + name + ".app"))), isWindowCommand: false)
        }
        XCTAssertEqual(SettingsPage.matches(" 1password ", shortcuts: shortcuts), shortcuts)
        XCTAssertEqual(SettingsPage.matches("safari", shortcuts: shortcuts).first?.target, "/Applications/1Password for Safari.app")
        XCTAssertTrue(SettingsPage.matches("  ", shortcuts: shortcuts).isEmpty)
        XCTAssertEqual(
            SettingsPage.matches("summarize").map(\.page), [.assistant])
        XCTAssertEqual(SettingsPage.matches("read pages").map(\.page), [.assistant])
        XCTAssertEqual(
            SettingsPage.matches("connection"), [SettingsMatch(page: .assistant, setting: "Check Connection")])
        XCTAssertEqual(
            SettingsPage.matches("default model"), [SettingsMatch(page: .assistant, setting: "Default Model")])
        XCTAssertEqual(
            SettingsPage.matches("new ai command"), [SettingsMatch(page: .assistant, setting: "New AI Command")])
        XCTAssertEqual(SettingsPage.matches("privacy"), [SettingsMatch(page: .general, setting: nil)])
        XCTAssertEqual(SettingsPage.matches("appearance"), [SettingsMatch(page: .appearance, setting: nil)])
        XCTAssertEqual(SettingsPage.matches("transparency").map(\.page), [.appearance])
        XCTAssertEqual(Appearance.allCases.map(\.name), [.aqua, .darkAqua, nil])
    }
}
