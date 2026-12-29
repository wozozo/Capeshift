import Annotation
import AppShell
import AppleShortcuts
import Assistant
import BrowserPages
import Browsers
import Calculator
import Capture
import Carbon
import Clipboard
import CommandAPI
import CommandRuntime
import History
import ImageAccess
import Input
import Launcher
import Meetings
import OCR
import Overlay
import Preferences
import Quicklinks
import RaycastImport
import Snippets
import SwiftUI
import SystemCommands
import WindowLayout

extension ProcessSnapshot: @retroactive ProcessItem {}

@main
struct CapeshiftApp: App {
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate

    init() {
        // An Electron host can pass this through open to every app we launch.
        unsetenv("ELECTRON_RUN_AS_NODE")
    }

    var body: some Scene {
        Settings { EmptyView() }
            .commands {
                CommandGroup(replacing: .appSettings) {
                    Button("Settings…") { delegate.configure() }
                        .keyboardShortcut(",", modifiers: .command)
                }
            }
    }
}

@MainActor final class Delegate: NSObject, NSApplicationDelegate {
    private let desktop = Desktop()
    private let launcher = Launcher()
    private let appleShortcuts = AppleShortcutLibrary()
    private let store = Store()
    private var routes = [String: String]()
    private lazy var sync = SettingsSync(
        store: store, read: { [unowned self] in try self.localProfile($0) },
        validate: { profile in
            if let search = profile.search { _ = try SearchPreferences(search) }
            for key in (profile.shortcuts ?? [:]).values { _ = try key.shortcut() }
            _ = try SyncedFeatures(profile, over: SyncedFeatures())
        }, route: { [unowned self] in AICommand.candidateID(forSyncedKey: $0) ?? self.routes[$0] },
        label: { (try? $0.shortcut().label) ?? "Unavailable" },
        occupied: { [unowned self] in
            keys.recording != nil || remapper.recording || library.editing || quicklinks.editing
                || browsers?.editing == true || aiCommands?.editing == true
        },
        apply: { [unowned self] profile, commit in try self.apply(profile, commit: commit) })
    private let camera = Camera()
    private let editor = AnnotationEditor()
    private let overlay = OverlayController()
    private let windows = WindowLayout()
    private let system = SystemCommands()
    private let sampler = ColorSampler()
    private let audio = AudioDevices()
    private lazy var processPanel = ProcessPanel<ProcessSnapshot> { [weak self] in self?.configure() }
    private let confirmation = ConfirmationPanel()
    private var history: ClipboardHistory!
    private var watcher: ClipboardWatcher!
    private lazy var historyPanel: HistoryPanel = {
        let entries = history.store
        return HistoryPanel(
            HistoryActions(
                search: { try await entries.search($0) }, content: { try await entries.content($0) },
                ids: { [weak self] period in
                    // Otherwise an image that is still converting would reappear after the deletion.
                    await self?.watcher.flush()
                    return try await entries.ids(in: period)
                }, delete: { try await entries.delete($0) },
                use: { [weak self] entry, context, paste in self?.use(entry, context, paste: paste) },
                settings: { [weak self] in self?.configure(page: .clipboard) }))
    }()
    private var rates: ExchangeRates!
    private var quicklinks: QuicklinkLibrary!
    private var library: SnippetLibrary!
    private var paster: SnippetPaster!
    private var expander: Expander!
    private var meetings: MeetingCalendar!
    private var browsers: BrowserRouter?
    /// Links that arrived before the settings were read, as when a link starts Capeshift.
    private var earlyLinks = [(urls: [URL], source: String?, choosing: Bool)]()
    private lazy var raycast = RaycastImporter { [unowned self] export, sections in
        await RaycastSettings(
            library: library, quicklinks: quicklinks, expander: expander, keys: keys, history: history, launcher: launcher,
            saveSearch: { [unowned self] in try saveSearch($0) }
        ).add(export, sections)
    }
    private lazy var snippetPanel = SnippetPanel(
        SnippetActions(
            search: { [unowned self] in library.preferences.search($0) },
            use: { [weak self] snippet, context, paste in
                guard let paster = self?.paster else { return }
                Task { paste ? await paster.paste(snippet, context) : await paster.copy(snippet) }
            },
            create: { [weak self] in
                self?.configure(page: .snippets)
                self?.library.create()
            },
            edit: { [weak self] id in
                self?.configure(page: .snippets)
                self?.library.edit(id)
            }, settings: { [weak self] in self?.configure(page: .snippets) }))
    private var assistant: Assistant!
    private var aiCommands: AICommandLibrary!
    private var chats: ChatLibrary!
    private var pages: BrowserPages!
    private lazy var answerPanel = AnswerPanel(
        AnswerActions(
            copy: { [weak self] text in self?.copyAnswer(text) },
            replace: { [weak self] text, context in
                guard let paster = self?.paster else { return }
                Task { await paster.paste(text: text, context) }
            }, settings: { [weak self] in self?.configure(page: .assistant) },
            chat: { [weak self] in self?.presentChat() }))
    private var runtime: Runtime!
    private var keys: HotKeys!
    private let monitor = KeyMonitor()
    private let cleaningPanel = CleaningPanel()
    private var cleaningDuration = CleaningDuration.ask
    private var mouse: MouseController?
    private var mouseSetup: MousePreferences?
    private var layer: Layer!
    private var remapper: Remapper!
    private var issues = [String]()
    private lazy var palette = Palette { [unowned self] query, value in
        guard value.kind == .none else { return launcher.search(query, commands: runtime.catalog, value: value) }
        let found = quicklinks.matches(query)
        let matches = launcher.search(
            query, commands: runtime.catalog, value: value, links: found.links + appleShortcuts.candidates + aiCommands.candidates + audio.candidates,
            keyword: found.keyword, named: found.named)
        if case .number(let port) = PortQuery(query), !launcher.disabled.contains(processManager.id) {
            let info = Descriptor(inspectPort.id, "Inspect TCP Port \(port)", inspectPort.symbol, input: .text)
            return [Candidate(info, value: .text(String(port)))] + matches
        }
        guard query.isEmpty else {
            guard case .answer(let answer) = Calculator.answer(query, rates: rates.rates) else { return matches }
            return [answer.candidate] + matches
        }
        return matches.filter { $0.icon == nil && $0.id != settings.id } + matches.filter { $0.icon != nil }
    }

    private let summon = Descriptor("palette.open", "Open Command Palette", "magnifyingglass", visible: false)
    private let settings = Descriptor(
        "settings.open", "Capeshift Settings", "slider.horizontal.3",
        aliases: ["preferences", "settings", "shortcuts", "keys"], allowsShortcut: false)
    private let browse = Descriptor(
        "clipboard.history", "Clipboard History", "list.clipboard", aliases: ["clipboard", "history", "paste"])
    private let cleanKeyboard = Descriptor(
        "keyboard.clean", "Clean Keyboard…", "keyboard",
        aliases: ["lock keyboard", "clean", "キーボード掃除", "キーボードロック", "清掃"], group: "System")
    private let processManager = Descriptor(
        "system.killProcess", "Process Manager", "waveform.path.ecg",
        aliases: [
            "kill", "kill process", "activity monitor", "force quit", "cpu", "memory", "プロセス", "強制終了",
            "port", "open ports", "kill process by port", "port manager", "lsof", "ポート",
        ], group: "System")
    private let inspectPort = Descriptor(
        "system.inspectTCPPort", "Inspect TCP Port", "network", input: .text, visible: false)
    private let searchSnippets = Descriptor(
        "snippets.search", "Search Snippets", "text.quote", aliases: ["snippet", "snippets", "template"])
    private let chat = Descriptor(
        "chat.open", "AI Chat", "bubble.left.and.bubble.right", aliases: ["chat", "ask", "ai"])
    private let translate = Descriptor(
        AssistantCommand.translate.rawValue, AssistantCommand.translate.title, "character.bubble",
        aliases: ["translate", "translation"])
    private let summarize = Descriptor(
        AssistantCommand.summarize.rawValue, AssistantCommand.summarize.title, "text.line.3.summary",
        aliases: ["summarize", "summary"])
    private let summarizePage = Descriptor(
        AssistantCommand.summarizePage.rawValue, AssistantCommand.summarizePage.title, "doc.text.magnifyingglass",
        aliases: ["summarize", "summary", "web", "browser"])
    private let summarizeVideo = Descriptor(
        AssistantCommand.summarizeVideo.rawValue, AssistantCommand.summarizeVideo.title, "play.rectangle",
        aliases: ["summarize", "summary", "transcript", "captions"])
    private static let copyAnswer = Descriptor(
        "answer.copy", "Copy Answer", "doc.on.doc", input: .text, visible: false, completion: "Copied")
    private let workflows: [(Descriptor, [String])] = [
        (
            Descriptor(
                "screen.preview", "Capture Area", "viewfinder",
                aliases: ["ss", "screenshot", "capture", "scroll"], needsScreen: true),
            ["capture.choose"]
        ),
        (
            Descriptor(
                "screen.text", "Copy Text from Screen", "text.viewfinder",
                aliases: ["ocr", "text", "recognize text", "scan"], needsScreen: true, completion: "Text copied"),
            ["capture.region", "vision.readText", "clipboard.writeText"]
        ),
        (
            Descriptor(
                "screen.copy", "Copy Area to Clipboard", "rectangle.on.rectangle",
                aliases: ["copy", "screenshot", "capture"], needsScreen: true, completion: "Image copied"),
            ["capture.region", "clipboard.writeImage"]
        ),
        (
            Descriptor(
                "image.edit", "Edit Image", "pencil",
                aliases: ["annotate", "draw", "mosaic", "markup"], input: .image),
            ["image.annotate", "overlay.show"]
        ),
        (
            Descriptor(
                "image.text", "Copy Text from Image", "text.viewfinder",
                aliases: ["ocr", "text", "recognize text"], input: .image, completion: "Text copied"),
            ["vision.readText", "clipboard.writeText"]
        ),
        (Calculator.copy, ["clipboard.writeText"]),
        (copyAnswer, ["clipboard.writeText"]),
    ]

    func application(_ application: NSApplication, open urls: [URL]) {
        let sender = NSAppleEventManager.shared().currentAppleEvent?
            .attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value
        let source = sender.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
        let choosing = NSEvent.modifierFlags.contains(.function)
        guard let browsers else { return earlyLinks.append((urls, source, choosing)) }
        browsers.receive(urls, source: source, choosing: choosing)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Text fields follow these, and curly quotes would break templates such as {date format="…"}.
        // Set in Capeshift's own domain, since `register` loses to the system-wide setting.
        for key in ["NSAutomaticQuoteSubstitutionEnabled", "NSAutomaticDashSubstitutionEnabled"] {
            UserDefaults.standard.set(false, forKey: key)
        }
        Appearance.applySaved()
        let show = Action(summon) { [weak self] _, context in
            await self?.present(context)
            return .none
        }
        let configure = Action(settings) { [weak self] _, _ in
            await self?.configure()
            return .none
        }
        let browse = Action(browse) { [weak self] _, context in
            await self?.presentHistory(context)
            return .none
        }
        let clean = Action(cleanKeyboard) { [weak self] _, context in
            try await self?.presentCleaning(context)
            return .none
        }
        let manager = Action(processManager) { [weak self] _, context in
            await self?.presentProcesses(context)
            return .none
        }
        let lookup = Action(inspectPort) { [weak self] value, context in
            guard case .text(let text) = value, case .number(let port) = PortQuery(":" + text) else {
                throw Failure.invalid
            }
            await self?.presentProcesses(context, port: port)
            return .none
        }
        let snippets = Action(searchSnippets) { [weak self] _, context in
            await self?.presentSnippets(context)
            return .none
        }
        let chat = Action(chat) { [weak self] _, _ in
            await self?.presentChat()
            return .none
        }
        let translation = Action(translate) { [weak self] _, context in
            try await self?.answerSelection(context, title: "Translation", loading: "Translating…", markdown: false) {
                try await $0.translate($1, partial: $2)
            }
            return .none
        }
        let summary = Action(summarize) { [weak self] _, context in
            try await self?.answerSelection(context, title: "Summary", loading: "Summarizing…", markdown: true) {
                try await $0.summarize($1, partial: $2)
            }
            return .none
        }
        let pageSummary = Action(summarizePage) { [weak self] _, context in
            await self?.answerPage(context, title: "Summary", loading: "Summarizing…") {
                try await $0.summarizePage($1, partial: $2)
            }
            return .none
        }
        let videoSummary = Action(summarizeVideo) { [weak self] _, context in
            await self?.answerPage(context, title: "Summary", loading: "Summarizing…") {
                try await $0.summarizeVideo($1, partial: $2)
            }
            return .none
        }
        let customCommand = Action(AICommand.run) { [weak self] value, context in
            guard case .text(let id) = value else { throw Failure.invalid }
            try await self?.runAICommand(id, context)
            return .none
        }
        let recognition = Action(recognize.info) { [weak self] value, context in
            guard let self else { throw CancellationError() }
            return try await self.recognizeText(value, context)
        }
        let colors = PickFormat.allCases.map { format in
            Action(format.info) { [weak self] _, context in
                guard let self else { throw CancellationError() }
                try await self.pickColor(format, context)
                return .none
            }
        }
        runtime = Runtime(
            [
                show, configure, browse, snippets, chat, translation, summary, pageSummary, videoSummary, customCommand,
                camera.action, camera.choiceAction, recognition, writeText, writeImage,
                savePNG, editor.action, overlay.action, openApp, toggleApp,
                openQuicklink, runAppleShortcut, manager, lookup, clean,
            ] + WebSearch.allCases.map(\.action) + windows.actions + system.actions + audio.actions + colors, workflows: workflows
        ) {
            await MainActor.run { CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() }
        }
        camera.markup = { AreaMarkup($0) }
        camera.deliver = { [weak self] frame, destination, context in
            guard let self else { return }
            let delivered =
                switch destination {
                case .preview: false
                case .clipboard: await self.perform(Candidate(writeImage.info, value: .image(frame)), context)
                case .file: await self.perform(Candidate(savePNG.info, value: .image(frame)), context)
                }
            // Also keeps the image if saving was canceled.
            if !delivered { _ = try await self.overlay.action.run(.image(frame), context) }
        }
        editor.copy = { [weak self] frame, context in
            await self?.perform(Candidate(writeImage.info, value: .image(frame)), context) ?? false
        }
        editor.save = { [weak self] frame, context in
            await self?.perform(Candidate(savePNG.info, value: .image(frame)), context) ?? false
        }
        system.notice = { [weak self] in self?.desktop.notice($0) }
        issues = runtime.issues
        var recovered = true
        do { try store.recoverSync() } catch {
            recovered = false
            issues.append("Settings recovery failed: " + error.localizedDescription)
        }
        do { launcher.preferences = try store.load("search", default: SearchPreferences()) } catch {
            issues.append(error.localizedDescription)
        }
        var bindings = HotKeys.defaults
        do { bindings = try store.load("shortcuts", default: bindings) } catch {
            issues.append(error.localizedDescription)
        }
        bindings[settings.id] = nil
        var labels = AudioLabels()
        do { labels = try store.loadAudioLabels(default: labels) }
        catch { issues.append(error.localizedDescription) }
        audio.saveLabels = { [store] in try store.save($0, as: "audio-bindings") }
        audio.labelError = { [weak self] in self?.desktop.notice($0, error: true) }
        var disabled = Set<String>()
        do { disabled = try store.load("disabled", default: disabled) } catch {
            issues.append(error.localizedDescription)
        }
        keys = HotKeys(
            bindings, available: shortcutTargets, disabled: disabled,
            save: { [weak self, store] in
                try store.save($0, as: "shortcuts")
                self?.audio.remember(Set($0.keys))
                self?.sync.changed()
            },
            saveDisabled: { [weak self, store, launcher] next in
                try store.save(next, as: "disabled")
                let changed = PickerSettings(disabled: launcher.disabled) != PickerSettings(disabled: next)
                launcher.disabled = next
                if changed { self?.sync.changed(.colorPicker) }
            }
        ) { [weak self] id in
            self?.trigger(id)
        }
        launcher.disabled = keys.disabled
        do { cleaningDuration = try store.load("keyboard-cleaning", default: CleaningDuration.ask) }
        catch { issues.append(error.localizedDescription) }
        cleaningPanel.resume = { [weak monitor] in monitor?.resumeKeyboard() }
        monitor.cleaningStarted = { [weak cleaningPanel] in cleaningPanel?.started($0) }
        monitor.cleaningEnded = { [weak self] error in
            guard let self else { return }
            keys.cleaning = false
            desktop.resumeKeyboard = nil
            let active = cleaningPanel.active
            cleaningPanel.hide()
            if let error {
                desktop.notice(active ? "Keyboard resumed early. " + error : error, error: true)
            } else if active { desktop.notice("Keyboard resumed") }
        }
        keys.intercept = { [weak self] shortcut in
            guard let self else { return false }
            return historyPanel.handle(key: shortcut.key, modifiers: shortcut.modifiers)
                || processPanel.handle(key: shortcut.key, modifiers: shortcut.modifiers)
                || snippetPanel.handle(key: shortcut.key, modifiers: shortcut.modifiers)
                || answerPanel.handle(key: shortcut.key, modifiers: shortcut.modifiers)
        }
        keys.reservedBy = { [weak self] shortcut in
            self?.sync.reservedBy(.init(key: shortcut.key, modifiers: shortcut.modifiers))
        }
        layer = Layer(
            monitor: monitor, tap: summon.id, capture: "screen.preview", text: "screen.text",
            send: { [weak self] in self?.trigger($0) },
            hint: { [weak self] in self?.desktop.layerHint($0) },
            save: { [store] in try store.save($0, as: "layer") })
        layer.onFailure = { [weak self] message in self?.desktop.notice(message, error: true) }
        do {
            if try store.load("layer", default: false) { layer.set(true, restoring: true) }
        } catch { issues.append(error.localizedDescription) }
        var remaps = RemapPreferences()
        do { remaps = try store.load("remaps", default: remaps) } catch {
            issues.append(error.localizedDescription)
        }
        remapper = Remapper(remaps, monitor: monitor) { [weak self, store] in
            try store.save($0, as: "remaps")
            self?.sync.changed()
        }
        remapper.onFailure = { [weak self] message in self?.desktop.notice(message, error: true) }
        remapper.restore()
        var mouseCommands = Set<String>()
        do {
            let recovery = try store.load("mouse-recovery", default: MouseRecovery())
            // Restore hardware independently of a damaged profile. Never save the fallback over it.
            let profile = Result {
                let saved = try store.load("mouse", default: MousePreferences())
                guard saved.valid else { throw Failure.message("Invalid mouse.json. Restore the file and reopen Capeshift.") }
                return saved
            }
            if case .failure(let error) = profile { issues.append(error.localizedDescription) }
            let mousePreferences = (try? profile.get()) ?? MousePreferences()
            mouseCommands = mousePreferences.commandIDs
            mouse = try MouseController(
                mousePreferences, recovery: recovery, monitor: monitor,
                save: { [store, audio] value in
                    _ = try profile.get()
                    try store.save(value, as: "mouse")
                    audio.rememberMouse(value.commandIDs)
                },
                journal: { [store] in try store.save($0, as: "mouse-recovery") },
                recording: { [weak self] in self?.keys.recording != nil || self?.remapper.recording == true || self?.monitor.cleaning == true },
                command: { [weak self] id in
                    guard let self, !keys.disabled.contains(id) else { return }
                    guard let item = keys.target(id), keys.canAssignToMouse(item) else {
                        if AudioDevices.isDeviceTarget(id) {
                            desktop.notice("Audio device disconnected or profile unavailable.", error: true)
                        }
                        return
                    }
                    trigger(id)
                })
            mouseSetup = try store.load("mouse-setup", default: Optional<MousePreferences>.none)
        } catch { issues.append(error.localizedDescription) }
        audio.restore(labels, bound: Set(bindings.keys), mouse: mouseCommands)
        keys.updateTargets(shortcutTargets)
        desktop.pauseMouse = { [weak self] in self?.mouse?.setEnabled(false) }
        desktop.mouseEnabled = { [weak self] in self?.mouse?.enabled == true }
        startRates()
        startQuicklinks()
        startAppleShortcuts()
        startHistory()
        startSnippets()
        startMeetings()
        startAssistant()
        startPages()
        keys.acceptsBoundCommand = { [audio] in audio.contains($0) }
        do { audio.load(try store.load("audio", default: AudioPreferences())) }
        catch { issues.append(error.localizedDescription) }
        audio.save = { [store] in try store.save($0, as: "audio") }
        audio.openSettings = { [weak self] in self?.configure(page: .audio) }
        audio.notice = { [weak self] in self?.desktop.audioNotice($0) }
        audio.changed = { [weak self] in
            guard let self else { return }
            keys.updateTargets(shortcutTargets)
            palette.refresh(warning: shortcutWarning)
        }
        audio.choose = { [weak self] direction, context in
            guard let self else { return }
            audio.reload()
            palette.show(.none, context, warning: shortcutWarning, startInEnglish: launcher.preferences.startInEnglish,
                scope: "Audio " + direction.label,
                choices: { [audio, keys] query in
                    audio.matches(direction, query: query).filter { keys?.disabled.contains($0.id) != true }
                },
                emptyMessage: { [audio] in
                    if let error = audio.error { return error }
                    return audio.matches(direction, query: "").isEmpty
                        ? "No available " + direction.rawValue + " devices." : nil
                })
        }
        let microphone = audio.microphone
        keys.holdID = Microphone.shortcut.id
        keys.holdChanged = { [weak microphone] in microphone?.handle($0) }
        keys.cancelHold = { [weak microphone] in microphone?.interrupt("Shortcut settings changed.") }
        microphone.resetKey = { [weak keys] in keys?.resetHoldKey() }
        microphone.registration = { [weak keys] in keys?.holdRegistration }
        microphone.primaryDown = { [weak keys] in keys?.holdPrimaryDown == true }
        microphone.keyDown = { [weak keys] in keys?.holdDown == true }
        microphone.alert = { [weak self] in self?.desktop.notice($0, error: true) }
        microphone.indicator = { [weak self] in self?.desktop.microphoneIndicator($0, description: $1) }
        desktop.audioProfiles = { [weak self] in
            guard let self else { return [] }
            return audio.profileMenu.filter { !self.keys.disabled.contains($0.id) }
        }
        audio.start()
        let openedByLink = !earlyLinks.isEmpty
        let openedAtLogin = NSAppleEventManager.shared().currentAppleEvent?
            .paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        startBrowsers()
        desktop.open = { [weak self] id in
            guard let self else { return }
            if monitor.cleaning && id == "system.lock" {
                desktop.notice("Resume the keyboard before locking the screen.", error: true)
                return
            }
            trigger(id, fromMenu: true)
        }
        desktop.menuKey = { [weak self] id in
            guard let self else { return nil }
            return id == settings.id ? (",", .command) : keys.menuKey(id)
        }
        desktop.menuHidden = { [launcher] in launcher.disabled.contains($0) }
        desktop.install(menuSections)
        palette.key = { [weak self] id in self?.keys.label(id) }
        palette.run = { [weak self] item, context in self?.execute(item, context) }
        palette.configure = { [weak self] id in self?.configure(id) }
        palette.resolve = { [weak self] in
            guard let self else { return }
            self.configure(page: keys.conflictsOnlyInWindows ? .windows : .commands)
        }
        overlay.actions = runtime.catalog.filter { $0.input == .image }
        overlay.invoke = palette.run
        overlay.showMore = { [weak self] value, context in
            guard let self else { return }
            self.present(context, value: value)
        }
        if !openedByLink && !openedAtLogin { present(Desktop.context()) }
        Task {
            await launcher.refresh()
            keys.updateTargets(shortcutTargets)
            let apps = launcher.apps
            routes = await Task.detached(priority: .utility) {
                let ids = apps.compactMap { app -> (String, String)? in
                    guard let url = app.icon, let id = Bundle(url: url)?.bundleIdentifier else { return nil }
                    return ("app:" + id, app.id)
                }
                return Dictionary(grouping: ids, by: { $0.0 }).compactMapValues { entries in
                    entries.count == 1 ? entries[0].1 : nil
                }
            }.value
            for command in global where command.allowsShortcut && !command.id.hasPrefix("audio.") {
                routes["command:" + command.id] = command.id
            }
            if recovered { sync.start() }
            palette.refresh(warning: shortcutWarning)
        }
    }

    private func startRates() {
        var saved: SavedRates?
        do { saved = try store.load("rates", default: saved) } catch { issues.append(error.localizedDescription) }
        rates = ExchangeRates(saved) { [store] in try store.save($0, as: "rates") }
        rates.changed = { [weak self] in
            guard let self else { return }
            palette.refresh(warning: shortcutWarning)
        }
        palette.typed = { [rates] in if Calculator.usesRates($0) { rates?.refresh() } }
        palette.status = { [rates] query in
            guard let rates, Calculator.answer(query, rates: rates.rates) == .needsRates else { return nil }
            return rates.status
        }
    }

    private func startAppleShortcuts() {
        appleShortcuts.changed = { [weak self] in
            guard let self else { return }
            keys.updateTargets(shortcutTargets)
            palette.refresh(warning: shortcutWarning)
        }
        refreshAppleShortcuts()
    }

    /// Reads them in the background, so that the palette and the settings open at once.
    private func refreshAppleShortcuts() { Task { await appleShortcuts.refresh() } }

    private func startQuicklinks() {
        var preferences: QuicklinkPreferences?
        var issue: String?
        do { preferences = try store.load("quicklinks", default: QuicklinkPreferences()) } catch {
            issue = error.localizedDescription
            issues.append(error.localizedDescription)
        }
        quicklinks = QuicklinkLibrary(
            preferences, issue: issue, reserved: { [launcher] in launcher.preferences.reservedWords }
        ) { [weak self, store] in
            try store.save($0, as: "quicklinks")
            self?.sync.changed()
        }
    }

    private func startHistory() {
        var preferences: HistoryPreferences?
        do { preferences = try store.load("history", default: HistoryPreferences()) } catch {
            issues.append(error.localizedDescription)
        }
        history = ClipboardHistory(preferences) { [store] in try store.save($0, as: "history") }
        watcher = ClipboardWatcher { [history] in await history?.record($0, source: $1, at: $2) }
        history.recorded = { [weak self] in self?.historyPanel.refresh() }
        history.changed = { [weak self] in self?.updateWatcher() }
        updateWatcher()
        Task { [history] in await history?.start() }
    }

    private func startSnippets() {
        var preferences: SnippetPreferences?
        var issue: String?
        do { preferences = try store.load("snippets", default: SnippetPreferences()) } catch {
            issue = error.localizedDescription
            issues.append(error.localizedDescription)
        }
        library = SnippetLibrary(preferences, issue: issue) { [weak self, store] in
            try store.save($0, as: "snippets")
            self?.sync.changed()
        }
        paster = SnippetPaster(watcher: watcher) { [weak self] in self?.desktop.notice($0, error: $1) }
        paster.cleaning = { [weak monitor] in monitor?.cleaning == true }
        expander = Expander(monitor: monitor) { [weak self] in try self?.library.setEnabled($0) }
        expander.onMatch = { [weak self] keyword in
            guard let self, let paster, let expander else { return }
            let snippet = library.preferences.snippets.first { $0.keyword == keyword }
            Task { await paster.expand(keyword, snippet, with: expander) }
        }
        expander.onFailure = { [weak self] message in self?.desktop.notice(message, error: true) }
        library.changed = { [weak self] in self?.updateExpander() }
        updateExpander()
        expander.restore(library.preferences.enabled)
    }

    private func startMeetings() {
        var preferences = MeetingPreferences()
        do { preferences = try store.load("calendar", default: preferences) } catch {
            issues.append(error.localizedDescription)
        }
        meetings = MeetingCalendar(preferences) { [store] in try store.save($0, as: "calendar") }
        meetings.applyShadow = applyPanelShadow
        meetings.notice = { [weak self] in self?.desktop.notice($0, error: true) }
        meetings.asking = { [weak self] in self?.desktop.keepSettingsInFront($0) }
        meetings.openSettings = { [weak self] in self?.configure(page: .calendar) }
        meetings.start()
    }

    private func startAssistant() {
        var preferences: AssistantPreferences?
        var issue: String?
        do { preferences = try store.load("assistant", default: AssistantPreferences()) } catch {
            issue = error.localizedDescription
            issues.append(error.localizedDescription)
        }
        assistant = Assistant(preferences, issue: issue) { [weak self, store] in
            try store.save($0, as: "assistant")
            self?.sync.changed()
        }
        chats = ChatLibrary(assistant, files: ChatFiles())
        chats.changed = { [weak self] in self?.sync.chatsChanged() }
        sync.exchangeChats = { [chats] in try await chats?.sync(with: $0) }
        startAICommands()
    }

    private func presentChat() {
        guard let assistant, let chats else { return }
        Task { await assistant.refreshModels() }
        desktop.showChat {
            ChatView(
                chats, assistant, render: { chatText($0, partial: $1, scale: $2) },
                copy: { [weak self] text in self?.copyAnswer(text) },
                settings: { [weak self] in self?.configure(page: .assistant) },
                syncs: { [weak self] in self?.sync.sharesChats == true })
        }
    }

    private func copyAnswer(_ text: String) {
        Task { await perform(Candidate(Self.copyAnswer, value: .text(text)), Desktop.context()) }
    }

    private func startAICommands() {
        var preferences: AICommandPreferences?
        var issue: String?
        do { preferences = try store.load("ai-commands", default: AICommandPreferences()) } catch {
            issue = error.localizedDescription
            issues.append(error.localizedDescription)
        }
        aiCommands = AICommandLibrary(
            preferences, issue: issue,
            remove: { [weak self, store] id, next in
                try self?.keys.release(id) { shortcuts in
                    guard let shortcuts else { return try store.save(next, as: "ai-commands") }
                    try store.saveTogether(["ai-commands", "shortcuts"]) {
                        try $0.save(next, as: "ai-commands")
                        try $0.save(shortcuts, as: "shortcuts")
                    }
                }
                self?.sync.changed()
            }
        ) { [weak self, store] in
            try store.save($0, as: "ai-commands")
            self?.sync.changed()
        }
        aiCommands.changed = { [weak self] in
            guard let self else { return }
            keys.updateTargets(shortcutTargets)
            palette.refresh(warning: shortcutWarning)
        }
        keys.updateTargets(shortcutTargets)
    }

    private func startPages() {
        var preferences: PagePreferences?
        var issue: String?
        do { preferences = try store.load("pages", default: PagePreferences()) } catch {
            issue = error.localizedDescription
            issues.append(error.localizedDescription)
        }
        pages = BrowserPages(preferences, issue: issue) { [store] in try store.save($0, as: "pages") }
    }

    private func startBrowsers() {
        var preferences = BrowserPreferences()
        do { preferences = try store.load("browsers", default: preferences) } catch {
            issues.append(error.localizedDescription)
        }
        let router = BrowserRouter(preferences) { [weak self, store] in
            try store.save($0, as: "browsers")
            self?.sync.changed()
        }
        router.notice = { [weak self] in self?.desktop.notice($0, error: true) }
        router.asking = { [weak self] in self?.desktop.keepSettingsInFront($0) }
        browsers = router
        for link in earlyLinks { router.receive(link.urls, source: link.source, choosing: link.choosing) }
        earlyLinks = []
    }

    private func updateExpander() {
        expander.keywords = Set(library.preferences.snippets.compactMap(\.keyword))
        expander.excluded = Set(library.preferences.excluded)
    }

    private func presentCleaning(_ context: Invocation) async throws {
        guard !launcher.disabled.contains(cleanKeyboard.id) else { return }
        if monitor.cleaning { cleaningPanel.show(on: context.display); return }
        var duration = cleaningDuration
        if duration == .ask {
            let choices = CleaningDuration.allCases.filter { $0 != .ask }
            guard let index = await cleaningPanel.choose(
                choices.map(\.label), selected: choices.firstIndex(of: .minute) ?? 0, on: context.display)
            else { throw CancellationError() }
            duration = choices[index]
        }
        guard keys.recording == nil, !remapper.recording, !paster.busy else {
            throw Failure.message("Finish recording or pasting before cleaning the keyboard.")
        }
        try monitor.clean(duration)
        keys.cleaning = true
        desktop.resumeKeyboard = cleaningPanel.resume
        cleaningPanel.show(on: context.display)
    }

    private func presentProcesses(_ context: Invocation, port: Int? = nil) {
        guard !launcher.disabled.contains(processManager.id) else { return }
        processPanel.show(context, ports: port != nil, port: port) { [weak self] in self?.desktop.notice($0) }
    }

    private func presentSnippets(_ context: Invocation) { snippetPanel.show(context) }

    private typealias Ask = @MainActor (Assistant, String, @escaping Assistant.Partial) async throws -> AssistantAnswer

    private func runAICommand(_ id: String, _ context: Invocation) async throws {
        let command = try aiCommands.command(id)
        let loading = "Working…"
        let ask: Ask = { try await $0.run(command, on: $1, partial: $2) }
        switch command.input {
        case .selection:
            try await answerSelection(
                context, title: command.name, loading: loading, automatic: command.output == .replace,
                markdown: command.output == .show, ask: ask)
        case .page: answerPage(context, title: command.name, loading: loading, ask: ask)
        }
    }

    /// Shows what the model answers about the selected text. `automatic` then puts the answer in its place.
    private func answerSelection(
        _ context: Invocation, title: String, loading: String, automatic: Bool = false, markdown: Bool,
        ask: @escaping Ask
    ) async throws {
        guard assistant.preferences.enabled else { return configure(page: .assistant) }
        // The panel takes the keyboard, so ⌘C has to reach the app before it opens.
        guard let text = try await selection(context) else { throw Failure.message("Select some text first.") }
        answerPanel.show(context, title: title, loading: loading, replaces: true, automatic: automatic, markdown: markdown) {
            [assistant, chats] partial in
            guard let assistant, let chats else { throw CancellationError() }
            let answer = try await ask(assistant, text, partial)
            return PanelAnswer(answer.text, keep: automatic ? nil : { try chats.start(from: answer) })
        }
    }

    /// Shows what the model answers about the page in the browser.
    private func answerPage(_ context: Invocation, title: String, loading: String, ask: @escaping Ask) {
        guard pages.preferences.enabled else {
            configure(page: .assistant, scrollTo: PageSettings.row)
            return desktop.notice("Turn on Read Pages with Raycast Companion first.")
        }
        let app = context.frontPID.flatMap { NSRunningApplication(processIdentifier: $0) }?.bundleIdentifier
        answerPanel.show(context, title: title, loading: loading, replaces: false, markdown: true) {
            [pages, assistant, chats] partial in
            guard let pages, let assistant, let chats else { throw CancellationError() }
            let answer = try await ask(assistant, pages.readPage(in: app), partial)
            return PanelAnswer(answer.text, keep: { try chats.start(from: answer) })
        }
    }

    /// The text selected in the app that was in front when the command started.
    private func selection(_ context: Invocation) async throws -> String? {
        guard let pid = context.frontPID, pid != ProcessInfo.processInfo.processIdentifier else { return nil }
        if let text = try selectedText(in: pid) { return text }
        // Some apps, such as browsers, may only give the selection as a copy.
        guard canPaste(into: context) else { return nil }
        return try await watcher.copiedText { [monitor] in
            guard !monitor.cleaning else { throw CancellationError() }
            try sendCopy()
        }
    }

    private func presentHistory(_ context: Invocation, deleting: Bool = false) async {
        // Include a copy made since the last check.
        await watcher.poll()
        historyPanel.show(
            context, notice: history.notice(blocked: clipboardAccessBlocked), deleting: deleting)
    }

    private func use(_ entry: ClipboardEntry, _ context: Invocation, paste: Bool) {
        Task {
            do {
                guard let content = try await history.store.content(entry.id) else {
                    throw Failure.message("This entry is no longer in your history.")
                }
                try await watcher.write(content, source: entry.source)
                if paste { self.paste(context) } else { desktop.notice("Copied") }
                try await history.store.touch(entry.id)
            } catch {
                desktop.notice(error.localizedDescription, error: true)
            }
        }
    }

    private func paste(_ context: Invocation) {
        var unsent: (message: String, error: Bool)?
        if !monitor.cleaning, canPaste(into: context) {
            do { try sendPaste() } catch { unsent = unsentPaste(error) }
        } else {
            unsent = unsentPaste()
        }
        if let unsent { desktop.notice(unsent.message, error: unsent.error) }
    }

    private func updateWatcher() {
        watcher.excluded = Set(history.preferences.excluded)
        if history.recording { watcher.start() } else { watcher.stop() }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        monitor.resumeKeyboard()
        audio.microphone.stop()
        guard let mouse else { return .terminateNow }
        mouse.terminate { DispatchQueue.main.async { sender.reply(toApplicationShouldTerminate: true) } }
        return .terminateLater
    }

    private var global: [Descriptor] { [summon] + runtime.catalog.filter { $0.input == .none } }

    private var menuSections: [[Descriptor]] {
        [
            [Descriptor(summon.id, "Open Capeshift", summon.symbol)],
            global.filter { command in workflows.contains { $0.0.id == command.id } },
            [browse, searchSnippets, chat],
            global.filter { $0.group != nil },
            [Descriptor(settings.id, "Settings…", "gearshape")],
        ]
    }

    private var shortcutTargets: [Candidate] {
        // The AI commands are read after the keys are set up.
        global.map { Candidate($0) } + launcher.apps + appleShortcuts.candidates + (aiCommands?.candidates ?? []) + audio.shortcutTargets
    }

    private var shortcutWarning: String? {
        keys.hasConflict ? "Some shortcuts are unavailable. Open Settings" : nil
    }

    private func present(_ context: Invocation, value: Value = .none) {
        if value.kind == .none { refreshAppleShortcuts() }
        let preferences = launcher.preferences
        palette.show(
            value, context, warning: value.kind == .none ? shortcutWarning : nil,
            webEnabled: preferences.webEnabled, startInEnglish: preferences.startInEnglish)
    }

    fileprivate func configure(
        _ requested: String? = nil, page requestedPage: SettingsPage? = nil, scrollTo row: String? = nil
    ) {
        palette.hide()
        guard let keys, let layer, let remapper, let history, let library, let quicklinks, let expander, let meetings,
            let browsers, let assistant, let aiCommands, let pages
        else { return }
        let page = requestedPage ?? requested.map { keys.isWindowCommand($0) ? .windows : .commands }
        if let requested { keys.requested = requested }
        sync.settingsOpened()
        refreshAppleShortcuts()
        desktop.configure(
            issues: issues, requestedPage: page, item: requested ?? row,
            shortcuts: keys.$targets.map { targets in
                targets.map { SettingsMatch(shortcut: $0, isWindowCommand: keys.isWindowCommand($0.id)) }
            }.eraseToAnyPublisher(),
            prompt: SettingsSheets(sync: sync, raycast: raycast)
        ) {
            [
                weak self, keys, layer, remapper, history, library, quicklinks, expander, launcher, raycast, sync, meetings,
                browsers, assistant, aiCommands, pages, audio, store
            ] section, selected in
            switch section {
            case .commands: ShortcutSettings(keys, selected: selected)
            case .audio:
                AudioSettings(audio, release: { id, next in
                    try keys.release(id) { shortcuts in
                        guard let shortcuts else { return try store.save(next, as: "audio") }
                        try store.saveTogether(["audio", "shortcuts"]) {
                            try $0.save(next, as: "audio")
                            try $0.save(shortcuts, as: "shortcuts")
                        }
                    }
                }) {
                    self?.desktop.closeSettings(ifShowing: .audio)
                }
                Section {
                    CommandShortcuts(keys, ids: [Microphone.shortcut.id, "audio.settings", "audio.chooseOutput", "audio.chooseInput", "audio.toggleInputMute"])
                } header: { Text("Shortcuts") } footer: {
                    Text("Microphone mute affects the default input. Apps using another microphone may still hear you. Assign device and linked shortcuts in Apps & Commands → Audio.")
                }
            case .windows: WindowSettings(keys, preset: Self.magnetShortcuts, selected: selected)
            case .search:
                SyncedSearchSettings(sync: sync, launcher: launcher) { try self?.saveSearch($0) }
            case .calendar: MeetingSettings(meetings)
            case .browsers:
                BrowserSettings(browsers) {
                    ExcludedApps($0, title: "Opened From", prompt: "Add", change: $1, failure: $2)
                }
            case .clipboard:
                HistorySettings(
                    history,
                    notice: {
                        ClipboardAccessNotice(
                            "macOS is blocking clipboard access. Always allow Capeshift to save your history.",
                            blocked: { clipboardAccessBlocked })
                    }, exclusions: { ExcludedApps($0, change: $1, failure: $2) },
                    deleteEntries: { [weak self] in
                        Task { await self?.presentHistory(Desktop.context(), deleting: true) }
                    })
            case .colorPicker:
                Section {
                    CommandShortcuts(keys, ids: PickFormat.allCases.map(\.rawValue))
                } header: {
                    Text("Formats & Shortcuts")
                } footer: {
                    Text("Uncheck a format to hide it from the palette and menu bar and disable its shortcut.")
                }
                Section {
                    Button("Open Clipboard Settings…") { self?.configure(page: .clipboard) }
                } footer: {
                    Text("Turn on Save Clipboard History to see color swatches beside copied values.")
                }
            case .snippets:
                ExpansionSettings(expander)
                SnippetSettings(
                    library, openRaycastExport: { try raycast.open($0) },
                    notice: {
                        ClipboardAccessNotice(
                            "macOS is blocking clipboard access. Your previous clipboard can’t be restored after a paste.",
                            blocked: { clipboardAccessBlocked })
                    }, exclusions: { ExcludedApps($0, change: $1, failure: $2) })
            case .quicklinks: QuicklinkSettings(quicklinks, openRaycastExport: { try raycast.open($0) })
            case .assistant:
                AssistantSettings(assistant, commands: aiCommands)
                PageSettings(pages)
            case .sync: SyncSettings(sync)
            case .mouse:
                if let mouse = self?.mouse {
                    MouseSettings(mouse, keys: keys, remapper: remapper, setup: self?.mouseSetup)
                } else {
                    Text("Mouse settings could not be loaded.")
                }
            case .keyboard:
                RemapSettings(remapper, keys: keys)
                LayerSettings(layer)
                CleaningSettings(self?.cleaningDuration ?? .ask) { [weak self] duration in
                    try store.save(duration, as: "keyboard-cleaning")
                    self?.cleaningDuration = duration
                }
            case .general, .appearance: EmptyView()
            }
        }
    }

    private func saveSearch(_ preferences: SearchPreferences) throws {
        // Only changed keywords, so that a clash caused by sync doesn't block the other settings.
        let changed = preferences.keywords.filter { launcher.preferences.keywords[$0.key] != $0.value }.values
        guard quicklinks.keywords.isDisjoint(with: changed) else {
            throw CommandAPI.Failure.message("This keyword is used by a quicklink.")
        }
        try store.save(preferences, as: "search")
        launcher.preferences = preferences
        sync.changed()
    }

    private static var magnetShortcuts: HotKeys.Bindings {
        WindowLayout.magnetKeys.compactMapValues {
            try? SyncProfile.Key(key: $0.key, modifiers: $0.modifiers).shortcut()
        }
    }

    private func localProfile(_ sections: Set<SyncProfile.Section>) throws -> SyncProfile {
        // Read only what is synced, so that another unreadable file doesn’t stop it.
        var profile = try SyncedFeatures(store, sections).shared(sections)
        if sections.contains(.search) {
            let search = try store.load("search", default: SearchPreferences())
            try search.validate()
            profile.search = search.shared
        }
        if sections.contains(.shortcuts) {
            let bindings = try store.load("shortcuts", default: HotKeys.defaults)
            // The keys of AI commands are shared even if a command isn’t here, so that deleting one frees its key.
            var paths = routes
            for path in bindings.keys { if let id = AICommand.syncedKeyID(for: path) { paths[id] = path } }
            profile.shortcuts = paths.compactMapValues { path in
                bindings[path].map { SyncProfile.Key(key: $0.key, modifiers: $0.modifiers) }
            }
        }
        return profile
    }

    /// Saves every section of the profile together, then updates the features.
    private func apply(_ profile: SyncProfile, commit: ((Store) throws -> Void) throws -> Void) throws {
        guard let browsers, let assistant, let aiCommands else { throw CommandAPI.Failure.message("Capeshift is still starting. Try again.") }
        let search = try profile.search.map { try SearchPreferences($0) }
        var bindings = HotKeys.Bindings()
        if let shortcuts = profile.shortcuts {
            bindings = try store.load("shortcuts", default: HotKeys.defaults)
            for (path, old) in sync.retiredBindings where keys.target(path) == nil {
                if bindings[path]?.key == old.key && bindings[path]?.modifiers == old.modifiers {
                    bindings[path] = nil
                }
            }
            for (id, path) in routes { bindings[path] = try shortcuts[id]?.shortcut() }
            for path in bindings.keys where AICommand.syncedKeyID(for: path) != nil { bindings[path] = nil }
            for (id, key) in shortcuts {
                if let path = AICommand.candidateID(forSyncedKey: id) { bindings[path] = try key.shortcut() }
            }
        }
        let current = SyncedFeatures(
            disabled: keys.disabled, snippets: library.preferences, quicklinks: quicklinks.preferences, remaps: remapper.preferences,
            browsers: browsers.preferences, assistant: assistant.preferences, aiCommands: aiCommands.preferences)
        let features = try SyncedFeatures(profile, over: current)
        let sections = profile.sections
        // Each one updates only after the settings are saved, so a failure leaves all of them unchanged.
        var updates = [(() throws -> Void) throws -> Void]()
        let disabled = sections.contains(.colorPicker) ? features.disabled : nil
        if sections.contains(.shortcuts) || disabled != nil {
            let incoming = sections.contains(.shortcuts) ? bindings : nil
            updates.append { [keys] in try keys!.replaceBindings(incoming, disabled: disabled, commit: $0) }
        }
        if sections.contains(.snippets) { updates.append { [library] in try library!.replace(features.snippets, commit: $0) } }
        if sections.contains(.quicklinks) {
            updates.append { [quicklinks] in try quicklinks!.replace(features.quicklinks, commit: $0) }
        }
        if sections.contains(.remaps) { updates.append { [remapper] in try remapper!.replace(features.remaps, commit: $0) } }
        if sections.contains(.browsers) { updates.append { try browsers.replace(features.browsers, commit: $0) } }
        if sections.contains(.assistant) {
            updates.append { try assistant.replace(features.assistant, commit: $0) }
            updates.append { try aiCommands.replace(features.aiCommands, commit: $0) }
        }
        func run(_ updates: ArraySlice<(() throws -> Void) throws -> Void>, _ save: () throws -> Void) throws {
            guard let update = updates.first else { return try save() }
            try update { try run(updates.dropFirst(), save) }
        }
        try run(updates[...]) {
            try commit { store in
                if let search { try store.save(search, as: "search") }
                if sections.contains(.shortcuts) { try store.save(bindings, as: "shortcuts") }
                try features.save(sections, to: store)
            }
        }
        if let disabled { launcher.disabled = disabled }
        if let search { launcher.preferences = search }
        // Only now, because the keys above are replaced last.
        if sections.contains(.assistant) { keys.updateTargets(shortcutTargets) }
        palette.refresh(warning: shortcutWarning)
    }

    private func trigger(_ id: String, fromMenu: Bool = false) {
        guard fromMenu || !monitor.cleaning else { return }
        guard let item = keys.target(id) ?? global.first(where: { $0.id == id }).map({ Candidate($0) }) else {
            return
        }
        let context = Desktop.context()
        if id != summon.id { palette.hide() }
        processPanel.hide()
        if id != browse.id { historyPanel.hide() }
        if id != searchSnippets.id { snippetPanel.hide() }
        answerPanel.hide()
        let target = item.value.kind == .app ? Candidate(toggleApp.info, value: item.value) : item
        execute(target, context)
    }

    private func pickColor(_ format: PickFormat, _ context: Invocation) async throws {
        guard !keys.disabled.contains(format.rawValue) else { throw CancellationError() }
        var invocation = context
        invocation.clipboardChangeCount = clipboardRevision
        let text = try await sampler.pick(format)
        _ = try await writeText.run(.text(text), invocation)
        desktop.notice("Copied \(text)")
        await watcher.poll()
    }

    private func recognizeText(_ value: Value, _ context: Invocation) async throws -> Value {
        let id = context.executionID
        try desktop.beginRecognition { [runtime] in
            Task { await runtime?.cancel(id) }
        }
        defer { desktop.endRecognition() }
        return try await recognize.run(value, context)
    }

    private func execute(_ item: Candidate, _ context: Invocation) {
        var invocation = context
        if workflows.contains(where: { $0.0.id == item.info.id && $0.1.contains(recognize.info.id) }) {
            invocation.clipboardChangeCount = clipboardRevision
        }
        Task { await perform(item, invocation) }
    }

    /// Runs the command, reports the outcome to the user and returns whether it succeeded.
    private func perform(_ item: Candidate, _ context: Invocation) async -> Bool {
        if let question = item.info.confirmation {
            guard await confirmation.ask(question, on: context.display) else { return false }
        }
        do {
            let result = try await runtime.execute(item.info.id, value: item.value, context: context)
            launcher.record(item, result: result)
            if let message = item.info.completion { desktop.notice(message) }
            return true
        } catch is CancellationError {
            return false
        } catch Failure.permission, Failure.accessibility, Failure.automation {
            configure(page: .general, scrollTo: Desktop.permissions)
        } catch {
            desktop.notice(error.localizedDescription, error: true)
        }
        return false
    }
}

private extension SyncProfile.Key {
    @MainActor func shortcut() throws -> Shortcut {
        try Shortcut.synced(key: key, modifiers: modifiers)
    }
}

private extension SearchPreferences.Mode {
    var syncID: String {
        switch self {
        case .always: "always"
        case .fallback: "fallback"
        case .keyword: "keyword"
        case .off: "off"
        }
    }
}

private extension SearchPreferences {
    var shared: SyncProfile.Search {
        .init(mode: mode.syncID, engine: engine.rawValue.lowercased(),
              keywords: Dictionary(uniqueKeysWithValues: keywords.map { ($0.key.lowercased(), $0.value) }),
              startInEnglish: startInEnglish)
    }

    init(_ shared: SyncProfile.Search) throws {
        self.init()
        guard let mode = Mode.allCases.first(where: { $0.syncID == shared.mode }),
              let engine = WebSearch.allCases.first(where: { $0.rawValue.lowercased() == shared.engine }),
              shared.keywords.count == WebSearch.allCases.count else {
            throw CommandAPI.Failure.message("Unsupported search settings.")
        }
        self.mode = mode
        self.engine = engine
        startInEnglish = shared.startInEnglish
        for item in WebSearch.allCases { keywords[item.rawValue] = shared.keywords[item.rawValue.lowercased()] }
        try validate()
    }
}

/// The sheets that belong to the whole settings window.
private struct SettingsSheets: ViewModifier {
    let sync: SettingsSync
    let raycast: RaycastImporter

    func body(content: Content) -> some View { content.raycastImport(raycast).modifier(SyncReviewSheet(sync)) }
}

private struct SyncedSearchSettings: View {
    @ObservedObject var sync: SettingsSync
    let launcher: Launcher
    let save: (SearchPreferences) throws -> Void

    var body: some View {
        SearchSettings(launcher.preferences, editing: sync.setEditing, save: save).id(sync.generation)
    }
}
