import AppKit
import Carbon
import CommandAPI
import XCTest

@testable import AppShell
@testable import Assistant
@testable import Capture
@testable import Clipboard
@testable import Input

@MainActor final class AssistantTests: XCTestCase {
    private let context = Invocation(display: 1, frontPID: nil)

    private let done = #"data: {"choices":[{"finish_reason":null,"delta":{"role":"assistant"}}]}"# + "\n: comment\n"
            + delta("こん") + delta(#"にちは\n"#, #""stop""#) + #"data: {"choices":[],"usage":{}}"# + "\ndata: [DONE]"

    private let article = " " + String(repeating: "あ", count: 49_999)
    private let catalogBody = #"""
        {"data":[
         {"id":"a","name":"A","type":"chat","capabilities":{"tools":{"supported":true},"reasoning":{"effort":["low","high"]}},"go":{"training":false,"zdr":true},"limit":{"context":1050000,"input":922000}},
         {"id":"b","name":"B","type":"chat","capabilities":{"reasoning":{"supported":true}},"limit":{"context":1000000}},
         {"id":"broken"},
         {"id":"e","name":"E","type":"embedding"}]}
        """#

    private var sent = [URLRequest]()
    private var key: String? = "k"
    private lazy var assistant = makeAssistant { [unowned self] in
        sent.append($0)
        return (lines(done), 200)
    }

    private func makeAssistant(
        save: @escaping (AssistantPreferences) throws -> Void = { _ in },
        send: @escaping (URLRequest) async throws -> (AsyncThrowingStream<String, Error>, Int)
    ) -> Assistant {
        Assistant(
            AssistantPreferences(), issue: nil, key: APIKey(read: { self.key }, write: { self.key = $0 }), send: send, save: save)
    }

    /// The JSON of the last request.
    private func lastBody() throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(sent.last?.httpBody)) as? [String: Any])
    }

    func testPromptsAndRequests() async throws {
        for (languages, expected) in [
            (["ja-JP", "en-JP"], "If the text is mainly in Japanese, translate it into English. Otherwise, translate it into Japanese."),
            (["en-US", "en-GB", "fr-FR"], "If the text is mainly in English, translate it into French. Otherwise, translate it into English."),
            (["zh-Hant-TW"], "Otherwise, translate it into Chinese, Traditional."),
            (["en-US"], "Translate the text into English."),
        ] { XCTAssertTrue(translationPrompt(languages: languages).contains(expected), expected) }
        for (languages, expected) in [(["ja-JP", "en-JP"], "in Japanese"), ([], "in English")] {
            XCTAssertTrue(summaryPrompt(languages: languages).contains(expected), expected)
        }

        let limit = String(repeating: "あ", count: 10_000)
        // 選択部分を置き換えても、前後の空白と改行が残る
        for (text, expected) in [(" secret\n", " こんにちは\n"), (limit, "こんにちは")] {
            let answer = try await assistant.translate(text)
            XCTAssertEqual(answer.text, expected)
            XCTAssertEqual(
                answer,
                AssistantAnswer(
                    text: expected, command: "Translate Selection", request: "Translate this text.", source: text,
                    model: .standard))
        }
        sent.removeLast()
        var partial = [String]()
        let streamed = try await assistant.translate(" secret\n") { partial.append($0) }
        XCTAssertEqual(streamed.text, " こんにちは\n")
        XCTAssertEqual(partial, ["こん", "こんにちは\n"])
        for (body, status, message) in [
            (delta("こん", #""length""#), 200, "The answer was cut off."),
            (delta("こん"), 200, "The answer was cut off."),
            (delta("こん") + #"data: {"error":{"message":"Overloaded."}}"#, 200, "Overloaded."),
            (#"{"error":{"message":"Invalid credential"}}"#, 401, "Check your OpenCode Go API key in Settings."),
            ("{\"error\":\n{\"message\":\"Limit reached.\"}}", 429, "Limit reached."),
            ("<html>", 502, "OpenCode Go didn’t return an answer."),
            (delta(" ", #""stop""#), 200, "OpenCode Go didn’t return an answer."),
            // 読めない部分を飛ばすと、抜けた文章が完成したように見える
            (delta("こん") + "data: {\"choices\n" + delta("は", #""stop""#), 200, "OpenCode Go sent an answer that can’t be read."),
        ] {
            do {
                _ = try await makeAssistant(send: { _ in (lines(body), status) }).translate("x")
                XCTFail(message)
            } catch { XCTAssertEqual(error as? Failure, .message(message)) }
        }
        // JSON の中の U+2028 と U+0085 は行の区切りではない
        let bytes = AsyncStream<UInt8> { stream in
            for byte in "data: a\u{2028}b\u{85}c\r\n\r\nlast".utf8 { stream.yield(byte) }
            stream.finish()
        }
        var split = [String]()
        for try await line in Assistant.lines(of: bytes) { split.append(line) }
        XCTAssertEqual(split, ["data: a\u{2028}b\u{85}c", "", "last"])
        XCTAssertEqual(sent[0].url?.absoluteString, "https://opencode.ai/inference/go/openai/v1/chat/completions")
        XCTAssertEqual(sent[0].value(forHTTPHeaderField: "Authorization"), "Bearer k")
        XCTAssertTrue(try XCTUnwrap(sent[0].value(forHTTPHeaderField: "User-Agent")).hasPrefix("Capeshift/"))
        let sessions = Set(sent.compactMap { $0.value(forHTTPHeaderField: "x-opencode-session") })
        XCTAssertEqual(sessions.count, 2)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(sent[0].httpBody)) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "muse-ember-1.1")
        XCTAssertEqual(body["reasoning_effort"] as? String, "minimal")
        XCTAssertEqual(body["stream"] as? Bool, true)
        XCTAssertNil(body["tools"])  // 翻訳や要約にはツールを渡さない
        let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
        XCTAssertEqual(messages.map { $0["role"] }, ["system", "user"])
        XCTAssertEqual(messages[1]["content"], " secret\n")
        XCTAssertFalse(try XCTUnwrap(messages[0]["content"]).contains("secret"))

        // 要約は翻訳より長い文章を受け取り、前後の空白を残さない
        let summary = try await assistant.summarize(article)
        XCTAssertEqual(summary.text, "こんにちは")
        XCTAssertEqual(summary.request, "Summarize this text.")
        let summaryBody = try XCTUnwrap(sent.removeLast().httpBody.map { String(decoding: $0, as: UTF8.self) })
        XCTAssertTrue(summaryBody.contains("You summarize text."))
        do {
            _ = try await assistant.summarize(article + "あ")
            XCTFail("Expected an error")
        } catch { XCTAssertEqual(error as? Failure, .message("Select up to 50,000 characters.")) }
        // 長いページは断らず、先頭だけを要約したと示す
        for (page, expected) in [("短い", "こんにちは"), (String(repeating: "あ", count: 100_001), "こんにちは\n\n(First 100,000 characters only)")] {
            let summary = try await assistant.summarizePage(page)
            XCTAssertEqual(summary.text, expected)
            XCTAssertEqual(summary.command, "Summarize Page")
            XCTAssertEqual(summary.request, "Summarize this web page.")
            XCTAssertEqual(summary.source, String(page.prefix(100_000)))
        }
        XCTAssertEqual(
            try sent.suffix(2).map { request -> Int? in
                let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any]
                return (body?["messages"] as? [[String: String]])?.last?["content"]?.count
            }, [2, 100_000])
        sent.removeLast(2)
        // 字幕がない動画と、字幕という見出しがあるだけのページは送らない
        for page in ["# 題名\n\n説明 0:01", "# Transcript\n\n**a**", "# 題名\n\n## Transcript\n\n**0:01** a", "# 題名\n\n## Transcript\n\n**0:01** · \n"] {
            do {
                _ = try await assistant.summarizeVideo(page)
                XCTFail("Expected an error")
            } catch {
                XCTAssertEqual(
                    error as? Failure, .message("No transcript found. Open a YouTube video that has captions."))
            }
        }
        XCTAssertEqual(sent.count, 2)
        for chapter in ["", "### 章\n\n"] {
            let summary = try await assistant.summarizeVideo("# 題名\n\n説明\n\n## Transcript\n\n\(chapter)**0:01** · こんにちは")
            XCTAssertEqual(summary.text, "こんにちは")
            XCTAssertEqual(summary.request, "Summarize this YouTube video from its transcript.")
            let body = String(decoding: try XCTUnwrap(sent.removeLast().httpBody), as: UTF8.self)
            XCTAssertTrue(body.contains("You summarize YouTube videos"))
        }

        key = nil
        for (text, message) in [
            (" \n", "Select some text first."), (limit + "あ", "Select up to 10,000 characters."),
            ("x", "Enter your OpenCode Go API key in Settings."),
        ] {
            do {
                _ = try await assistant.translate(text)
                XCTFail(message)
            } catch { XCTAssertEqual(error as? Failure, .message(message)) }
        }
        XCTAssertEqual(sent.count, 2)
        try assistant.setKey(" new\n")
        XCTAssertEqual(key, "new")
        XCTAssertThrowsError(try assistant.setKey(" "))
        XCTAssertEqual(key, "new")

        for (error, expected) in [
            (URLError(.timedOut), "The answer took too long." as String?), (URLError(.cancelled), nil),
        ] {
            do {
                _ = try await makeAssistant(send: { _ in throw error }).translate("x")
                XCTFail("Expected an error")
            } catch {
                if let expected { XCTAssertEqual(error as? Failure, .message(expected)) } else { XCTAssertTrue(error is CancellationError) }
            }
        }
    }

    /// ファイルのキーを先に使い、キーチェーンには触れない。ほかの人が読めるファイルは使わない
    func testAPIKeyFile() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "env")
        var saved: String? = "keychain", reads = 0
        let key = APIKey.file(
            file, orElse: APIKey(read: { reads += 1; return saved }, write: { saved = $0 }))
        func write(_ text: String, permissions: Int = 0o600) throws {
            try Data(text.utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: file.path)
        }
        XCTAssertEqual(try key.read(), "keychain")
        XCTAssertFalse(key.inFile())

        reads = 0
        for text in [
            "OPENCODE_API_KEY=sk-1", "# note\r\nOTHER=x\r\n export OPENCODE_API_KEY = \"sk-1\" \r\n",
            "OPENCODE_API_KEY='sk-1'\n", "OPENCODE_API_KEY=old\nOPENCODE_API_KEY=sk-1 # note",
        ] {
            try write(text)
            XCTAssertEqual(try key.read(), "sk-1", text)
            XCTAssertTrue(key.inFile())
        }
        XCTAssertThrowsError(try key.write("new"))
        XCTAssertThrowsError(try key.write(nil))
        XCTAssertEqual(saved, "keychain")

        try write("OPENCODE_API_KEY=sk-1", permissions: 0o644)
        XCTAssertThrowsError(try key.read()) { XCTAssertTrue($0.localizedDescription.contains("chmod 600")) }
        XCTAssertTrue(key.inFile())
        XCTAssertEqual(reads, 0)

        // キーの行がなければ、これまでどおりキーチェーンを使う
        for text in ["", "OPENCODE_API_KEY=", "OPENCODE_API_KEY= # note", "#OPENCODE_API_KEY=sk-1", "MY_OPENCODE_API_KEY=sk-1"] {
            try write(text)
            XCTAssertEqual(try key.read(), "keychain", text)
            XCTAssertFalse(key.inFile())
        }
        try key.write("new")
        XCTAssertEqual(saved, "new")

        // 確かめられないファイルを、ないものとして扱わない。パイプでも、書き手を待って止まらない
        reads = 0
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: folder.path)
        XCTAssertThrowsError(try key.read())
        XCTAssertTrue(key.inFile())
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try FileManager.default.removeItem(at: file)
        XCTAssertEqual(mkfifo(file.path, 0o600), 0)
        XCTAssertThrowsError(try key.read())
        XCTAssertEqual(reads, 0)
    }

    func testWebSearch() async throws {
        // 古い設定には enabled しかない
        let old = try JSONDecoder().decode(AssistantPreferences.self, from: Data(#"{"enabled":true}"#.utf8))
        XCTAssertTrue(old.enabled)
        XCTAssertEqual(AssistantCommand.allCases.map(old.model), Array(repeating: .standard, count: 4))
        XCTAssertFalse(old.searches)

        // 検索は、設定がオンのときだけ送る
        var searchSent = [URLRequest](), searchReply: Result<(String, Int), Error> = .success(("", 200))
        let searcher = makeAssistant {
            searchSent.append($0)
            let (body, status) = try searchReply.get()
            return (lines(body), status)
        }
        func searchProblem() async throws -> ChatSearch.Problem? {
            do {
                _ = try await searcher.search("x")
                return nil
            } catch let problem as ChatSearch.Problem { return problem }
        }
        let refused = try await searchProblem()
        XCTAssertEqual(refused, .turnedOff)
        XCTAssertEqual(searchSent, [])
        var searching = searcher.preferences
        searching.searches = true
        try searcher.update(searching)
        searchReply = .success((#"{"providerID":"opencode","results":[{"url":"https://a.example","title":"A","content":"本文","time":{"published":1760054400000}},{"url":"https://b.example"}]}"#, 200))
        let found = try await searcher.search("x")
        XCTAssertEqual(found, [
            ChatSearch.Result(url: "https://a.example", title: "A", content: "本文", published: Date(timeIntervalSince1970: 1_760_054_400)),
            ChatSearch.Result(url: "https://b.example", title: nil, content: nil, published: nil),
        ])
        let search = try XCTUnwrap(searchSent.last)
        XCTAssertEqual(search.url?.absoluteString, "https://opencode.ai/console/api/websearch")
        XCTAssertEqual(search.httpMethod, "POST")
        XCTAssertEqual(search.httpBody.map { String(decoding: $0, as: UTF8.self) }, #"{"query":"x"}"#)
        XCTAssertEqual(search.value(forHTTPHeaderField: "Authorization"), "Bearer " + (key ?? ""))
        XCTAssertEqual(search.timeoutInterval, 30)
        for (reply, expected) in [
            (.success(("", 401)), .key), (.success(("", 403)), .key), (.success(("", 402)), .billing), (.success(("", 404)), .off),
            (.success(("", 451)), .region), (.success(("", 429)), .unavailable), (.success(("", 503)), .unavailable),
            (.success(("", 500)), .unavailable), (.success(("<html>", 200)), .unavailable), (.failure(URLError(.timedOut)), .unavailable),
        ] as [(Result<(String, Int), Error>, ChatSearch.Problem)] {
            searchReply = reply
            let problem = try await searchProblem()
            XCTAssertEqual(problem, expected)
            XCTAssertEqual(expected.isFinal, expected != .unavailable)
        }
        searchReply = .failure(URLError(.cancelled))
        do {
            _ = try await searchProblem()
            XCTFail("Expected an error")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual([ChatSearch.Problem.key, .billing, .off, .region, .unavailable, .turnedOff].map(\.message), [
            "The API key can’t use web search.", "OpenCode couldn’t charge for the search. Check billing in Console.",
            "Web search is off in your OpenCode workspace.", "Web search isn’t available in your region.",
            "Web search is unavailable right now.", "Web search was turned off.",
        ])
        // 使えるかを調べるときは、料金のかからない方だけに送る
        for (status, expected) in [(200, nil), (404, .off)] as [(Int, ChatSearch.Problem?)] {
            searchReply = .success(("[]", status))
            let problem = await searcher.searchProblem()
            XCTAssertEqual(problem, expected)
            XCTAssertEqual(searchSent.last?.url?.absoluteString, "https://opencode.ai/console/api/websearch/provider")
            XCTAssertEqual(searchSent.last?.httpMethod, "GET")
        }
        XCTAssertEqual(searcher.preferences, searching)
        // 検索するかどうかは、Macごとに決める
        XCTAssertTrue(try SharedAssistant(AssistantPreferences(), AICommandPreferences()).applying(to: searching).assistant.searches)
        // 長い結果は、題名とURLを残して短くする
        let pages = ["a", "b"].map { (name: String) in
            ChatSearch.Result(url: "https://\(name).example", title: name, content: String(repeating: "あ", count: 5000), published: nil)
        }
        let full = ChatSearch.text(pages, limit: 100_000), short = ChatSearch.text(pages, limit: 300)
        XCTAssertEqual(full.filter { $0 == "あ" }.count, 8000)
        XCTAssertLessThanOrEqual(short.count, 300)
        XCTAssertGreaterThan(short.filter { $0 == "あ" }.count, 100)
        for text in [full, short] {
            XCTAssertTrue(text.contains("https://a.example") && text.contains("https://b.example"))
        }
        XCTAssertEqual(ChatSearch.text([], limit: 100), "No results.")
        // 題名とURLだけで収まらなければ、入るページだけにする
        let wordy = (0..<8).map {
            ChatSearch.Result(
                url: "https://a.example/\($0)" + String(repeating: "u", count: 400), title: String(repeating: "題", count: 1000),
                content: "本文", published: nil)
        }
        let kept = ChatSearch.fitting(wordy, limit: 2000)
        XCTAssertEqual(kept.map(\.url), wordy.prefix(3).map(\.url))
        XCTAssertLessThanOrEqual(ChatSearch.text(kept, limit: 2000).count, 2000)
        XCTAssertEqual(ChatSearch.fitting(pages, limit: 300), pages)
        XCTAssertEqual(ChatSearch.fitting(pages, limit: 0), [])
    }

    func testModelsAndCommands() async throws {
        let catalog = try ModelInfo.parse(Data(catalogBody.utf8))
        XCTAssertEqual(catalog, [
            ModelInfo(id: "a", name: "A", efforts: ["low", "high"], trains: false, zdr: true, limit: 922_000, tools: true),
            ModelInfo(id: "b", name: "B", efforts: [], trains: nil, zdr: nil, limit: 1_000_000),
        ])
        XCTAssertThrowsError(try ModelInfo.parse(Data("<html>".utf8)))
        // 新しいモデルが対応しない段階は送らない
        XCTAssertEqual(catalog[0].choice(keeping: "high").effort, "high")
        XCTAssertNil(catalog[0].choice(keeping: "minimal").effort)
        XCTAssertNil(catalog[1].choice(keeping: "high").effort)

        var chosen = AssistantPreferences()
        chosen.defaultModel = ModelChoice(id: "b", name: "B", effort: "low")
        chosen.models["text.summarize"] = ModelChoice(id: "a", name: "A", effort: nil)
        XCTAssertEqual(try JSONDecoder().decode(AssistantPreferences.self, from: JSONEncoder().encode(chosen)), chosen)
        try assistant.update(chosen)
        _ = try await assistant.translate("x")
        XCTAssertEqual(try lastBody()["model"] as? String, "b")
        XCTAssertEqual(try lastBody()["reasoning_effort"] as? String, "low")
        _ = try await assistant.summarize("x")
        XCTAssertEqual(try lastBody()["model"] as? String, "a")
        XCTAssertNil(try lastBody()["reasoning_effort"])
        _ = try await assistant.summarizePage("x")
        XCTAssertEqual(try lastBody()["model"] as? String, "b")

        var reply: Result<(String, Int), Error> = .success((catalogBody, 200))
        let listing = makeAssistant { [self] in
            sent.append($0)
            let (body, status) = try reply.get()
            return (lines(body), status)
        }
        await listing.refreshModels()
        XCTAssertEqual(listing.catalog, catalog)
        XCTAssertNil(listing.catalogIssue)
        XCTAssertEqual(sent.last?.url?.absoluteString, "https://opencode.ai/inference/go/openai/v1/models")
        XCTAssertEqual(sent.last?.httpMethod, "GET")
        XCTAssertNil(sent.last?.value(forHTTPHeaderField: "Authorization"))
        // 読み直しに失敗しても、前の一覧を残す
        reply = .failure(URLError(.notConnectedToInternet))
        await listing.refreshModels()
        XCTAssertEqual(listing.catalog, catalog)
        XCTAssertNotNil(listing.catalogIssue)
        for (next, issue) in [
            (.success(("<html>", 502)), "OpenCode Go didn’t return the list of models."),
            // 設定を閉じて中断しても、エラーにはしない
            (.failure(URLError(.cancelled)), "OpenCode Go didn’t return the list of models."),
            // 使えるモデルが一つも読めないなら、形式が変わったとみなす
            (.success((#"{"data":[{"id":"a"}]}"#, 200)), "Couldn’t read the list of models."),
            (.success((catalogBody, 200)), nil),
        ] as [(Result<(String, Int), Error>, String?)] {
            reply = next
            await listing.refreshModels()
            XCTAssertEqual(listing.catalogIssue, issue)
            XCTAssertEqual(listing.catalog, catalog)
        }

        XCTAssertEqual(
            [nil, "none", "minimal", "xhigh", "new"].map(effortName), ["Auto", "None", "Minimal", "Extra High", "New"])
        XCTAssertEqual(ModelChoice.standard.summary, "Muse Ember 1.1, Minimal")
        XCTAssertEqual(ModelChoice(id: "a", name: "A", effort: nil).summary, "A, Auto")
        for (trains, zdr, note) in [
            (true, false, "The provider may keep your text and use it for training."),
            (false, true, "The provider doesn’t keep your text."),
            (false, false, "The provider may keep your text for a limited time."), (nil, nil, nil),
        ] as [(Bool?, Bool?, String?)] {
            XCTAssertEqual(retentionNote(ModelInfo(id: "a", name: "A", efforts: [], trains: trains, zdr: zdr)), note)
        }
        XCTAssertNil(retentionNote(nil))

        var fix = AICommand(
            name: "Fix", prompt: "Fix the grammar.", model: ModelChoice(id: "a", name: "A", effort: "high"), output: .replace)
        let fixed = try await assistant.run(fix, on: " secret\n")
        XCTAssertEqual(fixed.text, " こんにちは\n")  // 置き換えるときは前後の空白を保つ
        XCTAssertEqual(try lastBody()["model"] as? String, "a")
        XCTAssertEqual(try lastBody()["reasoning_effort"] as? String, "high")
        let asked = try XCTUnwrap(lastBody()["messages"] as? [[String: String]]).compactMap { $0["content"] }
        XCTAssertTrue(asked[0].hasPrefix("Fix the grammar."))
        XCTAssertFalse(asked[0].contains("secret"))
        XCTAssertEqual(asked[1], " secret\n")
        fix.model = nil
        fix.output = .show
        let shown = try await assistant.run(fix, on: " secret\n")
        XCTAssertEqual(shown.text, "こんにちは")
        XCTAssertEqual(shown.command, "Fix")
        XCTAssertEqual(shown.request, "Fix the grammar.")
        XCTAssertEqual(shown.model.id, "b")
        XCTAssertEqual(try lastBody()["model"] as? String, "b")
        do {
            _ = try await assistant.run(fix, on: article + "あ")
            XCTFail("Expected an error")
        } catch { XCTAssertEqual(error as? Failure, .message("Select up to 50,000 characters.")) }
        fix.output = .replace
        fix.input = .page
        XCTAssertEqual(fix.output, .show)  // ページには置き換える選択部分がない
        let longPage = try await assistant.run(fix, on: String(repeating: "あ", count: 100_001))
        XCTAssertEqual(longPage.text, "こんにちは\n\n(First 100,000 characters only)")
        XCTAssertEqual(try XCTUnwrap(lastBody()["messages"] as? [[String: String]]).last?["content"]?.count, 100_000)
    }

    func testAICommandLibrary() throws {
        var events = [String]()
        var refusal: String?
        func record(_ event: String) throws {
            if refusal == event { throw Failure.invalid }
            events.append(event)
        }
        let library = AICommandLibrary(
            AICommandPreferences(), remove: { id, _ in try record("remove " + id) }, save: { _ in try record("save") })
        library.changed = { events.append("changed") }
        for (name, prompt, message) in [
            (" ", "x", "Enter a name."), ("x", " \n", "Enter a prompt."),
            ("x", String(repeating: "a", count: 10_001), "Use up to 10,000 characters in the prompt."),
        ] {
            XCTAssertThrowsError(try library.put(AICommand(name: name, prompt: prompt))) {
                XCTAssertEqual($0 as? Failure, .message(message))
            }
        }
        var tidy = AICommand(name: " Tidy ", prompt: " Tidy up.\n")
        try library.put(tidy)
        XCTAssertEqual(library.preferences.commands.map(\.name), ["Tidy"])
        XCTAssertEqual(library.preferences.commands.map(\.prompt), ["Tidy up."])
        tidy.name = "Clean"
        try library.put(tidy)
        XCTAssertEqual(library.candidates.map(\.id), ["ai:\(tidy.id)"])
        XCTAssertEqual(library.candidates.map(\.info.title), ["Clean"])
        XCTAssertTrue(library.candidates.allSatisfy(\.allowsShortcut))
        XCTAssertEqual(events, ["save", "changed", "save", "changed"])
        XCTAssertEqual(try library.command(tidy.id.uuidString).name, "Clean")
        // 保存やキーの解放に失敗したら、何も変えない
        events = []
        refusal = "save"
        XCTAssertThrowsError(try library.put(AICommand(name: "New", prompt: "x")))
        refusal = "remove ai:\(tidy.id)"
        XCTAssertThrowsError(try library.remove(tidy.id))
        XCTAssertEqual(library.preferences.commands.map(\.name), ["Clean"])
        XCTAssertEqual(events, [])
        refusal = nil
        try library.remove(tidy.id)
        // キーと一緒に一度で保存する
        XCTAssertEqual(events, ["remove ai:\(tidy.id)", "changed"])
        XCTAssertThrowsError(try library.command(tidy.id.uuidString)) {
            XCTAssertEqual($0 as? Failure, .message("This AI command no longer exists."))
        }
        // 同期は自分で保存するので、保存できたときだけ値を変える
        events = []
        var synced = AICommandPreferences()
        synced.commands = [tidy]
        XCTAssertThrowsError(try library.replace(synced) { throw Failure.invalid })
        XCTAssertEqual(library.preferences.commands, [])
        try library.replace(synced) { events.append("commit") }
        XCTAssertEqual(library.preferences, synced)
        XCTAssertEqual(events, ["commit"])
        try assistant.replace(AssistantPreferences()) { events.append("commit") }
        XCTAssertEqual(assistant.preferences, AssistantPreferences())
        XCTAssertFalse(library.editing)
        // 開いただけでは編集中とみなさず、同期が届いたら新しい内容にする
        library.draft = AICommand()
        XCTAssertFalse(library.editing)
        library.draft?.prompt = "x"
        XCTAssertTrue(library.editing)
        library.draft = tidy
        XCTAssertFalse(library.editing)
        synced.commands[0].prompt = "synced"
        try library.replace(synced) {}
        XCTAssertEqual(library.draft?.prompt, "synced")
        library.draft?.prompt = "changed"
        XCTAssertTrue(library.editing)
        try library.replace(AICommandPreferences()) {}
        XCTAssertEqual(library.draft?.prompt, "changed")
        events = []
        let closed = AICommandLibrary(
            nil, issue: "Unreadable", remove: { id, _ in try record("remove " + id) }, save: { _ in try record("save") })
        XCTAssertThrowsError(try closed.put(tidy)) { XCTAssertEqual($0 as? Failure, .message("Unreadable")) }
        XCTAssertThrowsError(try closed.remove(tidy.id))
        XCTAssertThrowsError(try closed.replace(synced) { events.append("commit") })
        XCTAssertEqual(events, [])
        // 使えない内容のファイルは読めないものとして扱い、上書きしない
        let id = UUID()
        func file(_ outputs: [String]) -> Data {
            let items = outputs.map { #"{"id":"\#(id)","name":"a","prompt":"b","input":"page","output":"\#($0)"}"# }
            return Data(#"{"commands":[\#(items.joined(separator: ","))]}"#.utf8)
        }
        XCTAssertNoThrow(try JSONDecoder().decode(AICommandPreferences.self, from: file(["show"])))
        for outputs in [["replace"], ["show", "show"]] {
            XCTAssertThrowsError(try JSONDecoder().decode(AICommandPreferences.self, from: file(outputs))) {
                XCTAssertTrue($0 is DecodingError)
            }
        }

        var on = AssistantPreferences()
        on.enabled = true
        let failing = makeAssistant(save: { _ in throw Failure.invalid }, send: { _ in throw Failure.invalid })
        XCTAssertThrowsError(try failing.update(on))
        XCTAssertFalse(failing.preferences.enabled)
        let unreadable = Assistant(nil, issue: "Unreadable") { _ in XCTFail("Overwrote a file that could not be read") }
        XCTAssertThrowsError(try unreadable.update(on)) { XCTAssertEqual($0 as? Failure, .message("Unreadable")) }
    }

    func testAnswerText() throws {
        // 要約は記号を消して整形し、翻訳は記号もそのまま示す
        let source = "## 題名\n\n本文は**大事**\n\n- 一つ\n- 二つ"
        XCTAssertEqual(answerText(source, markdown: false).string, source)
        let styled = answerText(source, markdown: true)
        XCTAssertEqual(styled.string, "題名\n本文は大事\n•\t一つ\n•\t二つ")
        func font(_ word: String) throws -> NSFont {
            let range = (styled.string as NSString).range(of: word)
            return try XCTUnwrap(styled.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont)
        }
        XCTAssertGreaterThan(try font("題名").pointSize, try font("本文").pointSize)
        XCTAssertNotEqual(try font("大事"), try font("本文"))

        // 届いた途中の記号は見せない
        for (part, shown) in [("a\n##", "a"), ("本文は**大", "本文は大"), ("本文は**大事**", "本文は大事"), ("本文は**", "本文は"), ("a\n-", "a")] {
            XCTAssertEqual(answerText(part, markdown: true, partial: true).string, shown, part)
        }
        XCTAssertEqual(answerText("2 ** 3", markdown: true).string, "2 ** 3")
        // 番号と文中のコード
        let steps = answerText("1. `ls -a` を実行\n10) 終わり\n2026.5 は番号ではない", markdown: true)
        XCTAssertEqual(steps.string, "1.\tls -a を実行\n10)\t終わり\n2026.5 は番号ではない")
        let spans = [3, 9].map { steps.attributes(at: $0, effectiveRange: nil) }
        XCTAssertEqual(spans.map { ($0[.font] as? NSFont)?.isFixedPitch }, [true, false])
        XCTAssertEqual(spans.map { $0[.backgroundColor] == nil }, [false, true])
        // コードは字下げ、空行、記号を保つ
        let code = answerText("例\n\n```swift\nif a {\n    b * c\n\n}\n```\n\n**終わり**", markdown: true)
        XCTAssertEqual(code.string, "例\nif a {\n    b * c\n\n}\n終わり")
        let place = (code.string as NSString).range(of: "b * c").location
        let codeFont = try XCTUnwrap(code.attribute(.font, at: place, effectiveRange: nil) as? NSFont)
        XCTAssertTrue(codeFont.isFixedPitch)
        for (part, shown) in [
            ("a\n``", "a"), ("a\n```sw", "a"), ("```\n    b", "    b"), ("```\nb\n``", "b"), ("本文は**\n", "本文は"),
        ] {
            XCTAssertEqual(answerText(part, markdown: true, partial: true).string, shown, part)
        }
        // 長い囲みの中の短い囲みは本文として残す
        XCTAssertEqual(answerText("````\n```\n````", markdown: true).string, "```")
    }

    func testAnswerModel() async throws {
        var log = [String]()
        func makeModel(
            replaces: Bool = true, automatic: Bool = false, keep: (() throws -> Void)? = nil, _ load: @escaping () async throws -> String) -> AnswerModel {
            AnswerModel(
                AnswerActions(
                    copy: { log.append("copy " + $0) }, replace: { text, _ in log.append("replace " + text) },
                    settings: {}, chat: { log.append("chat") }),
                invocation: context, replaces: replaces, automatic: automatic, markdown: false,
                load: { _ in PanelAnswer(try await load(), keep: keep) }, close: { log.append("close") })
        }
        for (key, result) in [(AnswerModel.Key.copy, "copy 訳文"), (.replace, "replace 訳文")] {
            log = []
            let model = makeModel { "訳文" }
            model.handle(key)  // 処理中は何もしない
            XCTAssertEqual(log, [])
            await model.start()
            XCTAssertEqual(model.state, .done("訳文"))
            model.handle(key)
            model.handle(.copy)  // 閉じた後のキーは無視する
            XCTAssertEqual(log, ["close", result])
        }
        log = []
        // ページの要約には、置き換える選択部分がない
        var model = makeModel(replaces: false) { "要約" }
        await model.start()
        model.handle(.replace)
        XCTAssertEqual(log, [])
        model = makeModel { throw Failure.message("No") }
        await model.start()
        XCTAssertEqual(model.state, .failed("No"))
        model.handle(.copy)
        model.handle(.cancel)
        XCTAssertEqual(log, ["close"])
        // チャットに移るときは、保存してから閉じて開く
        log = []
        model = makeModel(keep: { log.append("keep") }) { "要約" }
        model.handle(.chat)  // 処理中は何もしない
        XCTAssertFalse(model.continues)
        await model.start()
        XCTAssertTrue(model.continues)
        model.handle(.chat)
        model.handle(.chat)
        XCTAssertEqual(log, ["keep", "close", "chat"])
        // 保存できなければ回答を残し、コピーはできる
        log = []
        model = makeModel(keep: { throw Failure.message("Disk full") }) { "要約" }
        await model.start()
        model.handle(.chat)
        XCTAssertEqual(log, [])
        XCTAssertEqual(model.problem, "Disk full")
        XCTAssertEqual(model.state, .done("要約"))
        model.handle(.copy)
        XCTAssertEqual(log, ["close", "copy 要約"])
        // 引き継げない回答では何もしない
        log = []
        model = makeModel { "要約" }
        await model.start()
        model.handle(.chat)
        XCTAssertFalse(model.continues)
        XCTAssertEqual(log, [])
        for (code, modifiers, expected) in [
            (kVK_ANSI_J, cmdKey, AnswerModel.Key.chat), (kVK_ANSI_J, 0, nil), (kVK_ANSI_J, cmdKey | shiftKey, nil),
            (kVK_Return, cmdKey, .replace),
        ] as [(Int, Int, AnswerModel.Key?)] {
            let event = try XCTUnwrap(KeyPanel.event(key: UInt32(code), modifiers: UInt32(modifiers)))
            XCTAssertEqual(AnswerPanel.key(for: event), expected)
        }
        // 自動の置き換えは、完成した回答だけで行う
        log = []
        model = makeModel(automatic: true) { "訳文" }
        await model.start()
        XCTAssertEqual(log, ["close", "replace 訳文"])
        log = []
        model = makeModel(automatic: true) { throw Failure.message("No") }
        await model.start()
        XCTAssertEqual(model.state, .failed("No"))
        XCTAssertEqual(log, [])
        var late: CheckedContinuation<String, Error>?
        var arrive: ((String) -> Void)!
        model = AnswerModel(
            AnswerActions(copy: { _ in }, replace: { text, _ in log.append("replace " + text) }, settings: {}, chat: {}),
            invocation: context, replaces: true, automatic: true, markdown: false,
            load: { partial in
                arrive = partial
                return PanelAnswer(try await withCheckedThrowingContinuation { late = $0 })
            }, close: { log.append("close") })
        let abandoned = Task { [model] in await model.start() }
        while late == nil { await Task.yield() }
        arrive("途")
        XCTAssertEqual(log, [])
        model.handle(.cancel)
        late?.resume(returning: "途中と最後")
        await abandoned.value
        XCTAssertEqual(log, ["close"])
        var show: ((String) -> Void)!
        var finish: CheckedContinuation<String, Error>?
        model = AnswerModel(
            AnswerActions(copy: { log.append("copy " + $0) }, replace: { _, _ in }, settings: {}, chat: {}), invocation: context,
            replaces: true, markdown: false,
            load: { partial in
                show = partial
                return PanelAnswer(try await withCheckedThrowingContinuation { finish = $0 })
            }, close: {})
        let streaming = Task { [model] in await model.start() }
        while finish == nil { await Task.yield() }
        show("途")
        XCTAssertEqual(model.state, .partial("途"))
        log = []
        model.handle(.copy)  // 途中の文章はコピーしない
        XCTAssertEqual(log, [])
        finish?.resume(returning: "途中と最後")
        await streaming.value
        XCTAssertEqual(model.state, .done("途中と最後"))
        show("遅れて届いた")
        XCTAssertEqual(model.state, .done("途中と最後"))
        var cancelled = false
        model = makeModel {
            do { try await Task.sleep(for: .seconds(60)) } catch { cancelled = true }
            return "late"
        }
        let running = Task { [model] in await model.start() }
        await Task.yield()
        model.dismiss()
        await running.value
        XCTAssertTrue(cancelled)
        XCTAssertEqual(model.state, .loading)  // 閉じた後の結果を反映しない
    }
}
