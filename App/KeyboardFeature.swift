import AppShell
import CommandAPI
import Input
import Launcher
import Preferences

/// Keyboard cleaning, the F18 layer and changed keys, which all share one key monitor.
@MainActor final class KeyboardFeature {
    let monitor: KeyMonitor
    let layer: Layer
    let remapper: Remapper
    private(set) var cleaningDuration: CleaningDuration
    /// Whether keys are being recorded or sent, which cleaning would break.
    var busy: () -> Bool = { false }

    private let saved: SavedSettings
    private let keys: HotKeys
    private let launcher: Launcher
    private let notices: Notices
    private let menu: StatusMenu
    private let panel: CleaningPanel

    init(
        _ saved: SavedSettings, monitor: KeyMonitor, keys: HotKeys, launcher: Launcher, notices: Notices,
        menu: StatusMenu, panels: PanelHost, send: @escaping (String) -> Void,
        changed: @escaping (SyncProfile.Section) -> Void
    ) {
        self.saved = saved
        self.monitor = monitor
        self.keys = keys
        self.launcher = launcher
        self.notices = notices
        self.menu = menu
        panel = CleaningPanel(panels)
        let store = saved.store
        cleaningDuration = saved.load("keyboard-cleaning", default: .ask)
        layer = Layer(
            monitor: monitor, tap: Commands.openPalette.id, capture: "screen.preview", text: "screen.text", send: send,
            hint: { notices.layerHint($0) }, save: { try store.save($0, as: "layer") })
        remapper = Remapper(saved.load("remaps", default: RemapPreferences()), monitor: monitor) {
            try store.save($0, as: "remaps")
            changed(.remaps)
        }
    }

    /// Turns on the layer and the changed keys, if the user left them on.
    func start() {
        panel.resume = { [weak monitor] in monitor?.resumeKeyboard() }
        monitor.cleaningStarted = { [weak panel] in panel?.started($0) }
        monitor.cleaningEnded = { [weak self] in self?.cleaningEnded($0) }
        layer.onFailure = { [notices] in notices.show($0, error: true) }
        if saved.load("layer", default: false) { layer.set(true, restoring: true) }
        remapper.onFailure = { [notices] in notices.show($0, error: true) }
        remapper.restore()
    }

    var actions: [Action] {
        [Action(Commands.cleanKeyboard, by: self) { feature, context in try await feature.clean(context) }]
    }

    func setCleaningDuration(_ duration: CleaningDuration) throws {
        try saved.store.save(duration, as: "keyboard-cleaning")
        cleaningDuration = duration
    }

    private func clean(_ context: Invocation) async throws {
        guard !launcher.disabled.contains(Commands.cleanKeyboard.id) else { return }
        if monitor.cleaning { panel.show(on: context.display); return }
        var duration = cleaningDuration
        if duration == .ask {
            let choices = CleaningDuration.allCases.filter { $0 != .ask }
            guard let index = await panel.choose(
                choices.map(\.label), selected: choices.firstIndex(of: .minute) ?? 0, on: context.display)
            else { throw CancellationError() }
            duration = choices[index]
        }
        guard keys.recording == nil, !remapper.recording, !busy() else {
            throw Failure.message("Finish recording or pasting before cleaning the keyboard.")
        }
        try monitor.clean(duration)
        keys.cleaning = true
        menu.resumeKeyboard = panel.resume
        panel.show(on: context.display)
    }

    private func cleaningEnded(_ error: String?) {
        keys.cleaning = false
        menu.resumeKeyboard = nil
        let active = panel.active
        panel.hide()
        if let error {
            notices.show(active ? "Keyboard resumed early. " + error : error, error: true)
        } else if active { notices.show("Keyboard resumed") }
    }
}
