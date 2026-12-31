import CommandAPI
import XCTest

@testable import Annotation
@testable import AppShell
@testable import AppleShortcuts
@testable import Capture
@testable import Clipboard
@testable import Launcher

final class LauncherTests: XCTestCase {
    func testRankingAndScaledSelection() {
        XCTAssertGreaterThan(match("ss", "ss"), match("ss", "ssh"))
        XCTAssertGreaterThan(match("ss", "ssh"), match("ss", "screenshot"))
        XCTAssertEqual(match("xyz", "screenshot"), 0)
        let rect = CGRect(x: 7.5, y: 13, width: 150, height: 90)
        XCTAssertEqual(
            pixelRect(rect, size: CGSize(width: 800, height: 600), width: 1600, height: 1200),
            CGRect(x: 15, y: 26, width: 300, height: 180))
        // 操作バーは範囲の右下、入らなければ右上、どちらも無理なら範囲内の下端。左右は画面に収める
        let screen = CGRect(x: -1000, y: 0, width: 1000, height: 800)
        let bar = CGSize(width: 80, height: 32)
        XCTAssertEqual(
            barFrame(bar, around: CGRect(x: -800, y: 200, width: 400, height: 400), in: screen),
            CGRect(x: -480, y: 158, width: 80, height: 32))
        XCTAssertEqual(
            barFrame(bar, around: CGRect(x: -1000, y: 20, width: 50, height: 400), in: screen),
            CGRect(x: -1000, y: 430, width: 80, height: 32))
        XCTAssertEqual(barFrame(bar, around: screen, in: screen), CGRect(x: -80, y: 10, width: 80, height: 32))
        // プレビューは範囲の右、入らなければ左。下端をそろえて上へ伸び、画面の高さを超えたら縮む
        let area = CGRect(x: -900, y: 200, width: 400, height: 400)
        XCTAssertEqual(
            previewFrame(CGSize(width: 800, height: 800), beside: area, in: screen),
            CGRect(x: -490, y: 200, width: 180, height: 180))
        XCTAssertEqual(
            previewFrame(CGSize(width: 800, height: 3000), beside: area, in: screen),
            CGRect(x: -490, y: 115, width: 180, height: 675))
        XCTAssertEqual(
            previewFrame(CGSize(width: 800, height: 7800), beside: area, in: screen),
            CGRect(x: -490, y: 10, width: 80, height: 780))
        XCTAssertEqual(
            previewFrame(CGSize(width: 800, height: 800), beside: area.offsetBy(dx: 500, dy: 0), in: screen),
            CGRect(x: -590, y: 200, width: 180, height: 180))
        XCTAssertNil(previewFrame(CGSize(width: 800, height: 800), beside: screen, in: screen))
    }

    @MainActor func testAppIndex() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        for path in [
            "Applications/A.app/Contents/Nested.app", "Applications/Utilities/B.app", "Applications/Capeshift.app",
            "Cellar/tool/1.0/Tool.app", "Cellar/tool/1.0/libexec/Helper.app", "opt", "Links",
            "opt/copy/A.app", "opt/py@1/IDLE.app", "opt/py@2/IDLE.app",
        ] {
            try fm.createDirectory(at: root.appending(path: path), withIntermediateDirectories: true)
        }
        // Homebrew links a formula under its name and its aliases, and some formulas link into Applications.
        for (link, target) in [
            ("opt/tool", "Cellar/tool/1.0"), ("opt/tool@1", "Cellar/tool/1.0"),
            ("Applications/Tool.app", "Cellar/tool/1.0/Tool.app"), ("Links/A.app", "Applications/A.app"),
        ] {
            try fm.createSymbolicLink(at: root.appending(path: link), withDestinationURL: root.appending(path: target))
        }
        // 別のファイルでも、Bundle ID が同じなら同じアプリ
        for (path, id) in [
            ("Applications/A.app/Contents", "a"), ("opt/copy/A.app/Contents", "a"), ("opt/py@1/IDLE.app/Contents", "idle"),
            ("opt/py@2/IDLE.app/Contents", "idle"),
        ] {
            let folder = root.appending(path: path)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try PropertyListSerialization.data(
                fromPropertyList: ["CFBundleIdentifier": id], format: .xml, options: 0
            ).write(to: folder.appending(path: "Info.plist"))
        }
        func names(_ roots: [String]) -> [String] {
            findApps(in: roots.map { root.path + "/" + $0 }, homebrew: [root.path + "/opt", root.path + "/missing"])
                .map { $0.path.components(separatedBy: root.lastPathComponent + "/")[1] }.sorted()
        }
        XCTAssertEqual(names([]), ["opt/copy/A.app", "opt/py@1/IDLE.app", "opt/tool/Tool.app"])
        // キーや設定はパスで保存されるので、通常のフォルダではリンクも実体も残す
        XCTAssertEqual(
            names(["Applications", "Links"]),
            ["Applications/A.app", "Applications/Tool.app", "Applications/Utilities/B.app", "Links/A.app", "opt/py@1/IDLE.app"])

        // Spotlight が持つ別名でも見つかり、未翻訳の仮の名前は候補にならない
        let launcher = Launcher()
        await launcher.refresh()
        XCTAssertEqual(
            launcher.search("ical", commands: [], value: .none).first?.id, "/System/Applications/Calendar.app")
        XCTAssertFalse(launcher.apps.contains { $0.info.aliases.contains { $0.hasPrefix("ALTERNATE_NAME") } })
    }

    @MainActor func testWebSearch() throws {
        let launcher = Launcher()
        let commands = [Descriptor("local", "Capture Area", "viewfinder")]
        func search(_ term: String) -> [Candidate] {
            launcher.search(term, commands: commands, value: .none)
        }
        XCTAssertEqual(search("  ").map(\.id), ["local"])
        XCTAssertEqual(search("capture").map(\.id), ["local", "web.google"])
        launcher.disabled = ["local"]
        XCTAssertTrue(search("").isEmpty)
        XCTAssertEqual(search("capture").map(\.id), ["web.google"])
        launcher.disabled = []
        let chrome = Descriptor("chrome", "Google Chrome", "app")
        XCTAssertEqual(launcher.search("google chrome", commands: [chrome], value: .none).map(\.id),
                       ["chrome", "web.google"])
        let snap = Descriptor("window.left", "Left Half", "rectangle.lefthalf.filled", group: "Window")
        XCTAssertTrue(launcher.search(" ", commands: [snap], value: .none).isEmpty)
        XCTAssertEqual(launcher.search("left", commands: [snap], value: .none).first?.id, "window.left")
        let letters = Descriptor("letters", "Letters", "app")
        XCTAssertEqual(launcher.search("le", commands: [snap, letters], value: .none).first?.id, "letters")
        XCTAssertEqual(launcher.search("left half", commands: [letters, snap], value: .none).first?.id, "window.left")
        XCTAssertEqual(search("g capture").map(\.id), ["web.google"])
        XCTAssertEqual(search("ddg test").first?.id, "web.duckduckgo")
        launcher.preferences.engine = .duckduckgo
        launcher.preferences.mode = .fallback
        XCTAssertEqual(search("capture").map(\.id), ["local"])
        XCTAssertEqual(search("weather").first?.id, "web.duckduckgo")
        launcher.preferences.mode = .keyword
        launcher.preferences.keywords["Google"] = "gg"
        XCTAssertTrue(search("g weather").isEmpty)
        XCTAssertEqual(search("gg weather").first?.id, "web.google")
        let open = Descriptor("quicklink.open", "Git", "link", input: .text, visible: false)
        let link = Candidate(open, value: .text("https://a.example"), id: "link")
        launcher.preferences = SearchPreferences()
        XCTAssertTrue(launcher.search("", commands: [], value: .none, links: [link]).isEmpty)
        XCTAssertEqual(launcher.search("git", commands: [], value: .none, links: [link]).map(\.id), ["link", "web.google"])
        // A keyword replaces the default Web search. A name doesn't.
        XCTAssertEqual(launcher.search("gh foo", commands: [], value: .none, keyword: link).map(\.id), ["link"])
        XCTAssertEqual(
            launcher.search("git foo", commands: [], value: .none, named: [link]).map(\.id), ["link", "web.google"])
        XCTAssertEqual(launcher.search("g foo", commands: [], value: .none, keyword: link).map(\.id), ["web.google"])
        launcher.preferences.mode = .fallback
        XCTAssertEqual(
            launcher.search("git foo", commands: [], value: .none, named: [link]).map(\.id), ["link", "web.google"])
        XCTAssertEqual(
            launcher.search("google maps foo", commands: [], value: .none, named: [link]).map(\.id), ["link", "web.google"])
        // An answer that arrives later takes the untouched selection, but not one the user moved.
        let web = Candidate(open, id: "web"), other = Candidate(open, id: "other")
        XCTAssertEqual(Palette.selection(0, on: "web", in: [link, web]), 0)
        XCTAssertEqual(Palette.selection(0, on: "web", in: [link, web], scoped: true), 1)
        XCTAssertEqual(Palette.selection(0, on: "web", in: [link], scoped: true), -1)
        XCTAssertEqual(Palette.selection(1, on: "other", in: [link, web, other]), 2)
        launcher.preferences.mode = .off
        XCTAssertEqual(launcher.search("g foo", commands: [], value: .none, keyword: link).map(\.id), ["link"])
        launcher.preferences.mode = .always
        let item = try XCTUnwrap(search("YT  日本語 C++ & #1 ").first)
        XCTAssertEqual(item.id, "web.youtube")
        launcher.preferences.mode = .off
        XCTAssertTrue(search("yt weather").isEmpty)
        guard case .text(let term) = item.value else { return XCTFail() }
        XCTAssertEqual(term, "日本語 C++ & #1")
        let url = try XCTUnwrap(WebSearch.google.url(for: term))
        XCTAssertTrue(url.absoluteString.contains("C%2B%2B"))
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
                       [URLQueryItem(name: "q", value: term)])
    }

    @MainActor func testAppleShortcuts() async throws {
        let id = "8AB3CAC1-6A19-499B-941D-CB7D4CBDE2A1"
        let other = "6357CBB0-5EE3-4BF8-8FF1-A6A61AC24B4F"
        let output = "画像を縮小 (50%) (\(id))\nbroken\nLeft (\(other))\n"
        let parsed = AppleShortcut.parse(output)
        XCTAssertEqual(parsed.map(\.name), ["画像を縮小 (50%)", "Left"])
        XCTAssertEqual(parsed.map(\.id.uuidString), [id, other])
        XCTAssertEqual(shortcutError("Error: Not found\n"), .message("Not found"))
        XCTAssertEqual(shortcutError(""), .message("Couldn’t run the shortcut."))

        let source = ShortcutSource(output)
        let library = AppleShortcutLibrary { try await source.list() }
        var changes = 0
        library.changed = { changes += 1 }
        async let first: Void = library.refresh()
        async let second: Void = library.refresh()
        _ = await (first, second)
        let calls = await source.calls
        XCTAssertEqual(calls, 1)
        await library.refresh()
        await source.set(nil)
        await library.refresh()
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(library.candidates.map(\.id), ["shortcut:" + id, "shortcut:" + other])
        XCTAssertTrue(library.candidates.allSatisfy(\.allowsShortcut))

        let launcher = Launcher()
        launcher.preferences.mode = .off
        func search(_ query: String) -> [String] {
            launcher.search(
                query, commands: [Descriptor("app", "Leftovers", "")], value: .none, links: library.candidates
            ).map(\.id)
        }
        XCTAssertEqual(search(""), ["app"])
        XCTAssertEqual(search("lef"), ["app", "shortcut:" + other])
        launcher.disabled = ["shortcut:" + other]
        XCTAssertEqual(search("lef"), ["app"])
    }
}

private actor ShortcutSource {
    private var output: String?
    private(set) var calls = 0
    init(_ output: String) { self.output = output }

    func set(_ output: String?) { self.output = output }

    func list() async throws -> String {
        calls += 1
        try await Task.sleep(for: .milliseconds(10))
        guard let output else { throw Failure.invalid }
        return output
    }
}
