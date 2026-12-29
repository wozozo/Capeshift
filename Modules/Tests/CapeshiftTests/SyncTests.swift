import Carbon
import CommandAPI
import XCTest

@testable import Assistant
@testable import Audio
@testable import Browsers
@testable import Clipboard
@testable import Input
@testable import Launcher
@testable import Preferences
@testable import Quicklinks
@testable import SettingsBridge
@testable import Snippets
@testable import SystemCommands

final class SyncTests: XCTestCase {
    @MainActor func testSettingsSync() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let folder = root.appending(path: "Capeshift")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let key = SyncProfile.Key(key: 22, modifiers: UInt32(controlKey))
        XCTAssertEqual(try Shortcut.synced(key: key.key, modifiers: key.modifiers).label, "⌃ 6")
        XCTAssertThrowsError(try Shortcut.synced(key: 22, modifiers: 0))
        XCTAssertEqual(try Shortcut.synced(key: UInt32(kVK_LeftArrow), modifiers: UInt32(cmdKey)).menuKey?.key, "\u{F702}")
        func profile(_ engine: String) -> SyncProfile {
            SyncProfile(search: .init(mode: "always", engine: engine, keywords: [:], startInEnglish: false),
                        shortcuts: [:])
        }
        var a = profile("google")
        a.shortcuts?["app:com.example.Editor"] = key
        var b = profile("youtube")
        var editorPath: String? = "/Applications/Editor.app"
        let first = SettingsSync(store: Store(directory: root.appending(path: "A")),
            read: { a.only($0) }, validate: { _ in }, route: { _ in editorPath }, label: { _ in "⌃ 6" },
            occupied: { false }, apply: { value, commit in try commit { _ in }; a = value })
        let store = Store(directory: root.appending(path: "B"))
        func makeSecond() -> SettingsSync {
            let sync = SettingsSync(store: store, read: { b.only($0) }, validate: { _ in },
                route: { _ in nil }, label: { _ in "⌃ 6" }, occupied: { false },
                apply: { value, commit in try commit { _ in }; b.search = value.search })
            sync.automaticCheckDelay = .seconds(3600)
            return sync
        }
        // Folder notifications would otherwise start checks between the steps below.
        first.automaticCheckDelay = .seconds(3600)
        var second = makeSecond()
        func waitForSync(_ sync: SettingsSync, success: Bool = true) async throws {
            for _ in 0..<500 where sync.busy { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertFalse(sync.busy)
            if success { XCTAssertNil(sync.problem, sync.problem ?? "") } else { XCTAssertNotNil(sync.problem) }
        }
        first.start()
        second.start()
        let empty = root.appending(path: "Empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: false)
        second.connect(empty)
        try await waitForSync(second)
        XCTAssertNotNil(second.waiting)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: empty.path).isEmpty)
        second.cancelReview()
        first.create(at: folder, preview: a)
        try await waitForSync(first)
        second.connect(folder)
        try await waitForSync(second)
        XCTAssertEqual(b.search?.engine, "youtube")
        XCTAssertNotNil(second.decision)
        second.setEditing(true)
        XCTAssertNil(second.decision)
        second.setEditing(false)
        // A choice based on outdated settings must ask again instead of closing the dialog.
        b.search = profile("bing").search
        second.choose(try XCTUnwrap(second.decision?.choices.first))
        try await waitForSync(second, success: false)
        XCTAssertEqual(second.decision?.local, b)
        XCTAssertFalse(second.connected)
        second.choose(try XCTUnwrap(second.decision?.choices.first))
        try await waitForSync(second)
        XCTAssertEqual(b.search, a.search)
        XCTAssertEqual(second.reservedBy(key), "app:com.example.Editor")
        b.search = profile("duckduckgo").search
        second.check()
        try await waitForSync(second)
        first.check()
        try await waitForSync(first)
        XCTAssertEqual(a.search, b.search)
        XCTAssertEqual(a.shortcuts?["app:com.example.Editor"], key)
        a.search = profile("google").search
        b.search = profile("youtube").search
        first.check()
        try await waitForSync(first)
        second.check()
        try await waitForSync(second)
        second.postponeReview()
        XCTAssertNotNil(second.review)
        XCTAssertNil(second.decision)
        second.settingsOpened()
        XCTAssertNotNil(second.decision)
        second.choose(nil)
        try await waitForSync(second)
        second.check()
        try await waitForSync(second)
        first.check()
        try await waitForSync(first)
        XCTAssertEqual(a.search, b.search)
        let backup = try XCTUnwrap(second.backups.last)
        b.search = profile("google").search
        second.restore(backup, expecting: b)
        try await waitForSync(second)
        XCTAssertEqual(b.search, backup.profile.search)
        second.check()
        try await waitForSync(second)
        first.check()
        try await waitForSync(first)
        let scan = try SyncFolder(url: folder).coordinated()
        XCTAssertThrowsError(try SyncFolder(url: folder).create(scan.revisions[0]))
        XCTAssertEqual(scan.revisions.count, 2)
        let file = folder.appending(path: "devices/" + scan.revisions[0].writer + ".json")
        let data = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        b.search = profile("duckduckgo").search
        second.check()
        try await waitForSync(second, success: false)
        XCTAssertTrue(second.pending)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        try Data("{}".utf8).write(to: file)
        XCTAssertThrowsError(try SyncFolder(url: folder).coordinated())
        try data.write(to: file)
        var clone = try store.load("sync-state", default: SyncState())
        let original = clone.writer
        clone.volume = "old"
        clone.identifyVolume("new")
        XCTAssertNotEqual(clone.writer, original)
        XCTAssertEqual(clone.current?.revision.writer, clone.writer)
        XCTAssertEqual(clone.current?.revision.clock[original], clone.current?.observed[original])
        second = makeSecond()
        second.start()
        XCTAssertTrue(second.pending)
        second.check()
        try await waitForSync(second)
        XCTAssertFalse(second.pending)
        first.check()
        try await waitForSync(first)
        XCTAssertEqual(a.search?.engine, "duckduckgo")
        XCTAssertEqual(a.shortcuts?["app:com.example.Editor"], key)
        editorPath = "/Applications/Renamed.app"
        a.shortcuts?.removeAll()
        first.check()
        try await waitForSync(first)
        XCTAssertEqual(a.shortcuts?["app:com.example.Editor"], key)
        editorPath = nil
        a.shortcuts?.removeAll()
        first.check()
        try await waitForSync(first)
        XCTAssertEqual(first.reservedBy(key), "app:com.example.Editor")
        editorPath = "/Applications/Renamed.app"
        a.shortcuts?["app:com.example.Editor"] = .init(key: 23, modifiers: UInt32(controlKey))
        first.check()
        try await waitForSync(first)
        XCTAssertEqual(a.shortcuts?["app:com.example.Editor"], key)
        second.removeReservation("app:com.example.Editor")
        try await waitForSync(second)
        second.check()
        try await waitForSync(second)
        first.check()
        try await waitForSync(first)
        XCTAssertEqual(a.shortcuts, [:])
        let updated = try SyncFolder(url: folder).coordinated()
        XCTAssertThrowsError(try SyncFolder(url: folder).coordinated(scan.revisions[0], expecting: scan))

        // 会話は、選んだMacだけが、設定とは別に同期する
        var exchanged = [URL](), refused = false
        second.exchangeChats = { url in
            exchanged.append(url)
            if refused { throw Failure.message("No chats") }
            return "Note"
        }
        func waitForChats() async throws {
            for _ in 0..<500 where second.exchangingChats { try await Task.sleep(for: .milliseconds(10)) }
        }
        XCTAssertFalse(second.syncsChats)
        second.chatsChanged()
        second.check()
        try await waitForSync(second)
        XCTAssertEqual(exchanged, [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appending(path: "chats").path))
        second.setSyncsChats(true)
        await Task.yield()
        second.setSyncsChats(false)  // すぐ戻したら何も書かない
        try await waitForChats()
        XCTAssertEqual(exchanged, [])
        second.setSyncsChats(true)
        try await waitForChats()
        XCTAssertEqual(exchanged.map(\.lastPathComponent), ["chats"])
        XCTAssertEqual(second.chatNote, "Note")
        // chats があっても、選んでいないMacの設定は同期できる。ほかの名前は今までどおり拒む
        try FileManager.default.createDirectory(at: folder.appending(path: "chats"), withIntermediateDirectories: false)
        first.check()
        try await waitForSync(first)
        XCTAssertEqual(try SyncFolder(url: folder).coordinated(), updated)
        let copy = folder.appending(path: "chats 2")  // 二台が同時に作ったときの競合コピー
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: false)
        XCTAssertNoThrow(try SyncFolder(url: folder).coordinated())
        try FileManager.default.removeItem(at: copy)
        let unknown = folder.appending(path: "other")
        try FileManager.default.createDirectory(at: unknown, withIntermediateDirectories: false)
        XCTAssertThrowsError(try SyncFolder(url: folder).coordinated())
        try FileManager.default.removeItem(at: unknown)
        // 会話が失敗しても設定は同期し、設定が止まっても会話は同期する
        refused = true
        second.check()
        try await waitForSync(second)
        try await waitForChats()
        XCTAssertEqual(second.chatNote, "No chats")
        refused = false
        let device = folder.appending(path: "devices/" + scan.revisions[0].writer + ".json")
        let healthy = try Data(contentsOf: device)
        try Data("{}".utf8).write(to: device)
        exchanged = []
        second.check()
        try await waitForSync(second, success: false)
        try await waitForChats()
        XCTAssertEqual(exchanged.count, 1)
        try healthy.write(to: device)
        a.search = profile("google").search
        first.check()
        try await waitForSync(first)
        b.search = profile("youtube").search
        second.check()
        try await waitForSync(second)
        XCTAssertNotNil(second.review)
        exchanged = []
        second.check()
        try await waitForChats()
        XCTAssertEqual(exchanged.count, 1)
        // 別の同期フォルダに入れ替わっていたら止める
        let manifest = folder.appending(path: "manifest.json"), known = try Data(contentsOf: manifest)
        try Data(#"{"version":1,"group":"\#(UUID())"}"#.utf8).write(to: manifest)
        second.chatsChanged()
        try await waitForChats()
        XCTAssertEqual(exchanged.count, 1)
        XCTAssertEqual(second.chatNote, "This is a different sync folder.")
        try known.write(to: manifest)
        // 選択はこのMacだけに残る
        for file in try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "devices").path) {
            let content = try String(contentsOf: folder.appending(path: "devices/" + file), encoding: .utf8)
            XCTAssertFalse(content.contains("chats"))
        }
        let restarted = makeSecond()
        restarted.start()
        XCTAssertTrue(restarted.syncsChats)
        second.choose(nil)
        try await waitForSync(second)
        second.setSyncsChats(false)
        XCTAssertNil(second.chatNote)
        let final = try SyncFolder(url: folder).coordinated()
        second.disconnect()
        first.disconnect()
        XCTAssertEqual(try SyncFolder(url: folder).coordinated(), final)
    }

    func testSettingsTransactions() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Store(directory: directory, synced: ["snippets"], local: ["audio"])
        try store.save("old", as: "audio")
        try store.save(42, as: "shortcuts")
        XCTAssertThrowsError(try store.saveTogether(["audio", "shortcuts"]) {
            try $0.save("new", as: "audio")
            try $0.save("wrong", as: "shortcuts")
        })
        XCTAssertEqual(try store.load("audio", default: ""), "old")
        try Data("{".utf8).write(to: directory.appending(path: "audio-bindings.json"))
        _ = try store.loadCache("audio-bindings", default: AudioLabels())
        try store.save(AudioLabels(), as: "audio-bindings")

        // A failed change restores every file, also when it saves one that couldn’t be restored.
        try store.save("before", as: "snippets")
        XCTAssertThrowsError(try store.transaction(before: SyncProfile()) { store in
            try store.save("after", as: "snippets")
            throw Failure.invalid
        })
        XCTAssertThrowsError(try store.transaction(before: SyncProfile()) { store in
            try store.save("after", as: "snippets")
            try store.save("after", as: "layer")
        })
        XCTAssertEqual(try store.load("snippets", default: ""), "before")
        XCTAssertEqual(try store.load("layer", default: "none"), "none")
        XCTAssertThrowsError(try store.saveTogether(["layer"]) { _ in XCTFail("Changed a file that can’t be restored") })

        // One interrupted in the first version leaves the newer files alone.
        let journal = directory.appending(path: "sync-transaction.json")
        try store.save("before", as: "search")
        try Data(#"{"files":{}}"#.utf8).write(to: journal)
        XCTAssertThrowsError(try store.save("during", as: "search"))
        try store.saveDuringTransaction(MouseRecovery(), as: "mouse-recovery")
        try store.recoverSync()
        XCTAssertEqual(try store.load("search", default: "none"), "none")
        XCTAssertEqual(try store.load("snippets", default: ""), "before")
        XCTAssertEqual(try store.load("shortcuts", default: 0), 0)

        let old = Data(#"{"version":1,"value":"older"}"#.utf8).base64EncodedString()
        func interrupt(_ name: String) throws {
            try Data(#"{"files":{"\#(name)":"\#(old)"},"names":["\#(name)","snippets"]}"#.utf8)
                .write(to: journal)
        }
        try interrupt("audio")
        try store.recoverSync()
        XCTAssertEqual(try store.load("audio", default: ""), "older")
        XCTAssertEqual(try store.load("snippets", default: "none"), "none")
        try store.save("before", as: "snippets")
        try interrupt("layer")
        XCTAssertThrowsError(try store.recoverSync())
        XCTAssertEqual(try store.load("snippets", default: ""), "before")
        XCTAssertEqual(try store.load("layer", default: "none"), "none")

        // 同期しないファイルが読めなくても、同期は止まらない
        try FileManager.default.removeItem(at: journal)
        let audio = directory.appending(path: "audio.json")
        try FileManager.default.removeItem(at: audio)
        try FileManager.default.createDirectory(at: audio, withIntermediateDirectories: true)
        try store.transaction(before: SyncProfile()) { try $0.save("after", as: "snippets") }
        XCTAssertEqual(try store.load("snippets", default: ""), "after")
    }

    func testSharedSettings() throws {
        let work = Destination.profile("Profile 1"), personal = Destination.profile("Default")
        var mac = BrowserPreferences()
        mac.profiles = [.init(directory: "Default", name: "Personal"), .init(directory: "Profile 1", name: "Work")]
        mac.fallback = work
        mac.shown = [.safari, work]
        mac.rules = [BrowserRule(destination: personal, conditions: [.init(kind: .domain, pattern: "example.com")])]
        let shared = mac.shared
        XCTAssertEqual(shared.fallback, .named("Work"))
        XCTAssertEqual(try mac.applying(shared), mac)

        // The same directory is another account on this Mac.
        var other = BrowserPreferences()
        other.profiles = [.init(directory: "Default", name: "Work")]
        other = try other.applying(shared)
        XCTAssertEqual(other.fallback, personal)
        XCTAssertEqual(other.rules[0].destination, .named("Personal"))
        XCTAssertEqual(other.attempts(.named("Personal")), [personal, .safari])
        XCTAssertEqual(other.shared, shared)
        other.setProfiles([.init(directory: "Default", name: "Work"), .init(directory: "Profile 7", name: "Personal")])
        XCTAssertEqual(other.rules[0].destination, .profile("Profile 7"))
        // Losing Chrome must not change what other Macs get.
        other.setProfiles([])
        XCTAssertEqual(other.shared, shared)

        // Two profiles with the same name can’t be told apart, except for a choice already made here.
        var twins = mac
        twins.setProfiles([.init(directory: "Default", name: "Work"), .init(directory: "Profile 1", name: "Work")])
        XCTAssertEqual(try twins.applying(twins.shared), twins)
        twins.fallback = .safari
        XCTAssertEqual(try twins.applying(shared).fallback, .named("Work"))
        // Another Mac shows the name once, and adding a choice there keeps both here.
        twins.shown = [work, personal]
        XCTAssertEqual(twins.shared.shown, [.named("Work")])
        var added = twins.shared
        added.shown?.append(.safari)
        XCTAssertEqual(try twins.applying(added).shown, [work, personal, .safari])
        var unsafe = shared
        unsafe.fallback = work
        XCTAssertThrowsError(try mac.applying(unsafe))

        // Turning a feature on needs access on each Mac, so that stays.
        var snippets = SnippetPreferences()
        snippets.enabled = true
        snippets.snippets = [Snippet(name: "A", text: "a", keyword: ";a")]
        XCTAssertFalse(try SnippetPreferences().applying(snippets.shared).enabled)
        XCTAssertEqual(try SnippetPreferences().applying(snippets.shared).snippets, snippets.snippets)
        snippets.snippets.append(Snippet(name: "B", text: "b", keyword: ";ab"))
        XCTAssertThrowsError(try SnippetPreferences().applying(snippets.shared))
        var remaps = RemapPreferences()
        remaps.enabled = true
        remaps.rules.removeLast()
        XCTAssertFalse(try RemapPreferences().applying(remaps.shared).enabled)
        XCTAssertEqual(try RemapPreferences().applying(remaps.shared).rules, remaps.rules)
        remaps.rules.append(remaps.rules[0])
        XCTAssertThrowsError(try RemapPreferences().applying(remaps.shared))
        // Whether to send text to a provider is up to each Mac.
        var assistant = AssistantPreferences(), commands = AICommandPreferences()
        assistant.enabled = true
        assistant.defaultModel = ModelChoice(id: "a", name: "A", effort: nil)
        assistant.models["text.summarize"] = ModelChoice(id: "b", name: "B", effort: "high")
        commands.commands = [AICommand(name: "Fix", prompt: "Fix it.")]
        let value = try SyncValue(SharedAssistant(assistant, commands))
        let (models, prompts) = try value.decode(SharedAssistant.self).applying(to: AssistantPreferences())
        XCTAssertFalse(models.enabled)
        XCTAssertEqual(models.defaultModel, assistant.defaultModel)
        XCTAssertEqual(models.models, assistant.models)
        XCTAssertEqual(prompts, commands)
        XCTAssertEqual(
            try SyncValue(SharedAssistant(assistant, AICommandPreferences())).changes(to: value), "1 added")
        commands.commands.append(commands.commands[0])
        XCTAssertThrowsError(try SharedAssistant(assistant, commands).applying(to: assistant))
        // Versions without AI commands accept their keys, and keep them for the other Macs.
        let item = prompts.commands[0].candidate.id
        let key = try XCTUnwrap(AICommand.syncedKeyID(for: item))
        XCTAssertEqual(key, "command:ai.\(prompts.commands[0].id)")
        XCTAssertEqual(AICommand.candidateID(forSyncedKey: key), item)
        XCTAssertNoThrow(try SyncProfile(shortcuts: [key: .init(key: 1, modifiers: 256)]).validate())
        XCTAssertNil(AICommand.syncedKeyID(for: "shortcut:A"))
        XCTAssertNil(AICommand.candidateID(forSyncedKey: "command:text.translate"))
        XCTAssertNil(AICommand.candidateID(forSyncedKey: "command:ai.x"))
    }
}

/// Macs that each choose what to sync.
@MainActor final class SectionSyncTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private var mine: SyncValue!
    private var theirs: SyncValue!
    private var edited: SyncValue!

    override func setUp() async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        mine = try snippets("a")
        theirs = try snippets("b", "c")
        edited = try snippets("a", "d")
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func profile(_ engine: String) -> SyncProfile {
        SyncProfile(search: .init(mode: "always", engine: engine, keywords: [:], startInEnglish: false),
                    shortcuts: [:])
    }

    private func settle(_ sync: SettingsSync) async throws {
        for _ in 0..<500 where sync.busy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(sync.busy)
        XCTAssertNil(sync.problem, sync.problem ?? "")
    }

    private func check(_ macs: Mac...) async throws {
        for mac in macs {
            mac.sync.check()
            try await settle(mac.sync)
        }
    }

    private func snippets(_ names: String...) throws -> SyncValue {
        try SyncValue(["snippets": names.map { ["id": $0, "name": $0] }])
    }

    private func start(_ name: String, _ value: SyncValue) -> Mac {
        var start = profile("google")
        start.features[.snippets] = value
        return Mac(start, Store(directory: root.appending(path: name)))
    }

    func testChoosingSections() async throws {
        let one = start("One", mine), two = start("Two", theirs)
        let shared = root.appending(path: "Sections")
        func latest() throws -> SyncProfile {
            let heads = try Revision.latest(SyncFolder(url: shared).coordinated().revisions)
            XCTAssertEqual(heads.count, 1)
            return heads[0].profile
        }
        one.sync.create(at: shared, preview: try one.sync.preview())
        try await settle(one.sync)
        two.sync.connect(shared)
        try await settle(two.sync)
        two.sync.choose(try XCTUnwrap(two.sync.decision?.choices.first))
        try await settle(two.sync)
        XCTAssertEqual(try latest().features, [:])
        one.sync.select(.snippets, true)
        try await check(one)
        XCTAssertEqual(try latest().features[.snippets], mine)
        // A Mac that doesn’t sync snippets keeps its own, and what the folder has.
        try await check(two)
        two.profile.search = profile("bing").search
        try await check(two, one)
        XCTAssertEqual(try latest().search?.engine, "bing")
        XCTAssertEqual(try latest().features[.snippets], mine)
        XCTAssertEqual(two.profile.features[.snippets], theirs)
        // Turning them on replaces neither side without asking.
        two.sync.select(.snippets, true)
        try await check(two)
        let review = try XCTUnwrap(two.sync.decision)
        XCTAssertEqual(two.sync.differences(review.local, two.sync.incoming(review.choices[0])),
                       ["Snippets   1 added, 2 removed (b, c)"])
        XCTAssertEqual(two.profile.features[.snippets], theirs)
        XCTAssertEqual(try latest().features[.snippets], mine)
        two.sync.choose(review.choices[0])
        try await settle(two.sync)
        XCTAssertEqual(two.profile.features[.snippets], mine)
        // Choosing a Mac that doesn’t sync snippets must not bring back the old ones it carries.
        one.sync.select(.snippets, false)
        one.profile.search = profile("youtube").search
        two.profile.features[.snippets] = edited
        try await check(one, two)
        two.sync.choose(try XCTUnwrap(two.sync.decision?.choices.first))
        try await settle(two.sync)
        try await check(two, one)
        XCTAssertEqual(two.profile.search?.engine, "youtube")
        XCTAssertEqual(two.profile.features[.snippets], edited)
        XCTAssertEqual(try latest().features[.snippets], edited)
        XCTAssertEqual(one.profile.features[.snippets], mine)
        // “Use This Mac” keeps what the other Mac changed in a section this one doesn’t sync.
        one.profile.search = profile("google").search
        two.profile.features[.snippets] = theirs
        try await check(two, one)
        XCTAssertNotNil(one.sync.decision)
        one.sync.choose(nil)
        try await settle(one.sync)
        try await check(one)
        XCTAssertEqual(try latest().search?.engine, "google")
        XCTAssertEqual(try latest().features[.snippets], theirs)

        let picker = try SyncValue(PickerSettings(disabled: ["color.pick.rgb", "system.lock"]))
        one.profile.features[.colorPicker] = picker
        one.sync.select(.colorPicker, true)
        try await check(one)
        let saved = try XCTUnwrap(latest().features[.colorPicker])
        XCTAssertEqual(try saved.decode(PickerSettings.self).applying(to: ["color.pick", "window.left"]),
                       ["color.pick.rgb", "window.left"])
        XCTAssertThrowsError(try SyncValue(["disabled": ["system.lock"]]).decode(PickerSettings.self))

        // A folder from the first version works, and gets the new sections once a Mac selects them.
        let old = root.appending(path: "Old"), writer = UUID().uuidString, group = UUID().uuidString
        try FileManager.default.createDirectory(at: old.appending(path: "devices"), withIntermediateDirectories: true)
        try Data(#"{"version":1,"group":"\#(group)"}"#.utf8).write(to: old.appending(path: "manifest.json"))
        try Data("""
            {"version":1,"group":"\(group)","writer":"\(writer)","clock":{"\(writer)":1},"shortcuts":{},
            "search":{"mode":"always","engine":"bing","keywords":{},"startInEnglish":false}}
            """.utf8).write(to: old.appending(path: "devices/\(writer).json"))
        let three = start("Three", mine)
        three.sync.connect(old)
        try await settle(three.sync)
        three.sync.choose(try XCTUnwrap(three.sync.decision?.choices.first))
        try await settle(three.sync)
        XCTAssertEqual(three.profile.search?.engine, "bing")
        three.sync.select(.snippets, true)
        try await check(three)
        let upgraded = try SyncFolder(url: old).coordinated().revisions.first { $0.writer != writer }
        XCTAssertEqual(upgraded?.version, 2)
        XCTAssertEqual(upgraded?.profile.features[.snippets], mine)
    }

    func testConflictsBetweenDifferentSections() async throws {
        // Five Macs share one folder. The first three sync snippets.
        let team = root.appending(path: "Team"), devices = team.appending(path: "devices")
        var macs = [Mac]()
        for index in 0..<5 {
            let mac = start("Team\(index)", mine)
            if index < 3 { mac.sync.select(.snippets, true) }
            if index == 0 {
                mac.sync.create(at: team, preview: try mac.sync.preview())
            } else {
                mac.sync.connect(team)
                try await settle(mac.sync)
                mac.sync.choose(try XCTUnwrap(mac.sync.decision?.choices.first))
            }
            try await settle(mac.sync)
            macs.append(mac)
        }
        let writer1 = macs[0], writer2 = macs[1], idle = macs[3], other = macs[4]
        func head() throws -> SyncProfile {
            let heads = try Revision.latest(SyncFolder(url: team).coordinated().revisions)
            XCTAssertEqual(heads.count, 1)
            return heads[0].profile
        }
        func files() throws -> [URL: Data] {
            try Dictionary(uniqueKeysWithValues: FileManager.default
                .contentsOfDirectory(at: devices, includingPropertiesForKeys: nil).map { ($0, try Data(contentsOf: $0)) })
        }
        /// Publishes from both Macs before either file reaches the other.
        func apart(_ a: Mac, _ b: Mac) async throws {
            let before = try files()
            try await check(a)
            let changed = try files().filter { before[$0.key] != $0.value }
            XCTAssertEqual(changed.count, 1)
            for url in changed.keys {
                if let data = before[url] { try data.write(to: url) } else { try FileManager.default.removeItem(at: url) }
            }
            try await check(b)
            for (url, data) in changed { try data.write(to: url) }
        }
        func choose(_ mac: Mac, _ engine: String?) async throws {
            let choice = mac.sync.review?.choices.first { $0.profile.search?.engine == engine }
            XCTAssertNotNil(mac.sync.review)
            mac.sync.choose(choice)
            try await settle(mac.sync)
            try await check(mac)
        }
        // A Mac without edits picks the one that doesn’t sync snippets.
        writer1.profile.features[.snippets] = edited
        other.profile.search = profile("bing").search
        try await apart(writer1, other)
        try await check(idle)
        try await choose(idle, "bing")
        XCTAssertEqual(try head().features[.snippets], edited)
        XCTAssertEqual(try head().search?.engine, "bing")
        try await check(writer1, writer2, other)
        // Snippets that two Macs changed are left to a Mac that syncs them.
        writer1.profile.features[.snippets] = mine
        writer2.profile.features[.snippets] = theirs
        try await apart(writer1, writer2)
        idle.sync.check()
        for _ in 0..<500 where idle.sync.busy { try await Task.sleep(for: .milliseconds(10)) }
        idle.sync.choose(nil)
        for _ in 0..<500 where idle.sync.busy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNotNil(idle.sync.problem)
        try await check(writer1)
        writer1.sync.choose(nil)
        try await settle(writer1.sync)
        try await check(writer1, writer2)
        XCTAssertEqual(try head().features[.snippets], mine)
    }

    func testTurningSectionsOff() async throws {
        // Turning a section off again takes back what wasn’t written yet.
        let secret = start("Secret", mine), place = root.appending(path: "Place")
        secret.profile.features[.quicklinks] = theirs
        secret.sync.create(at: place, preview: try secret.sync.preview())
        try await settle(secret.sync)
        func stored() throws -> SyncProfile? { try SyncFolder(url: place).coordinated().revisions.first?.profile }
        let manifest = place.appending(path: "manifest.json"), away = root.appending(path: "away")
        try FileManager.default.moveItem(at: manifest, to: away)
        secret.sync.select(.snippets, true)
        secret.sync.check()
        for _ in 0..<500 where secret.sync.busy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(secret.sync.pending)
        secret.sync.select(.snippets, false)
        try FileManager.default.moveItem(at: away, to: manifest)
        try await check(secret)
        XCTAssertEqual(try stored()?.features, [:])
        // What the folder has stays there, and turning the same contents on again needs no review.
        secret.sync.select(.snippets, true)
        try await check(secret)
        secret.sync.select(.snippets, false)
        try await check(secret)
        XCTAssertEqual(try stored()?.features[.snippets], mine)
        secret.sync.select(.snippets, true)
        try await check(secret)
        secret.profile.features[.snippets] = edited
        try await check(secret)
        XCTAssertNil(secret.sync.review)
        XCTAssertEqual(try stored()?.features[.snippets], edited)
        // One of two new sections needs a review. The first choice works.
        let late = start("Late", mine)
        late.profile.features[.quicklinks] = theirs
        late.sync.connect(place)
        try await settle(late.sync)
        late.sync.choose(try XCTUnwrap(late.sync.decision?.choices.first))
        try await settle(late.sync)
        late.sync.select(.snippets, true)
        late.sync.select(.quicklinks, true)
        try await check(late)
        late.sync.choose(try XCTUnwrap(late.sync.decision?.choices.first))
        try await settle(late.sync)
        XCTAssertEqual(late.profile.features[.snippets], edited)
        XCTAssertEqual(late.profile.features[.quicklinks], theirs)
    }
}

/// A Mac with its own settings and sync, without the app.
@MainActor private final class Mac {
    var profile: SyncProfile
    private(set) var sync: SettingsSync!

    init(_ profile: SyncProfile, _ store: Store) {
        self.profile = profile
        sync = SettingsSync(store: store, read: { [unowned self] in self.profile.only($0) }, validate: { _ in },
            route: { _ in nil }, label: { _ in "" }, occupied: { false },
            apply: { [unowned self] value, commit in
                try commit { _ in }
                self.profile = self.profile.overlaid(by: value)
            })
        // Folder notifications would otherwise start checks between the steps.
        sync.automaticCheckDelay = .seconds(3600)
        sync.start()
    }
}

/// 項目ごとの保存ファイル、共有する値、この Mac の設定のつなぎ込み。
@MainActor final class SyncedSectionTests: XCTestCase {
    private let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    /// 1台の Mac の設定。キーの対象を登録しないので、実際のショートカットは変わらない。
    @MainActor private final class Mac {
        let store: Store
        let launcher = Launcher()
        let keys: HotKeys
        let snippets: SnippetLibrary
        let quicklinks: QuicklinkLibrary
        let remapper: Remapper
        let browsers: BrowserRouter
        let assistant: Assistant
        let aiCommands: AICommandLibrary
        var routes = ["command:window.left": "window.left", "command:system.mute": "system.mute"]
        var retired = [String: SyncProfile.Key]()
        private(set) lazy var synced = SyncedSections(
            store, keys: keys, launcher: launcher, snippets: snippets, quicklinks: quicklinks, remapper: remapper,
            browsers: browsers, assistant: assistant, aiCommands: aiCommands, routes: { [unowned self] in routes },
            retired: { [unowned self] in retired })

        init(_ store: Store) throws {
            self.store = store
            keys = HotKeys(
                try store.load("shortcuts", default: HotKeys.defaults), available: [],
                disabled: try store.load("disabled", default: []), save: { _ in }, send: { _ in })
            launcher.disabled = keys.disabled
            launcher.preferences = try store.load("search", default: launcher.preferences)
            snippets = SnippetLibrary(try store.load("snippets", default: SnippetPreferences())) { _ in }
            quicklinks = QuicklinkLibrary(
                try store.load("quicklinks", default: QuicklinkPreferences()), reserved: { [] }) { _ in }
            remapper = Remapper(try store.load("remaps", default: RemapPreferences()), monitor: KeyMonitor()) { _ in }
            browsers = BrowserRouter(try store.load("browsers", default: BrowserPreferences())) { _ in }
            assistant = Assistant(try store.load("assistant", default: AssistantPreferences())) { _ in }
            aiCommands = AICommandLibrary(
                try store.load("ai-commands", default: AICommandPreferences()), remove: { _, _ in }) { _ in }
        }

        func read() throws -> SyncProfile { try synced.read(Set(SyncProfile.Section.allCases)) }
    }

    private let command = AICommand(name: "Fix", prompt: "Fix it.")

    private func shortcut(_ key: Int) throws -> Shortcut {
        try Shortcut.synced(key: UInt32(key), modifiers: UInt32(controlKey | optionKey))
    }

    /// 全項目を既定値から変えた Mac
    private func makeSource() throws -> Mac {
        let store = Store(directory: root.appending(path: "A"))
        var search = SearchPreferences(), snippets = SnippetPreferences(), quicklinks = QuicklinkPreferences()
        var remaps = RemapPreferences(), browsers = BrowserPreferences(), assistant = AssistantPreferences()
        var commands = AICommandPreferences()
        search.mode = .keyword
        search.startInEnglish = true
        search.keywords["Google"] = "goo"
        snippets.snippets = [Snippet(name: "A", text: "a")]
        quicklinks.links = [Quicklink(name: "Q", link: "https://example.com")]
        remaps.rules.removeLast()
        browsers.rules = [
            BrowserRule(destination: .safari, conditions: [.init(kind: .domain, pattern: "example.com")])
        ]
        assistant.defaultModel = ModelChoice(id: "a", name: "A", effort: nil)
        commands.commands = [command]
        let bindings = [
            "window.left": try shortcut(kVK_ANSI_1), "system.mute": try shortcut(kVK_ANSI_2),
            command.candidate.id: try shortcut(kVK_ANSI_3), "audio.output.X": try shortcut(kVK_ANSI_4),
        ]
        try store.save(search, as: "search")
        try store.save(bindings, as: "shortcuts")
        try store.save(snippets, as: "snippets")
        try store.save(quicklinks, as: "quicklinks")
        try store.save(remaps, as: "remaps")
        try store.save(browsers, as: "browsers")
        try store.save(assistant, as: "assistant")
        try store.save(commands, as: "ai-commands")
        try store.save(Set(["color.pick.rgb"]), as: "disabled")
        return try Mac(store)
    }

    /// 共有しない値と、適用で消えるキーを持つ Mac
    private func makeTarget() throws -> (mac: Mac, removed: AICommand) {
        let files = Set(SyncProfile.Section.allCases.flatMap(\.files))
        let store = Store(directory: root.appending(path: "B"), synced: files), removed = AICommand(name: "Old", prompt: "Old.")
        var snippets = SnippetPreferences(), remaps = RemapPreferences(), assistant = AssistantPreferences()
        snippets.enabled = true
        remaps.enabled = true
        assistant.enabled = true
        try store.save(snippets, as: "snippets")
        try store.save(remaps, as: "remaps")
        try store.save(assistant, as: "assistant")
        try store.save(Set(["color.pick", "system.lock"]), as: "disabled")
        try store.save([
            "window.left": try shortcut(kVK_ANSI_9), "audio.output.Y": try shortcut(kVK_ANSI_8),
            removed.candidate.id: try shortcut(kVK_ANSI_7), "/Applications/Gone.app": try shortcut(kVK_ANSI_6),
            "/Applications/Moved.app": try shortcut(kVK_ANSI_5),
        ], as: "shortcuts")
        let mac = try Mac(store)
        mac.retired = [
            "/Applications/Gone.app": .init(key: UInt32(kVK_ANSI_6), modifiers: UInt32(controlKey | optionKey)),
            // ここで割り当て直したキーは残す。
            "/Applications/Moved.app": .init(key: UInt32(kVK_ANSI_0), modifiers: UInt32(controlKey | optionKey)),
        ]
        return (mac, removed)
    }

    func testApplyingEverySection() throws {
        let source = try makeSource(), (mac, removed) = try makeTarget()
        let profile = try source.read()
        XCTAssertEqual(profile.sections, Set(SyncProfile.Section.allCases))
        XCTAssertNoThrow(try mac.synced.validate(profile))
        for section in SyncProfile.Section.allCases {
            XCTAssertNotEqual(try mac.read().only([section]), profile.only([section]), "\(section)")
        }

        try mac.synced.apply(profile) { try $0(mac.store) }
        XCTAssertEqual(try mac.read(), profile)
        XCTAssertEqual(
            Set(try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "B").path)),
            Set(SyncProfile.Section.allCases.flatMap(\.files).map { $0 + ".json" }))
        // 保存したファイルと、使用中の値が一致する。
        let restarted = try Mac(mac.store)
        XCTAssertEqual(mac.launcher.preferences, source.launcher.preferences)
        XCTAssertEqual(restarted.launcher.preferences, mac.launcher.preferences)
        XCTAssertEqual(mac.launcher.disabled, ["color.pick.rgb", "system.lock"])
        XCTAssertEqual(mac.keys.disabled, mac.launcher.disabled)
        XCTAssertEqual(restarted.keys.disabled, mac.keys.disabled)
        XCTAssertEqual(mac.snippets.preferences.snippets, source.snippets.preferences.snippets)
        XCTAssertEqual(restarted.snippets.preferences, mac.snippets.preferences)
        XCTAssertEqual(mac.quicklinks.preferences, source.quicklinks.preferences)
        XCTAssertEqual(restarted.quicklinks.preferences, mac.quicklinks.preferences)
        XCTAssertEqual(mac.remapper.preferences.rules, source.remapper.preferences.rules)
        XCTAssertEqual(restarted.remapper.preferences, mac.remapper.preferences)
        XCTAssertEqual(mac.browsers.preferences, source.browsers.preferences)
        XCTAssertEqual(restarted.browsers.preferences, mac.browsers.preferences)
        XCTAssertEqual(mac.assistant.preferences.defaultModel, source.assistant.preferences.defaultModel)
        XCTAssertEqual(restarted.assistant.preferences, mac.assistant.preferences)
        XCTAssertEqual(mac.aiCommands.preferences.commands, [command])
        XCTAssertEqual(restarted.aiCommands.preferences, mac.aiCommands.preferences)
        // オンかどうかは Mac ごとに決める。
        XCTAssertTrue(mac.snippets.preferences.enabled)
        XCTAssertTrue(mac.remapper.preferences.enabled)
        XCTAssertTrue(mac.assistant.preferences.enabled)
        // AI コマンドのキーは共有し、音声デバイスのキーは共有しない。
        let key = try XCTUnwrap(AICommand.syncedKeyID(for: command.candidate.id))
        XCTAssertEqual(
            Set(try XCTUnwrap(profile.shortcuts).keys), ["command:window.left", "command:system.mute", key])
        for keys in [mac.keys, restarted.keys] {
            XCTAssertEqual(keys.savedLabel("window.left"), try shortcut(kVK_ANSI_1).label)
            XCTAssertEqual(keys.savedLabel(command.candidate.id), try shortcut(kVK_ANSI_3).label)
            XCTAssertEqual(keys.savedLabel("audio.output.Y"), try shortcut(kVK_ANSI_8).label)
            XCTAssertEqual(keys.savedLabel("/Applications/Moved.app"), try shortcut(kVK_ANSI_5).label)
            for id in [removed.candidate.id, "/Applications/Gone.app", "audio.output.X"] {
                XCTAssertNil(keys.savedLabel(id))
            }
        }
    }

    func testFailedApplyChangesNothing() throws {
        let profile = try makeSource().read(), mac = try makeTarget().mac
        let before = try mac.read(), snippets = mac.snippets.preferences, remaps = mac.remapper.preferences
        let assistant = mac.assistant.preferences, search = mac.launcher.preferences
        XCTAssertThrowsError(
            try mac.synced.apply(profile) { save in
                try mac.store.transaction(before: before) {
                    try save($0)
                    throw CocoaError(.fileWriteOutOfSpace)
                }
            })
        XCTAssertEqual(try mac.read(), before)
        XCTAssertEqual(mac.launcher.preferences, search)
        XCTAssertEqual(mac.launcher.disabled, ["color.pick", "system.lock"])
        XCTAssertEqual(mac.keys.disabled, mac.launcher.disabled)
        XCTAssertEqual(mac.keys.savedLabel("window.left"), try shortcut(kVK_ANSI_9).label)
        XCTAssertNil(mac.keys.savedLabel(command.candidate.id))
        XCTAssertEqual(mac.snippets.preferences, snippets)
        XCTAssertTrue(mac.quicklinks.preferences.links.isEmpty)
        XCTAssertEqual(mac.remapper.preferences, remaps)
        XCTAssertEqual(mac.browsers.preferences, BrowserPreferences())
        XCTAssertEqual(mac.assistant.preferences, assistant)
        XCTAssertTrue(mac.aiCommands.preferences.commands.isEmpty)

        // 1項目でも読めなければ、保存を始めない。
        var broken = profile
        broken.features[.quicklinks] = try SyncValue(["links": "?"])
        XCTAssertThrowsError(try mac.synced.validate(broken))
        XCTAssertThrowsError(try mac.synced.apply(broken) { _ in XCTFail("Saved an unreadable profile") })
        // 選んでいない項目は変えない。
        try mac.synced.apply(profile.only([.quicklinks])) { try $0(mac.store) }
        XCTAssertEqual(try mac.read(), before.overlaid(by: profile.only([.quicklinks])))
        XCTAssertFalse(mac.synced.editing)
        mac.quicklinks.draft = Quicklink(name: "New", link: "")
        XCTAssertTrue(mac.synced.editing)
    }
}
