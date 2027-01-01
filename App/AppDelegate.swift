import Annotation
import AppKit
import AppShell
import AppleShortcuts
import Assistant
import Audio
import Browsers
import Calculator
import Capture
import Carbon
import Clipboard
import CommandAPI
import CommandRuntime
import ImageAccess
import Input
import Launcher
import Meetings
import OCR
import Overlay
import Preferences
import Quicklinks
import RaycastImport
import SettingsBridge
import SystemCommands
import WindowLayout

extension ProcessSnapshot: @retroactive ProcessItem {}

/// Creates the features and connects them with each other, the palette and the menu bar.
@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private let saved = SavedSettings()
    private let menu = StatusMenu()
    private let notices = Notices()
    private let appWindows = AppWindows()
    private let recognitionPanel = RecognitionPanel()
    private let launcher = Launcher()
    private let monitor = KeyMonitor()
    private let appleShortcuts = AppleShortcutLibrary()
    private let camera = Camera()
    private let editor = AnnotationEditor()
    private let overlay = OverlayController()
    private let windows = WindowLayout()
    private let system = SystemCommands()
    private let panels = PanelHost()
    private lazy var confirmation = ConfirmationPanel(panels)
    private lazy var processPanel = ProcessPanel<ProcessSnapshot>(panels) { [weak self] in self?.configure() }

    // Set while the app starts, in this order.
    private var keys: HotKeys!
    private var keyboard: KeyboardFeature!
    private var mouse: MouseFeature!
    private var audio: AudioFeature!
    private var rates: ExchangeRates!
    private var quicklinks: QuicklinkLibrary!
    private var clipboard: ClipboardFeature!
    private var ai: AIFeature!
    private var meetings: MeetingCalendar!
    private var runtime: Runtime!
    private var browsers: BrowserRouter?
    private var synced: SyncedSections!
    /// Nil until everything has started.
    private var pages: SettingsPages?

    /// Links that arrived before the settings were read, as when a link starts Capeshift.
    private var earlyLinks = [(urls: [URL], source: String?, choosing: Bool)]()
    /// The item on this Mac for each ID in synced shortcuts.
    private var routes = [String: String]()
    private lazy var sync = SettingsSync(
        store: saved.store, read: { [unowned self] in try synced.read($0) },
        validate: { [unowned self] in try synced.validate($0) }, route: { [unowned self] in synced.route($0) },
        label: { (try? $0.shortcut().label) ?? "Unavailable" }, occupied: { [unowned self] in synced.editing },
        apply: { [unowned self] profile, commit in
            try synced.apply(profile, commit: commit)
            // Only now, because the keys above are replaced last.
            if profile.sections.contains(.assistant) { keys.updateTargets(shortcutTargets) }
            palette.refresh(warning: shortcutWarning)
        })
    private lazy var palette = Palette(panels) { [unowned self] in candidates($0, $1) }

    func application(_ application: NSApplication, open urls: [URL]) {
        let sender = NSAppleEventManager.shared().currentAppleEvent?
            .attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value
        let source = sender.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
        let choosing = NSEvent.modifierFlags.contains(.function)
        guard let browsers else { return earlyLinks.append((urls, source, choosing)) }
        browsers.receive(urls, source: source, choosing: choosing)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        monitor.resumeKeyboard()
        audio?.devices.microphone.stop()
        guard let controller = mouse?.controller else { return .terminateNow }
        controller.terminate { DispatchQueue.main.async { sender.reply(toApplicationShouldTerminate: true) } }
        return .terminateLater
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let recovered = saved.recover()
        launcher.preferences = saved.load("search", default: SearchPreferences())
        // Text fields follow these, and curly quotes would break templates such as {date format="…"}.
        // Set in Capeshift's own domain, since `register` loses to the system-wide setting.
        for key in ["NSAutomaticQuoteSubstitutionEnabled", "NSAutomaticDashSubstitutionEnabled"] {
            UserDefaults.standard.set(false, forKey: key)
        }
        Appearance.applySaved()

        // The features only read their settings here. They start further below, once the keys have their targets.
        createFeatures()
        createRuntime()
        connectImages()
        keys.updateTargets(shortcutTargets)
        keyboard.start()
        startMouse()
        startRates()
        startAppleShortcuts()
        clipboard.start()
        startMeetings()
        startAudio()

        let openedByLink = !earlyLinks.isEmpty
        let openedAtLogin = NSAppleEventManager.shared().currentAppleEvent?
            .paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        startBrowsers()
        connectMenu()
        connectPalette()
        if !openedByLink && !openedAtLogin { togglePalette(.current()) }
        Task {
            await launcher.refresh()
            keys.updateTargets(shortcutTargets)
            routes = await syncRoutes()
            if recovered { sync.start() }
            palette.refresh(warning: shortcutWarning)
        }
    }

    // MARK: Start

    private func createFeatures() {
        var bindings = saved.load("shortcuts", default: HotKeys.defaults)
        bindings[Commands.settings.id] = nil
        let keys = makeKeys(bindings)
        self.keys = keys
        launcher.disabled = keys.disabled
        let changed: (SyncProfile.Section) -> Void = { [weak self] in self?.sync.changed($0) }
        keyboard = KeyboardFeature(
            saved, monitor: monitor, keys: keys, launcher: launcher, notices: notices, menu: menu,
            panels: panels, send: { [weak self] in self?.trigger($0) }, changed: changed)
        keyboard.busy = { [weak self] in self?.clipboard.pasting == true }
        mouse = MouseFeature(saved)
        audio = AudioFeature(
            saved, keys: keys, notices: notices, menu: menu, panels: panels, bound: Set(bindings.keys),
            mouse: mouse.commandIDs)
        let links = saved.loadOptional("quicklinks", default: QuicklinkPreferences())
        quicklinks = QuicklinkLibrary(
            links.value, issue: links.issue, reserved: { [launcher] in launcher.preferences.reservedWords }
        ) { [saved] in
            try saved.store.save($0, as: "quicklinks")
            changed(.quicklinks)
        }
        clipboard = ClipboardFeature(
            saved, monitor: monitor, launcher: launcher, notices: notices, panels: panels, changed: changed)
        clipboard.configure = { [weak self] in self?.configure(page: $0) }
        ai = AIFeature(
            saved, notices: notices, windows: appWindows, panels: panels, changed: changed
        ) { [saved, keys] id, next in
            try saved.save(next, as: "ai-commands", releasing: id, from: keys)
            changed(.assistant)
            changed(.shortcuts)
        }
        connectAI()
    }

    /// The keys have no targets yet, because the commands need the features first.
    private func makeKeys(_ bindings: HotKeys.Bindings) -> HotKeys {
        let keys = HotKeys(
            bindings, available: [], disabled: saved.load("disabled", default: []),
            save: { [weak self, saved] in
                try saved.store.save($0, as: "shortcuts")
                self?.audio.devices.remember(Set($0.keys))
                self?.sync.changed(.shortcuts)
            },
            saveDisabled: { [weak self, saved, launcher] next in
                try saved.store.save(next, as: "disabled")
                let changed = PickerSettings(disabled: launcher.disabled) != PickerSettings(disabled: next)
                launcher.disabled = next
                if changed { self?.sync.changed(.colorPicker) }
            }
        ) { [weak self] in self?.trigger($0) }
        keys.intercept = { [panels] in panels.handle(key: $0.key, modifiers: $0.modifiers) }
        keys.reservedBy = { [weak self] in self?.sync.reservedBy(.init(key: $0.key, modifiers: $0.modifiers)) }
        return keys
    }

    private func connectAI() {
        ai.selection = { [clipboard] in try await clipboard?.selection($0) }
        ai.paste = { [clipboard] in clipboard?.paste($0, $1) }
        ai.copy = { [weak self] text in
            Task { await self?.perform(Candidate(Commands.copyAnswer, value: .text(text)), .current()) }
        }
        ai.configure = { [weak self] in self?.configure(page: .assistant, scrollTo: $0) }
        ai.sharesChats = { [weak self] in self?.sync.sharesChats == true }
        ai.chats.changed = { [weak self] in self?.sync.chatsChanged() }
        ai.commands.changed = { [weak self] in self?.updateTargets() }
        sync.exchangeChats = { [chats = ai.chats] in try await chats.sync(with: $0) }
    }

    private func createRuntime() {
        let manager = [
            Action(Commands.processes, by: self) { app, context in app.presentProcesses(context) },
            Action(Commands.inspectPort) { [weak self] value, context in
                guard case .text(let text) = value, case .number(let port) = PortQuery(":" + text) else {
                    throw Failure.invalid
                }
                await self?.presentProcesses(context, port: port)
                return .none
            },
        ]
        var actions = [
            Action(Commands.openPalette, by: self) { app, context in app.togglePalette(context) },
            Action(Commands.settings, by: self) { app, _ in app.configure() },
        ]
        actions += clipboard.actions + ai.actions
        actions += [camera.action, camera.choiceAction, recognition, writeText, writeImage, savePNG]
        actions += [editor.action, overlay.action, openApp, toggleApp, openQuicklink, runAppleShortcut, openSettingsScreen]
        actions += manager + keyboard.actions + WebSearch.allCases.map(\.action) + windows.actions
        // In this order in the menu bar.
        actions += system.actions + audio.devices.outputActions + system.playbackActions + audio.devices.actions
        actions += clipboard.colorActions
        runtime = Runtime(actions, workflows: Commands.workflows) {
            await MainActor.run { CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() }
        }
    }

    /// Reads text while a panel shows the progress and can cancel it.
    private var recognition: Action {
        Action(recognize.info) { [weak self] value, context in
            guard let self else { throw CancellationError() }
            return try await recognizeText(value, context)
        }
    }

    private func connectImages() {
        camera.markup = { AreaMarkup($0) }
        camera.deliver = { [weak self] frame, destination, context in
            guard let self else { return }
            let delivered =
                switch destination {
                case .preview: false
                case .clipboard: await perform(Candidate(writeImage.info, value: .image(frame)), context)
                case .file: await perform(Candidate(savePNG.info, value: .image(frame)), context)
                }
            // Also keeps the image if saving was canceled.
            if !delivered { _ = try await overlay.action.run(.image(frame), context) }
        }
        editor.copy = { [weak self] frame, context in
            await self?.perform(Candidate(writeImage.info, value: .image(frame)), context) ?? false
        }
        editor.save = { [weak self] frame, context in
            await self?.perform(Candidate(savePNG.info, value: .image(frame)), context) ?? false
        }
        overlay.actions = runtime.catalog.filter { $0.input == .image }
        overlay.invoke = { [weak self] in self?.execute($0, $1) }
        overlay.showMore = { [weak self] value, context in
            guard let self else { return }
            let preferences = launcher.preferences
            palette.show(
                value, context, webEnabled: preferences.webEnabled, startInEnglish: preferences.startInEnglish)
        }
    }

    private func startMouse() {
        mouse.start(
            monitor: monitor, changed: { [audio] in audio?.devices.rememberMouse($0) },
            recording: { [weak self] in
                guard let self else { return false }
                return keys.recording != nil || keyboard.remapper.recording || monitor.cleaning
            },
            command: { [weak self] id in
                guard let self, !keys.disabled.contains(id) else { return }
                guard let item = keys.target(id), keys.canAssignToMouse(item) else {
                    if AudioDevices.isDeviceTarget(id) {
                        notices.show("Audio device disconnected or profile unavailable.", error: true)
                    }
                    return
                }
                trigger(id)
            })
        menu.pauseMouse = { [mouse] in mouse?.controller?.stop() }
        menu.mouseEnabled = { [mouse] in mouse?.controller?.enabled == true }
    }

    private func startRates() {
        rates = ExchangeRates(saved.load("rates", default: Optional<SavedRates>.none)) { [saved] in
            try saved.store.save($0, as: "rates")
        }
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
        appleShortcuts.changed = { [weak self] in self?.updateTargets() }
        refreshAppleShortcuts()
    }

    /// Reads them in the background, so that the palette and the settings open at once.
    private func refreshAppleShortcuts() { Task { await appleShortcuts.refresh() } }

    private func startMeetings() {
        meetings = MeetingCalendar(saved.load("calendar", default: MeetingPreferences())) { [saved] in
            try saved.store.save($0, as: "calendar")
        }
        meetings.notice = { [notices] in notices.show($0, error: true) }
        meetings.asking = { [appWindows] in appWindows.keepSettingsInFront($0) }
        meetings.openSettings = { [weak self] in self?.configure(page: .calendar) }
        meetings.start()
    }

    private func startAudio() {
        audio.configure = { [weak self] in self?.configure(page: .audio) }
        audio.changed = { [weak self] in self?.updateTargets() }
        audio.choose = { [weak self] title, context, candidates, empty in
            guard let self else { return }
            palette.choose(
                title, context, warning: shortcutWarning, startInEnglish: launcher.preferences.startInEnglish,
                choices: candidates, emptyMessage: empty)
        }
        audio.start()
    }

    /// Opens the links that arrived meanwhile. Everything that sync and the settings cover exists after this.
    private func startBrowsers() {
        let router = BrowserRouter(saved.load("browsers", default: BrowserPreferences())) { [weak self, saved] in
            try saved.store.save($0, as: "browsers")
            self?.sync.changed(.browsers)
        }
        router.notice = { [notices] in notices.show($0, error: true) }
        router.asking = { [appWindows] in appWindows.keepSettingsInFront($0) }
        browsers = router
        for link in earlyLinks { router.receive(link.urls, source: link.source, choosing: link.choosing) }
        earlyLinks = []

        synced = SyncedSections(
            saved.store, keys: keys, launcher: launcher, snippets: clipboard.snippets, quicklinks: quicklinks,
            remapper: keyboard.remapper, browsers: router, assistant: ai.assistant, aiCommands: ai.commands,
            routes: { [unowned self] in routes }, retired: { [unowned self] in sync.retiredBindings })
        let raycast = RaycastImporter { [unowned self] export, sections in
            await RaycastSettings(
                library: clipboard.snippets, quicklinks: quicklinks, expander: clipboard.expander, keys: keys,
                history: clipboard.history, launcher: launcher, saveSearch: { [unowned self] in try saveSearch($0) }
            ).add(export, sections)
        }
        pages = SettingsPages(
            keys: keys, launcher: launcher, quicklinks: quicklinks, meetings: meetings, browsers: router,
            clipboard: clipboard, ai: ai, audio: audio, keyboard: keyboard, mouse: mouse, sync: sync, raycast: raycast,
            saveSearch: { [unowned self] in try saveSearch($0) }, open: { [weak self] in self?.configure(page: $0) },
            closeAudio: { [appWindows] in appWindows.closeSettings(ifShowing: .audio) })
    }

    private func connectMenu() {
        menu.open = { [weak self] id in
            guard let self else { return }
            if monitor.cleaning && id == "system.lock" {
                notices.show("Resume the keyboard before locking the screen.", error: true)
                return
            }
            trigger(id, fromMenu: true)
        }
        menu.key = { [keys] id in id == Commands.settings.id ? (",", .command) : keys?.menuKey(id) }
        menu.install(
            Commands.menu(global),
            groups: [
                "Audio": MenuGroup("waveform", items: { [audio] in audio?.profileMenu ?? [] }),
                "Color Picker": MenuGroup("eyedropper", hidden: { [launcher] in launcher.disabled.contains($0) }),
                "System": MenuGroup("gearshape.2"),
                "Window": MenuGroup("macwindow"),
            ])
    }

    private func connectPalette() {
        palette.key = { [keys] in keys?.label($0) }
        palette.run = { [weak self] in self?.execute($0, $1) }
        palette.configure = { [weak self] in self?.configure($0) }
        palette.resolve = { [weak self] in
            guard let self else { return }
            configure(page: keys.conflictsOnlyInWindows ? .windows : .commands)
        }
    }

    /// Finds the item for each ID in synced shortcuts. Apps that share a bundle ID are left out.
    private func syncRoutes() async -> [String: String] {
        let apps = launcher.apps
        var routes = await Task.detached(priority: .utility) {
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
        return routes
    }

    // MARK: Palette and settings

    /// The commands that need no input.
    private var global: [Descriptor] { [Commands.openPalette] + runtime.catalog.filter { $0.input == .none } }

    private var shortcutTargets: [Candidate] {
        global.map { Candidate($0) } + launcher.apps + appleShortcuts.candidates + ai.commands.candidates
            + audio.devices.shortcutTargets
    }

    private var shortcutWarning: String? {
        keys.hasConflict ? "Some shortcuts are unavailable. Open Settings" : nil
    }

    private func updateTargets() {
        keys.updateTargets(shortcutTargets)
        palette.refresh(warning: shortcutWarning)
    }

    private func candidates(_ query: String, _ value: Value) -> [Candidate] {
        guard value.kind == .none else { return launcher.search(query, commands: runtime.catalog, value: value) }
        let found = quicklinks.matches(query)
        let matches = launcher.search(
            query, commands: runtime.catalog, value: value,
            links: found.links + appleShortcuts.candidates + ai.commands.candidates + audio.devices.candidates
                + settingsScreens,
            keyword: found.keyword, named: found.named)
        if case .number(let port) = PortQuery(query), !launcher.disabled.contains(Commands.processes.id) {
            let info = Descriptor(
                Commands.inspectPort.id, "Inspect TCP Port \(port)", Commands.inspectPort.symbol, input: .text)
            return [Candidate(info, value: .text(String(port)))] + matches
        }
        guard query.isEmpty else {
            guard case .answer(let answer) = Calculator.answer(query, rates: rates.rates) else { return matches }
            return [answer.candidate] + matches
        }
        return matches.filter { $0.icon == nil && $0.id != Commands.settings.id } + matches.filter { $0.icon != nil }
    }

    private func togglePalette(_ context: Invocation) {
        refreshAppleShortcuts()
        let preferences = launcher.preferences
        palette.toggle(
            context, warning: shortcutWarning, webEnabled: preferences.webEnabled,
            startInEnglish: preferences.startInEnglish)
    }

    /// Opens the settings. `requested` is the ID of an item whose shortcut to change, and `row` one to scroll to.
    func configure(_ requested: String? = nil, page requestedPage: SettingsPage? = nil, scrollTo row: String? = nil) {
        palette.hide()
        guard let pages, let keys else { return }
        let page = requestedPage ?? requested.map { keys.isWindowCommand($0) ? .windows : .commands }
        if let requested { keys.requested = requested }
        sync.settingsOpened()
        refreshAppleShortcuts()
        appWindows.configure(
            issues: runtime.issues + saved.issues, requestedPage: page, item: requested ?? row,
            shortcuts: keys.$targets.map { targets in
                targets.map { SettingsMatch(shortcut: $0, isWindowCommand: keys.isWindowCommand($0.id)) }
            }.eraseToAnyPublisher(),
            prompt: pages.sheets
        ) { pages.content($0, selected: $1) }
    }

    private func saveSearch(_ preferences: SearchPreferences) throws {
        // Only changed keywords, so that a clash caused by sync doesn't block the other settings.
        let changed = preferences.keywords.filter { launcher.preferences.keywords[$0.key] != $0.value }.values
        guard quicklinks.keywords.isDisjoint(with: changed) else {
            throw Failure.message("This keyword is used by a quicklink.")
        }
        try saved.store.save(preferences, as: "search")
        launcher.preferences = preferences
        sync.changed(.search)
    }

    // MARK: Run

    /// Runs the item with the ID, as its shortcut does.
    private func trigger(_ id: String, fromMenu: Bool = false) {
        guard fromMenu || !monitor.cleaning else { return }
        guard let item = keys.target(id) ?? global.first(where: { $0.id == id }).map({ Candidate($0) }) else {
            return
        }
        let context = Invocation.current()
        panels.close(
            unless: id == Commands.openPalette.id ? palette : clipboard.toggledPanel(id) ?? audio.toggledPanel(id))
        let target = item.value.kind == .app ? Candidate(toggleApp.info, value: item.value) : item
        execute(target, context)
    }

    private func execute(_ item: Candidate, _ context: Invocation) {
        var invocation = context
        if Commands.workflows.contains(where: { $0.0.id == item.info.id && $0.1.contains(recognize.info.id) }) {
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
            if let message = item.info.completion { notices.show(message) }
            return true
        } catch is CancellationError {
            return false
        } catch Failure.permission, Failure.accessibility, Failure.automation {
            configure(page: .general, scrollTo: AppWindows.permissions)
        } catch {
            notices.show(error.localizedDescription, error: true)
        }
        return false
    }

    private func presentProcesses(_ context: Invocation, port: Int? = nil) {
        guard !launcher.disabled.contains(Commands.processes.id) else { return }
        processPanel.show(context, ports: port != nil, port: port) { [notices] in notices.show($0) }
    }

    private func recognizeText(_ value: Value, _ context: Invocation) async throws -> Value {
        let id = context.executionID
        try recognitionPanel.begin { [runtime] in
            Task { await runtime?.cancel(id) }
        }
        defer { recognitionPanel.end() }
        return try await recognize.run(value, context)
    }
}
