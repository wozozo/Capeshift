import AppKit
import CommandAPI
import Network
import XCTest

@testable import BrowserPages
@testable import Browsers
@testable import Capture
@testable import Clipboard
@testable import Input

final class BrowserTests: XCTestCase {
    @MainActor func testBrowserPages() async throws {
        @Sendable @MainActor func expect(
            _ message: String, _ pages: BrowserPages, in app: String? = nil, line: UInt = #line
        ) async {
            do {
                _ = try await pages.readPage(in: app)
                XCTFail("Expected an error", line: line)
            } catch { XCTAssertEqual(error as? Failure, .message(message), line: line) }
        }
        func until(line: UInt = #line, _ done: () -> Bool) async throws {
            for _ in 0..<300 where !done() { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(done(), line: line)
        }
        var saved = [PagePreferences]()
        let pages = BrowserPages(PagePreferences(), port: 0, limit: .milliseconds(300)) { saved.append($0) }
        XCTAssertEqual(pages.status, .off)
        var on = PagePreferences()
        on.enabled = true
        try pages.update(on)
        XCTAssertEqual(saved, [on])
        try await until { pages.port != nil }
        XCTAssertEqual(pages.status, .waiting)
        await expect("Raycast Companion isn’t connected. Install it, or switch tabs in your browser once.", pages)

        let port = try XCTUnwrap(pages.port)
        func connect(_ origin: String?) throws -> URLSessionWebSocketTask {
            var request = URLRequest(url: try XCTUnwrap(URL(string: "ws://127.0.0.1:\(port)")))
            request.setValue(origin, forHTTPHeaderField: "Origin")
            request.timeoutInterval = 3
            let task = URLSession.shared.webSocketTask(with: request)
            task.resume()
            return task
        }
        func receive(_ task: URLSessionWebSocketTask) async throws -> NSDictionary {
            guard case .string(let text) = try await task.receive() else { throw Failure.invalid }
            return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? NSDictionary)
        }
        // Web ページや、ほかの拡張からの接続は受け付けない
        for origin in ["https://example.com", "https://safari-web-extension.example.com", "chrome-extension://other", nil] {
            let stranger = try connect(origin)
            do {
                _ = try await stranger.receive()
                XCTFail("Accepted \(origin ?? "no origin")")
            } catch {}
        }
        XCTAssertEqual(pages.status, .waiting)

        let companion = "chrome-extension://fgacdjnoljjfikkadhogeofgjoglooma"
        let work = try connect(companion)
        try await work.send(.string(#"{"jsonrpc":"2.0","id":1,"method":"whoami","params":{}}"#))
        var answer = try await receive(work)
        XCTAssertEqual(answer, ["jsonrpc": "2.0", "id": 1, "result": NSDictionary()])
        try await work.send(.string(#"{"jsonrpc":"2.0","id":"p","method":"ping"}"#))
        answer = try await receive(work)
        XCTAssertEqual(answer, ["jsonrpc": "2.0", "id": "p", "result": ["message": "pong"]])
        try await work.send(.string(#"{"jsonrpc":"2.0","id":2,"method":"other"}"#))
        answer = try await receive(work)
        XCTAssertEqual((answer["error"] as? NSDictionary)?["code"] as? Int, -32601)
        XCTAssertEqual(pages.status, .connected)

        /// Answers the next request with `body`, and returns the request.
        func reply(_ task: URLSessionWebSocketTask, _ body: String) async throws -> NSDictionary {
            let request = try await receive(task)
            let id = try XCTUnwrap(request["id"] as? String)
            try await task.send(.string(#"{"jsonrpc":"2.0","id":"\#(id)",\#(body)}"#))
            return request
        }
        async let first = pages.readPage(in: "com.google.Chrome")
        let request = try await reply(work, ##""result":{"content":"# 題名\n本文","tabId":1}"##)
        let content = try await first
        XCTAssertEqual(content, "# 題名\n本文")
        XCTAssertEqual(request["method"] as? String, "getTab")
        XCTAssertEqual(request["params"] as? NSDictionary, ["fields": ["content"], "format": "markdown"])
        for (body, message) in [
            (##""error":{"code":1,"message":"Cannot access a chrome:// URL"}"##, "Cannot access a chrome:// URL"),
            (##""result":{"content":" "}"##, "This page has no text to read."),
        ] {
            async let failed: Void = expect(message, pages)
            _ = try await reply(work, body)
            await failed
        }
        await expect("The browser took too long to read the page.", pages)
        _ = try await receive(work)

        // プロファイルごとに接続が分かれる。最後に使ったものを選ぶ
        let home = try connect(companion)
        try await home.send(.string(#"{"jsonrpc":"2.0","id":1,"method":"whoami"}"#))
        _ = try await receive(home)
        await expect("Switch tabs once in the browser you want to read.", pages)
        try await home.send(.string(#"{"jsonrpc":"2.0","method":"browserDidFocus"}"#))
        try await home.send(.string(#"{"jsonrpc":"2.0","id":2,"method":"ping"}"#))
        _ = try await receive(home)
        async let second = pages.readPage(in: nil)
        _ = try await reply(home, ##""result":{"content":"home"}"##)
        let chosen = try await second
        XCTAssertEqual(chosen, "home")
        // 前面のブラウザだけを読み、つながっていなければ、ほかのブラウザで代用しない
        await expect(
            "Raycast Companion isn’t connected in Safari. Install it, or switch tabs there once.", pages, in: "com.apple.Safari")
        let safari = try connect("safari-web-extension://c1e76140-361d-4038-8c04-db585beb2df0")
        try await safari.send(.string(#"{"jsonrpc":"2.0","id":1,"method":"whoami"}"#))
        _ = try await receive(safari)
        async let third = pages.readPage(in: "com.apple.Safari")
        _ = try await reply(safari, ##""result":{"content":"safari"}"##)
        async let fourth = pages.readPage(in: "com.google.Chrome")
        _ = try await reply(home, ##""result":{"content":"chrome"}"##)
        let both = try await [third, fourth]
        XCTAssertEqual(both, ["safari", "chrome"])
        // 読み取り中に切れたら、時間切れを待たずに知らせる
        async let lost: Void = expect("The browser disconnected.", pages)
        _ = try await receive(home)
        home.cancel(with: .goingAway, reason: nil)
        await lost

        // 最後に使ったプロファイルがつなぎ直しても、別のプロファイルを代わりに読まない
        try await work.send(.string(#"{"jsonrpc":"2.0","method":"browserDidFocus"}"#))
        try await work.send(.string(#"{"jsonrpc":"2.0","id":3,"method":"ping"}"#))
        _ = try await receive(work)
        let newest = try connect(companion)
        try await newest.send(.string(#"{"jsonrpc":"2.0","method":"browserDidFocus"}"#))
        try await newest.send(.string(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#))
        _ = try await receive(newest)
        async let gone: Void = expect("The browser disconnected.", pages, in: "com.google.Chrome")
        _ = try await receive(newest)
        newest.cancel(with: .goingAway, reason: nil)
        await gone
        let back = try connect(companion)
        try await back.send(.string(#"{"jsonrpc":"2.0","id":1,"method":"whoami"}"#))
        _ = try await receive(back)
        for app in ["com.google.Chrome", nil] {
            await expect("Switch tabs once in the browser you want to read.", pages, in: app)
        }
        // 接続の途中で止まった相手も、オフにしたら切る
        let silent = NWConnection(host: "127.0.0.1", port: try XCTUnwrap(NWEndpoint.Port(rawValue: port)), using: .tcp)
        let closed = expectation(description: "closed")
        silent.start(queue: .main)
        silent.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in closed.fulfill() }
        try await Task.sleep(for: .milliseconds(100))

        let other = BrowserPages(on, port: port) { _ in }
        try await until { other.status == .failed("Another app is using port \(port).") }
        try pages.update(PagePreferences())
        XCTAssertEqual(pages.status, .off)
        await fulfillment(of: [closed], timeout: 2)
        do {
            _ = try await work.receive()
            XCTFail("Still connected")
        } catch {}
        other.retry()
        try await until { other.port == port }
        try other.update(PagePreferences())
        let unreadable = BrowserPages(nil, issue: "Unreadable") { _ in XCTFail("Overwrote a file that could not be read") }
        XCTAssertThrowsError(try unreadable.update(on)) { XCTAssertEqual($0 as? Failure, .message("Unreadable")) }
        XCTAssertEqual(unreadable.status, .off)
    }

    func testBrowserRules() throws {
        func matches(_ kind: URLCondition.Kind, _ pattern: String, _ url: String) -> Bool {
            URLCondition(kind: kind, pattern: pattern).matches(URL(string: url)!)
        }
        XCTAssertTrue(matches(.domain, "example.com", "http://App.Example.com:8080/x"))
        XCTAssertTrue(matches(.domain, "https://example.com/", "https://example.com"))
        for url in ["https://notexample.com", "https://example.com.evil.test", "https://evil.test/example.com",
                    "https://example.com@evil.test"] {
            XCTAssertFalse(matches(.domain, "example.com", url), url)
            XCTAssertFalse(matches(.prefix, "example.com", url), url)
        }
        XCTAssertTrue(matches(.prefix, "example.com/team", "https://www.example.com/team-a?x=1"))
        XCTAssertTrue(matches(.prefix, "https://www.example.com/", "http://example.com"))
        XCTAssertFalse(matches(.prefix, "example.com/team", "https://example.com/Team"))
        XCTAssertFalse(matches(.prefix, "example.com/team", "https://app.example.com/team"))
        XCTAssertTrue(matches(.contains, "TEAM", "https://example.com/my-team?id=1"))
        XCTAssertTrue(matches(.contains, "https://example.com/a", "http://example.com/a/b"))
        XCTAssertFalse(matches(.contains, "https", "https://example.com"))
        XCTAssertTrue(matches(.contains, "チーム", "https://example.com/%E3%83%81%E3%83%BC%E3%83%A0"))
        XCTAssertTrue(matches(.contains, "%E3%83%81", "https://example.com/%E3%83%81"))
        XCTAssertTrue(matches(.domain, "*.example.com", "https://app.example.com"))
        XCTAssertTrue(matches(.prefix, "example.com./チーム", "https://example.com/%e3%83%81%E3%83%bc%e3%83%a0/1"))
        XCTAssertFalse(URLCondition(kind: .domain, pattern: "ftp://example.com").isValid)
        XCTAssertTrue(matches(.domain, ".example.com", "https://app.example.com"))
        XCTAssertFalse(URLCondition(kind: .prefix, pattern: "*.example.com/a").isValid)
        for kind in URLCondition.Kind.allCases { XCTAssertFalse(URLCondition(kind: kind, pattern: " ").isValid) }
        XCTAssertFalse(URLCondition(kind: .domain, pattern: "/path").isValid)

        let slack = "com.tinyspeck.slackmacgap"
        let work = Destination.profile("Profile 1")
        let domain = URLCondition(kind: .domain, pattern: "example.com")
        XCTAssertFalse(BrowserRule(destination: work).isValid)
        XCTAssertTrue(BrowserRule(destination: work, sources: [slack]).isValid)
        var preferences = BrowserPreferences()
        preferences.fallback = .profile("Default")
        preferences.rules = [
            BrowserRule(enabled: false, destination: .prompt, conditions: [domain]),
            BrowserRule(destination: work, conditions: [domain], sources: [slack]),
            BrowserRule(destination: .app("b"), conditions: [domain]),
            BrowserRule(destination: .app("c"), sources: [slack]),
        ]
        func route(_ url: String, _ source: String?, choosing: Bool = false) -> Destination {
            preferences.destination(for: URL(string: url)!, source: source, choosing: choosing)
        }
        XCTAssertEqual(route("https://example.com", slack), work)
        XCTAssertEqual(route("https://example.com", nil), .app("b"))
        XCTAssertEqual(route("https://other.test", slack), .app("c"))
        XCTAssertEqual(route("https://other.test", nil), .profile("Default"))
        XCTAssertEqual(route("https://example.com", slack, choosing: true), .prompt)

        preferences.profiles = [ChromeProfile(directory: "Default", name: "Personal")]
        XCTAssertEqual(preferences.attempts(work), [.profile("Default"), .safari])
        XCTAssertEqual(preferences.attempts(.safari), [.safari, .profile("Default")])
        preferences.fallback = .prompt
        XCTAssertEqual(preferences.attempts(.app("b")), [.app("b"), .safari])

        let state = #"{"profile":{"info_cache":{"Profile 10":{"name":"C"},"Profile 2":{"name":"B"},"Default":{"name":"A"}}}}"#
        XCTAssertEqual(try ChromeProfiles.parse(Data(state.utf8)).map(\.directory), ["Default", "Profile 2", "Profile 10"])
        // Chrome と同じく、写真を選んだか、アイコンを選んでいないプロファイルだけに写真を使う。
        let pictures = #"{"profile":{"info_cache":{"1":{"name":"A","gaia_picture_file_name":"a.png","use_gaia_picture":true},"2":{"name":"B","gaia_picture_file_name":"b.png","is_using_default_avatar":true},"3":{"name":"C","gaia_picture_file_name":"c.png","is_using_default_avatar":false},"4":{"name":"D","gaia_picture_file_name":"","use_gaia_picture":true}}}}"#
        XCTAssertEqual(
            try ChromeProfiles.parse(Data(pictures.utf8)) { Data($0.utf8) }.map { $0.picture.map { String(decoding: $0, as: UTF8.self) } },
            ["1/a.png", "2/b.png", nil, nil])
        XCTAssertThrowsError(try ChromeProfiles.parse(Data("{}".utf8))) {
            XCTAssertEqual($0 as? ChromeProfiles.Problem, .unreadable)
        }

        var selection = PromptSelection(destinations: [.safari, .app("b"), .app("c")])
        XCTAssertNil(selection.press(keyCode: 123, characters: nil, command: false))
        XCTAssertEqual(selection.index, 0)
        XCTAssertNil(selection.press(keyCode: 124, characters: nil, command: false))
        XCTAssertNil(selection.press(keyCode: 119, characters: nil, command: false))  // Fn + →
        XCTAssertEqual(selection.index, 2)
        XCTAssertNil(selection.press(keyCode: 115, characters: nil, command: false))  // Fn + ←
        XCTAssertEqual(selection.press(keyCode: 36, characters: "\r", command: false), .open(.app("b")))
        XCTAssertEqual(selection.press(keyCode: 76, characters: "\u{3}", command: false), .open(.app("b")))  // Fn + Return
        XCTAssertEqual(selection.press(keyCode: 20, characters: "3", command: false), .open(.app("c")))
        XCTAssertNil(selection.press(keyCode: 21, characters: "4", command: false))
        XCTAssertEqual(selection.press(keyCode: 8, characters: "c", command: true), .copy)
        XCTAssertEqual(selection.press(keyCode: 53, characters: nil, command: false), .cancel)
        XCTAssertEqual(PromptSelection.columns(2, in: 50), 1)
        let area = CGRect(x: -1000, y: 0, width: 1000, height: 600)
        let size = CGSize(width: 300, height: 100)
        XCTAssertEqual(PromptSelection.frame(size: size, pointer: CGPoint(x: -500, y: 300), in: area),
            CGRect(x: -650, y: 250, width: 300, height: 100))
        XCTAssertEqual(PromptSelection.frame(size: size, pointer: CGPoint(x: -5, y: 2), in: area),
            CGRect(x: -300, y: 0, width: 300, height: 100))
    }

    @MainActor func testBrowserRouting() async {
        let work = Destination.profile("Profile 1"), personal = Destination.profile("Default")
        var preferences = BrowserPreferences()
        preferences.fallback = personal
        preferences.shown = [.safari, work]
        preferences.profiles = [.init(directory: "Default", name: "Personal"), .init(directory: "Profile 1", name: "Work")]
        preferences.rules = [
            BrowserRule(destination: work, conditions: [.init(kind: .domain, pattern: "example.com")]),
            BrowserRule(destination: .prompt, conditions: [.init(kind: .domain, pattern: "ask.test")]),
        ]
        let router = BrowserRouter(preferences) { _ in }
        let links = ["https://example.com", "https://ask.test/1", "https://ask.test/2", "https://other.test", "file:///tmp/a"]
            .map { URL(string: $0)! }
        var opened = [String](), notices = [String](), asked = [[Destination]](), copied = [String]()
        var broken = Set<Destination>()
        var answers = [PromptResult.open(.safari), .copy, .cancel]
        router.notice = { notices.append($0) }
        router.options = { _ in [.safari, personal, work].map { .init(destination: $0, name: "\($0)", badge: nil, app: URL(filePath: "/")) } }
        router.ask = { asked.append($0.map(\.destination)); return answers.removeFirst() }
        router.copy = { copied.append($0) }
        router.open = { urls, destination in
            if broken.contains(destination) { throw Failure.invalid }
            opened += urls.map { "\($0.host()!) \(destination)" }
        }
        // macOS は 1 回の操作でも URL を 1 件ずつ渡す。その分はまとめて尋ね、別のアプリからのリンクは順番を待つ。
        for link in links { router.receive([link], source: nil, choosing: false) }
        router.receive([links[1]], source: "mail", choosing: false)
        await router.receive([links[0]], source: nil, choosing: true).value
        XCTAssertEqual(asked, Array(repeating: [.safari, work], count: 3))
        XCTAssertEqual(opened.sorted(), [
            "ask.test \(Destination.safari)", "ask.test \(Destination.safari)", "example.com \(work)", "other.test \(personal)",
        ].sorted())
        XCTAssertEqual(copied, ["https://ask.test/1"])
        XCTAssertEqual(notices, [])

        opened = []
        broken = [work, personal]
        await router.receive([links[0]], source: nil, choosing: false).value
        XCTAssertEqual(opened, ["example.com \(Destination.safari)"])
        XCTAssertEqual(notices.count, 1)

        broken = []
        opened = []
        router.refreshProfiles { throw ChromeProfiles.Problem.blocked }
        XCTAssertEqual(router.problem, .blocked)
        XCTAssertEqual(router.preferences.profiles.count, 2)
        router.refreshProfiles { [.init(directory: "Default", name: "Renamed")] }
        XCTAssertNil(router.problem)
        XCTAssertEqual(router.preferences.profiles.map(\.name), ["Renamed"])
        await router.receive([links[0]], source: nil, choosing: false).value
        XCTAssertEqual(opened, ["example.com \(personal)"])
        XCTAssertEqual(notices.count, 2)

        // 選択を待つ間に間隔を空けて届いたリンクは、同じアプリからでも別々に尋ねる。
        var pending = 3
        router.ask = { _ in
            pending -= 1
            try? await Task.sleep(for: .milliseconds(250))
            return .cancel
        }
        router.receive([links[1]], source: nil, choosing: false)
        try? await Task.sleep(for: .milliseconds(80))
        router.receive([links[1]], source: nil, choosing: false)
        try? await Task.sleep(for: .milliseconds(80))
        await router.receive([links[2]], source: nil, choosing: false).value
        XCTAssertEqual(pending, 0)

        // 出せる項目がなければ、使えるものをすべて出す。
        asked = []
        preferences.shown = [.profile("Gone")]
        XCTAssertNoThrow(try router.update(preferences))
        router.ask = { asked.append($0.map(\.destination)); return .cancel }
        await router.receive([links[1]], source: nil, choosing: false).value
        XCTAssertEqual(asked, [[.safari, personal, work]])

        router.refreshProfiles { throw ChromeProfiles.Problem.missing }
        XCTAssertEqual(router.problem, .missing)
        XCTAssertEqual(router.preferences.profiles, [])
    }
}
