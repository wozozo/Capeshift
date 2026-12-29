import Carbon
import CommandAPI
import XCTest

@testable import AppShell
@testable import Clipboard
@testable import Input
@testable import Launcher
@testable import Snippets

final class SnippetTests: XCTestCase {
    private let context = Invocation(display: 1, frontPID: nil)

    @MainActor func testSnippets() async throws {
        var library = SnippetPreferences()
        func put(_ name: String, _ keyword: String?, _ text: String = "x") throws {
            try library.put(Snippet(name: name, text: text, keyword: keyword))
        }
        try put("Address", ";addr", "Tokyo")
        try put("b thanks", nil, "See the ADDRESS")
        try put("A thanks", ";Addr2")
        for bad in [";addr", ";a", ";address", "my mail", "it's", "a`b", "a\"b", "住所"] {
            XCTAssertThrowsError(try put("bad", bad), bad)
        }
        XCTAssertThrowsError(try put(" ", nil))
        XCTAssertThrowsError(try put("empty", nil, ""))
        XCTAssertNoThrow(try put("limit", nil, String(repeating: "あ", count: 65_536)))
        XCTAssertThrowsError(try put("long", nil, String(repeating: "あ", count: 65_537)))
        library.snippets.removeAll { $0.name == "limit" }
        XCTAssertEqual(library.search("").map(\.name), ["A thanks", "Address", "b thanks"])
        XCTAssertEqual(library.search("addr").map(\.name), ["Address", "A thanks", "b thanks"])
        XCTAssertEqual(library.search(";addr").map(\.name), ["Address", "A thanks"])

        // 取り込みは繰り返しても増えず、既存の項目を変えない
        let file = Data(#"[{"name":"Mail","text":"a@example.com","keyword":";mail","extra":1},{"name":"Other","text":"y","keyword":";addr"},{"name":"Address","text":"Tokyo","keyword":";addr"}]"#.utf8)
        XCTAssertEqual(try library.merge(file), SnippetImport(added: 2, skipped: 1, withoutKeyword: 1))
        XCTAssertEqual(try library.merge(file), SnippetImport(added: 0, skipped: 3, withoutKeyword: 0))
        let before = library
        XCTAssertThrowsError(try library.merge(Data(#"[{"name":"ok","text":"z"},{"name":"no text"}]"#.utf8)))
        XCTAssertThrowsError(try library.merge(Data(#"[{"name":"ok","text":"z"},{"name":" ","text":"z"}]"#.utf8))) {
            XCTAssertEqual($0.localizedDescription, "An item in this file has no name.")
        }
        XCTAssertEqual(library, before)
        XCTAssertEqual(try JSONDecoder().decode(SnippetPreferences.self, from: JSONEncoder().encode(library)), library)

        // Raycast の古い日付の書き方は、読み取れるものだけ直す
        for (old, new) in [
            (#"{date "YYYY-MM-dd'T'HH:mm:ssZ"}"#, #"{date format="yyyy-MM-dd'T'HH:mm:ssZ"}"#),
            (#"a {time "'Y'HH" +3d  -1h} b"#, #"a {time format="'Y'HH" offset="+3d -1h"} b"#),
            (#"{date "x" +3q}"#, #"{date "x" +3q}"#), (#"{date format="YYYY"} {cursor}"#, #"{date format="YYYY"} {cursor}"#),
        ] { XCTAssertEqual(SnippetTemplate.converted(old), new) }
        let dated = [Snippet(name: "Dated", text: #"{date "YYYY"}"#, keyword: "")]
        XCTAssertEqual(library.merge(dated), SnippetImport(added: 1, skipped: 0, withoutKeyword: 0))
        XCTAssertEqual(library.merge(dated), SnippetImport(added: 0, skipped: 1, withoutKeyword: 0))
        XCTAssertEqual(library.snippets.last?.text, #"{date format="yyyy"}"#)
        library.snippets[library.snippets.count - 1].text = dated[0].text  // 変換を始める前に取り込んだもの
        XCTAssertEqual(
            library.merge(dated + [Snippet(name: " ", text: "z")]),
            SnippetImport(added: 0, skipped: 1, withoutKeyword: 0, invalid: 1))

        func resolve(_ text: String, clipboard: String = "") -> (text: String, trailing: Int) {
            SnippetTemplate(text).resolve(
                clipboard: clipboard, now: Date(timeIntervalSince1970: 0), locale: Locale(identifier: "en_US_POSIX"),
                timeZone: TimeZone(identifier: "UTC")!)
        }
        XCTAssertEqual(resolve(#"{date format="yyyy-MM-dd HH:mm" offset="+1M -1d +2h +5m"}"#).text, "1970-01-31 02:05")
        XCTAssertEqual(resolve("{day} {day offset=-3d}").text, "Thursday Monday")
        XCTAssertEqual(resolve("<{clipboard}>", clipboard: "{date}{cursor}").text, "<{date}{cursor}>")
        let cursor = resolve("a{cursor}👩‍👩‍👧\r\nb")
        XCTAssertEqual(cursor.text, "a👩‍👩‍👧\r\nb")
        XCTAssertEqual(cursor.trailing, 3)
        let ids = resolve("{uuid} {uuid}").text.split(separator: " ")
        XCTAssertNotEqual(ids[0], ids[1])
        let literal = #"{argument} {date offset="+ 2d"} {clipboard | trim} { return }"#
        XCTAssertEqual(resolve(literal).text, literal)
        XCTAssertEqual(SnippetTemplate(literal).problems, ["{argument}", #"{date offset="+ 2d"}"#, "{clipboard | trim}"])
        XCTAssertEqual(resolve("{cursor}a{cursor}").text, "a{cursor}")
        XCTAssertEqual(SnippetTemplate("{cursor}a{cursor}").problems, ["{cursor}"])

        let items = [Snippet(name: "One", text: "1"), Snippet(name: "Two", text: "2")]
        struct SaveError: Error {}
        var fails = false, changes = 0
        let saved = SnippetLibrary(SnippetPreferences()) { _ in if fails { throw SaveError() } }
        saved.changed = { changes += 1 }
        try saved.put(items[0])
        fails = true
        XCTAssertThrowsError(try saved.put(items[1]))
        XCTAssertThrowsError(try saved.merge(file))
        XCTAssertThrowsError(try saved.setEnabled(true))
        XCTAssertEqual(saved.preferences.snippets, [items[0]])
        XCTAssertFalse(saved.preferences.enabled)
        XCTAssertEqual(changes, 1)
        // 変更のある編集中の内容は、作成や別の編集で置き換えない
        saved.edit(items[0].id)
        saved.draft?.text = "changed"
        saved.create()
        XCTAssertEqual(saved.draft?.text, "changed")
        XCTAssertTrue(saved.editing)
        saved.draft?.text = items[0].text
        // An open snippet without changes follows what sync applies, so saving it can’t bring the old one back.
        var synced = saved.preferences
        synced.snippets[0].text = "synced"
        try saved.replace(synced) {}
        XCTAssertEqual(saved.draft?.text, "synced")
        XCTAssertFalse(saved.editing)
        saved.create()
        XCTAssertEqual(saved.draft?.name, "")
        let broken = SnippetLibrary(nil, issue: "Unreadable") { _ in XCTFail("Overwrote a file that could not be read") }
        XCTAssertThrowsError(try broken.put(items[0]))
        var log = [String]()
        func makeModel() -> SnippetModel {
            SnippetModel(
                SnippetActions(
                    search: { query in items.filter { query.isEmpty || $0.name == query } },
                    use: { log.append("\($2 ? "paste" : "copy") \($0.name)") }, create: { log.append("create") },
                    edit: { id in log.append("edit \(items.first { $0.id == id }!.name)") }, settings: {}),
                invocation: context, close: { log.append("close") })
        }
        var model = makeModel()
        model.handle(.up)
        XCTAssertEqual(model.selection, items[1].id)
        model.handle(.accept)
        model.handle(.accept)  // 閉じた後のキーは無視する
        XCTAssertEqual(log, ["close", "paste Two"])
        log = []
        model = makeModel()
        model.query = "none"
        model.handle(.accept)
        model.handle(.edit)
        XCTAssertEqual(log, [])
        model.handle(.cancel)
        XCTAssertEqual(model.entries, items)
        model.handle(.cancel)
        XCTAssertEqual(log, ["close"])
        for (key, result) in [(SnippetModel.Key.copy, "copy One"), (.edit, "edit One"), (.create, "create")] {
            log = []
            makeModel().handle(key)
            XCTAssertEqual(log, ["close", result])
        }
    }

    @MainActor func testKeywordExpansion() {
        var gate = ExpansionGate<String>([";addr", "!"])
        typealias Decision = ExpansionGate<String>.Decision
        func send(_ text: String, key: Int = kVK_ANSI_A, kind: KeyInput.Kind = .down,
                  _ held: ModifierKeys = [], repeating: Bool = false) -> Decision {
            gate.handle(KeyInput(kind: kind, key: key, modifiers: held, repeating: repeating, time: 0),
                        text: text, event: kind == .up ? text + "↑" : text)
        }
        func type(_ text: String) -> Decision { text.map { send(String($0)) }.last! }
        func matches(_ text: String) -> Bool {
            defer { _ = gate.end() }
            return type(text) == .match(";addr")
        }
        XCTAssertTrue(matches(";addr"))
        XCTAssertTrue(matches("foo ;addr"))
        XCTAssertTrue(matches("foo\r;addr"))
        for text in ["foo;addr", ";ADDR", "住;addr"] { XCTAssertFalse(matches(text), text) }
        // Delete は 1 文字だけ戻す。長すぎる語から戻っても正しく数える
        _ = type(";adx")
        XCTAssertEqual(send("\u{7f}", key: kVK_Delete), .pass)
        XCTAssertTrue(matches("dr"))
        _ = type(";addxxxxxx")
        for _ in 0..<6 { _ = send("\u{7f}", key: kVK_Delete) }
        XCTAssertTrue(matches("r"))
        // カーソルが動きうる操作では記録を空にする
        let resets: [() -> Decision] = [
            { send("", kind: .pointer) }, { send("\u{F702}", key: kVK_LeftArrow) }, { send("\u{1b}", key: kVK_Escape) },
            { send("a", .leftCommand) }, { send("\u{1}", .leftControl) },
            { send("\u{7f}", key: kVK_Delete, .leftOption) }, { send("\u{F728}", key: kVK_ForwardDelete) },
        ]
        for (index, reset) in resets.enumerated() {
            _ = type(";ad")
            XCTAssertEqual(reset(), .pass)
            XCTAssertFalse(matches("dr"), "\(index)")
        }

        // 中止なら最後のキーも含めて流す
        XCTAssertEqual(send("!", key: kVK_ANSI_1), .match("!"))
        XCTAssertEqual(send("!", key: kVK_ANSI_1, kind: .up), .hold)
        XCTAssertEqual(send("b"), .hold)
        XCTAssertEqual(gate.end(), ["!", "!↑", "b"])
        XCTAssertFalse(gate.commit())
        // 確定後は最後のキーを流さない。押し続けたリピートも、保留中の二つ目のキーワードの展開もない
        XCTAssertEqual(send("!", key: kVK_ANSI_1), .match("!"))
        XCTAssertEqual(send("!", key: kVK_ANSI_1, repeating: true), .drop)
        XCTAssertTrue(gate.commit())
        XCTAssertEqual(send("!", key: kVK_ANSI_1, repeating: true), .drop)
        XCTAssertEqual(send("!", key: kVK_ANSI_1, kind: .up), .drop)
        XCTAssertEqual(type(" ;addr"), .hold)
        XCTAssertEqual(gate.end().joined(), " ;addr")
        // 前面が変わって捨てたときも、押し続けたキーのリピートは保留の後まで捨てる
        XCTAssertEqual(send("!", key: kVK_ANSI_1), .match("!"))
        XCTAssertTrue(gate.commit())
        XCTAssertEqual(gate.end(), [])
        XCTAssertTrue(gate.swallowing)
        XCTAssertEqual(send("!", key: kVK_ANSI_1, repeating: true), .drop)
        XCTAssertEqual(send("!", key: kVK_ANSI_1, kind: .up), .drop)
        XCTAssertFalse(gate.swallowing)
        // 一致は 1 文字ずつ打った押下だけ。リピート、まとめて届いた文字、⌘ 付きの出力では展開しない
        _ = type(" ;add")
        XCTAssertEqual(send("r", repeating: true), .pass)
        _ = type(" ;ad")
        XCTAssertEqual(send("dr"), .pass)
        _ = type(" ;add")
        XCTAssertEqual(send("r", .leftCommand), .pass)
        XCTAssertFalse(gate.holding)
        // 保留中の修飾キーは通し、クリックと ⌘ は保留を終わらせる
        for interrupt in [{ send("", kind: .pointer) }, { send("\t", key: kVK_Tab, .leftCommand) }] {
            XCTAssertEqual(type(" !"), .match("!"))
            XCTAssertEqual(send("", key: kVK_Shift, kind: .modifier, .leftShift), .pass)
            XCTAssertEqual(interrupt(), .release)
            _ = gate.end()
            XCTAssertFalse(gate.holding)
        }

        // 変換後のキーは、修飾キーを含めて配列が打つ文字で判定する
        let us = (TISCreateInputSourceList(
            [kTISPropertyInputSourceID: "com.apple.keylayout.US"] as CFDictionary, true
        )?.takeRetainedValue() as? [TISInputSource])?.first
        let strokes = [KeyStroke(kVK_ANSI_Grave, shiftKey), KeyStroke(kVK_ANSI_A, shiftKey), KeyStroke(kVK_ANSI_A)]
        XCTAssertEqual(strokes.map { us.flatMap(KeyLayout.init)?.text($0) }, ["~", "A", "a"])

        func allowed(_ front: String?, key: Bool = false, ascii: Bool = true) -> Bool {
            Expander.allowed(front: front, own: "own", hasKeyWindow: key, ascii: ascii, excluded: ["secret"])
        }
        XCTAssertTrue(allowed("app"))
        XCTAssertFalse(allowed("app", key: true))  // パレットは前面のアプリを変えない
        XCTAssertFalse(allowed("app", ascii: false))
        for front in ["own", "secret", nil] { XCTAssertFalse(allowed(front)) }
    }
}
