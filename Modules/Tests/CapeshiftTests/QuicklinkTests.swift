import CommandAPI
import XCTest

@testable import Quicklinks

final class QuicklinkTests: XCTestCase {
    @MainActor func testQuicklinks() throws {
        var saved = QuicklinkPreferences()
        let library = QuicklinkLibrary(saved, reserved: { ["g", "google"] }) { saved = $0 }
        func add(_ name: String, _ link: String, _ keyword: String? = nil) throws {
            try library.put(Quicklink(id: UUID(), name: name, link: link, keyword: keyword))
        }
        func text(_ item: Candidate?) -> String? { if case .text(let text)? = item?.value { text } else { nil } }
        try add("GitHub", "https://github.com/{query}", "gh")
        try add("GitHub Search", "https://github.com/search?q={query}&type=code")
        try add("Slack", "slack://open")
        XCTAssertEqual(text(library.matches("GH a/b?c&d#e+f%日").keyword),
            "https://github.com/a%2Fb%3Fc%26d%23e%2Bf%25%E6%97%A5")
        XCTAssertEqual(library.matches("github search foo").named.compactMap(text),
            ["https://github.com/search?q=foo&type=code"])
        XCTAssertEqual(library.matches("github foo").named.compactMap(text), ["https://github.com/foo"])
        XCTAssertNil(library.matches("gh ").keyword)
        XCTAssertEqual(
            Quicklink(name: "Wiki", link: "https://ja.example/日本?q={query}").url("a/日")?.absoluteString,
            "https://ja.example/%E6%97%A5%E6%9C%AC?q=a%2F%E6%97%A5")
        XCTAssertTrue(library.matches("slack foo").named.isEmpty)
        XCTAssertEqual(library.matches("").links.map(\.fill), ["gh ", "GitHub Search ", nil])
        XCTAssertEqual(Set(library.matches("").links.map(\.id)).count, 3)
        XCTAssertEqual(
            Quicklink(name: "Exact", link: #"https://a.example/?q="{query}" x"#).url("c+ 日")?.absoluteString,
            "https://a.example/?q=%22c%2B%20%E6%97%A5%22%20x")
        // A name that is a Web search word loses to it. A longer one doesn't.
        let engines = QuicklinkLibrary(QuicklinkPreferences(), reserved: { ["google"] }) { _ in }
        try engines.put(Quicklink(name: "Google", link: "https://a.example/{query}"))
        try engines.put(Quicklink(name: "Google Maps", link: "https://b.example/{query}"))
        XCTAssertTrue(engines.matches("google foo").named.isEmpty)
        XCTAssertEqual(engines.matches("google maps foo").named.compactMap(text), ["https://b.example/foo"])
        for (link, keyword) in [
            ("https://a.example", "G"), ("https://a.example", "GH"), ("https://a.example", "a b"),
            ("example.com", nil), ("localhost:3000", nil), ("https://", nil), ("file:///etc", nil), ("JavaScript:alert(1)", nil),
            ("https://a.example/{clipboard}", nil), ("https://a.example/{", nil),
        ] as [(String, String?)] { XCTAssertThrowsError(try add("Bad", link, keyword), link) }
        XCTAssertThrowsError(try add(" ", "https://a.example"))
        XCTAssertEqual(saved.links.count, 3)
        // 開いただけでは編集中とみなさず、同期が届いたら新しい内容にする
        library.draft = Quicklink(name: "", link: "")
        XCTAssertFalse(library.editing)
        library.draft = saved.links[0]
        XCTAssertFalse(library.editing)
        var synced = saved
        synced.links[0].name = "Synced"
        try library.replace(synced) {}
        XCTAssertEqual(library.draft?.name, "Synced")
        library.draft?.name = "Changed"
        XCTAssertTrue(library.editing)
        try library.replace(saved) {}
        XCTAssertEqual(library.draft?.name, "Changed")
        let unreadable = QuicklinkLibrary(nil, reserved: { [] }) { _ in XCTFail() }
        XCTAssertThrowsError(try unreadable.remove(UUID()))

        let target = QuicklinkLibrary(QuicklinkPreferences(), reserved: { ["g"] }) { _ in }
        let items = [
            ("A", "https://a.example/{argument}", "a"), ("B", #"https://b.example/{argument name="x" default="y"}/{argument name="x"}"#, "g"),
            ("C", "https://c.example/{Query}", nil), ("D", "https://d.example/{argument}/{argument}", nil),
            ("E", "https://e.example/{clipboard}", nil), ("F", "~/Downloads", nil), ("G", "https://g.example/{argument | raw}", nil),
        ].map { ImportedQuicklink(name: $0.0, link: $0.1, keyword: $0.2, opensWith: false) }
        let result = try target.merge(items)
        XCTAssertEqual(result.added, 3)
        XCTAssertEqual(target.preferences.links.map(\.link),
            ["https://a.example/{query}", "https://b.example/{query}/{query}", "https://c.example/{query}"])
        XCTAssertEqual(target.preferences.links.map(\.keyword), ["a", nil, nil])
        XCTAssertEqual(result.details, [
            "B: Added without its keyword, which is already in use.", "B: Added without the argument’s default or options.",
            "D: Skipped. Only one argument is supported.", "E: Skipped. It uses {clipboard}.",
            "F: Skipped. Files and folders aren’t supported.", "G: Skipped. It changes the argument’s text.",
        ])
        let again = try target.merge(items)
        XCTAssertEqual([again.added, again.existing], [0, 3])
    }
}
