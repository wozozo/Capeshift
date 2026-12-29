import AppKit
import AppShell
import Clipboard
import CommandAPI
import History
import Input
import Launcher
import Preferences
import Snippets
import SystemCommands

/// Clipboard history, snippets and picked colors, which all write the clipboard or paste from it.
@MainActor final class ClipboardFeature {
    let history: ClipboardHistory
    let snippets: SnippetLibrary
    let expander: Expander
    var configure: (SettingsPage) -> Void = { _ in }

    private let monitor: KeyMonitor
    private let launcher: Launcher
    private let desktop: Desktop
    private let watcher: ClipboardWatcher
    private let paster: SnippetPaster
    private let sampler = ColorSampler()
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
                settings: { [weak self] in self?.configure(.clipboard) }))
    }()
    private lazy var snippetPanel = SnippetPanel(
        SnippetActions(
            search: { [snippets] in snippets.preferences.search($0) },
            use: { [paster] snippet, context, paste in
                Task { paste ? await paster.paste(snippet, context) : await paster.copy(snippet) }
            },
            create: { [weak self] in
                self?.configure(.snippets)
                self?.snippets.create()
            },
            edit: { [weak self] id in
                self?.configure(.snippets)
                self?.snippets.edit(id)
            }, settings: { [weak self] in self?.configure(.snippets) }))

    init(
        _ saved: SavedSettings, monitor: KeyMonitor, launcher: Launcher, desktop: Desktop,
        changed: @escaping (SyncProfile.Section) -> Void
    ) {
        self.monitor = monitor
        self.launcher = launcher
        self.desktop = desktop
        let store = saved.store
        let history = ClipboardHistory(saved.loadOptional("history", default: HistoryPreferences()).value) {
            try store.save($0, as: "history")
        }
        self.history = history
        watcher = ClipboardWatcher { await history.record($0, source: $1, at: $2) }
        let preferences = saved.loadOptional("snippets", default: SnippetPreferences())
        let snippets = SnippetLibrary(preferences.value, issue: preferences.issue) {
            try store.save($0, as: "snippets")
            changed(.snippets)
        }
        self.snippets = snippets
        paster = SnippetPaster(watcher: watcher) { desktop.notice($0, error: $1) }
        expander = Expander(monitor: monitor) { try snippets.setEnabled($0) }
    }

    /// Starts to record copies and to expand keywords, if the user turned them on.
    func start() {
        history.recorded = { [weak self] in self?.historyPanel.refresh() }
        history.changed = { [weak self] in self?.updateWatcher() }
        updateWatcher()
        Task { [history] in await history.start() }
        paster.cleaning = { [weak monitor] in monitor?.cleaning == true }
        expander.onMatch = { [weak self] keyword in
            guard let self else { return }
            let snippet = snippets.preferences.snippets.first { $0.keyword == keyword }
            Task { await self.paster.expand(keyword, snippet, with: self.expander) }
        }
        expander.onFailure = { [desktop] in desktop.notice($0, error: true) }
        snippets.changed = { [weak self] in self?.updateExpander() }
        updateExpander()
        expander.restore(snippets.preferences.enabled)
    }

    var actions: [Action] {
        [
            Action(Commands.history, by: self) { feature, context in await feature.presentHistory(context) },
            Action(Commands.snippets, by: self) { feature, context in feature.snippetPanel.show(context) },
        ]
    }

    var colorActions: [Action] {
        PickFormat.allCases.map { format in
            Action(format.info, by: self) { feature, context in try await feature.pick(format, context) }
        }
    }

    /// Whether a paste or an expansion is in progress.
    var pasting: Bool { paster.busy }

    func handle(key: UInt32, modifiers: UInt32) -> Bool {
        historyPanel.handle(key: key, modifiers: modifiers) || snippetPanel.handle(key: key, modifiers: modifiers)
    }

    /// Hides the panels, except the one that the command itself closes or opens.
    func hidePanels(for command: String) {
        if command != Commands.history.id { historyPanel.hide() }
        if command != Commands.snippets.id { snippetPanel.hide() }
    }

    func presentHistory(_ context: Invocation, deleting: Bool = false) async {
        // Include a copy made since the last check.
        await watcher.poll()
        historyPanel.show(context, notice: history.notice(blocked: clipboardAccessBlocked), deleting: deleting)
    }

    /// Pastes the text as it is over the selection.
    func paste(_ text: String, _ context: Invocation) { Task { [paster] in await paster.paste(text: text, context) } }

    /// The text selected in the app that was in front when the command started.
    func selection(_ context: Invocation) async throws -> String? {
        guard let pid = context.frontPID, pid != ProcessInfo.processInfo.processIdentifier else { return nil }
        if let text = try selectedText(in: pid) { return text }
        // Some apps, such as browsers, may only give the selection as a copy.
        guard canPaste(into: context) else { return nil }
        return try await watcher.copiedText { [monitor] in
            guard !monitor.cleaning else { throw CancellationError() }
            try sendCopy()
        }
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

    private func pick(_ format: PickFormat, _ context: Invocation) async throws {
        guard !launcher.disabled.contains(format.rawValue) else { throw CancellationError() }
        var invocation = context
        invocation.clipboardChangeCount = clipboardRevision
        let text = try await sampler.pick(format)
        _ = try await writeText.run(.text(text), invocation)
        desktop.notice("Copied \(text)")
        await watcher.poll()
    }

    private func updateWatcher() {
        watcher.excluded = Set(history.preferences.excluded)
        if history.recording { watcher.start() } else { watcher.stop() }
    }

    private func updateExpander() {
        expander.keywords = Set(snippets.preferences.snippets.compactMap(\.keyword))
        expander.excluded = Set(snippets.preferences.excluded)
    }
}
