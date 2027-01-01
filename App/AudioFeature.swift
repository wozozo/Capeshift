import AppShell
import Audio
import CommandAPI
import Input

/// Connects the audio devices to shortcuts, notices and the menu bar.
@MainActor final class AudioFeature {
    let devices: AudioDevices
    var configure: () -> Void = {}
    /// Called after devices or profiles changed.
    var changed: () -> Void = {}
    /// Lets the user choose one of the candidates for a query. `empty` explains why there are none.
    var choose: (
        _ title: String, Invocation, _ candidates: @escaping (String) -> [Candidate], _ empty: @escaping () -> String?
    ) -> Void = { _, _, _, _ in }

    private let saved: SavedSettings
    private let keys: HotKeys
    private let notices: Notices
    private let menu: StatusMenu
    private let switcherPanel: SwitcherPanel

    /// `bound` and `mouse` have the IDs of the items with a shortcut or on a mouse button.
    init(
        _ saved: SavedSettings, keys: HotKeys, notices: Notices, menu: StatusMenu, panels: PanelHost,
        bound: Set<String>, mouse: Set<String>
    ) {
        self.saved = saved
        self.keys = keys
        self.notices = notices
        self.menu = menu
        switcherPanel = SwitcherPanel(panels)
        var labels = AudioLabels()
        do { labels = try saved.store.loadCache("audio-bindings", default: labels) } catch {
            saved.report(error.localizedDescription)
        }
        devices = AudioDevices(
            saved.load("audio", default: AudioPreferences()), labels: labels, bound: bound, mouse: mouse)
        devices.saveLabels = { [saved] in try saved.store.save($0, as: "audio-bindings") }
        devices.labelError = { [notices] in notices.show($0, error: true) }
    }

    func start() {
        keys.acceptsBoundCommand = { [devices] in devices.contains($0) }
        devices.save = { [saved] in try saved.store.save($0, as: "audio") }
        devices.showSwitcher = { [weak self] in self?.showSwitcher($0) }
        devices.notice = { [notices] in notices.showLater($0) }
        devices.outputNotice = { [notices] in notices.show($0) }
        devices.changed = { [weak self] in self?.changed() }
        devices.choose = { [weak self] in self?.choose($0, $1) }
        connectMicrophone()
        devices.start()
    }

    /// The profiles to offer in the menu bar.
    var profileMenu: [Candidate] { devices.profileMenu.filter { !keys.disabled.contains($0.id) } }

    /// Deletes the profile together with its key.
    func release(_ id: String, _ next: AudioPreferences) throws {
        try saved.save(next, as: "audio", releasing: id, from: keys)
    }

    /// The panel that the command opens or closes.
    func toggledPanel(_ command: String) -> AnyObject? { command == "audio.settings" ? switcherPanel : nil }

    private func showSwitcher(_ context: Invocation) {
        devices.reload()
        let switcher = AudioSwitcher(devices) { [switcherPanel] in switcherPanel.hide() }
        switcher.lateFailure = { [notices] in notices.show($0, error: true) }
        switcherPanel.toggle(
            context, title: "Switch Audio Devices",
            actions: .init(
                key: { switcher.handle($0, command: $1) }, accept: { switcher.accept() },
                settings: { [weak self] in self?.configure() }, closed: { switcher.dismiss() }),
            content: AudioSwitcherView(devices, switcher))
    }

    private func choose(_ direction: AudioDirection, _ context: Invocation) {
        devices.reload()
        choose(
            "Audio " + direction.label, context,
            { [devices, keys] query in
                devices.matches(direction, query: query).filter { !keys.disabled.contains($0.id) }
            },
            { [devices] in
                if let error = devices.error { return error }
                return devices.matches(direction, query: "").isEmpty
                    ? "No available " + direction.rawValue + " devices." : nil
            })
    }

    private func connectMicrophone() {
        let microphone = devices.microphone
        keys.holdID = Microphone.shortcut.id
        keys.holdChanged = { [weak microphone] in microphone?.handle($0) }
        keys.cancelHold = { [weak microphone] in microphone?.interrupt("Shortcut settings changed.") }
        microphone.resetKey = { [weak keys] in keys?.resetHoldKey() }
        microphone.registration = { [weak keys] in keys?.holdRegistration }
        microphone.primaryDown = { [weak keys] in keys?.holdPrimaryDown == true }
        microphone.keyDown = { [weak keys] in keys?.holdDown == true }
        microphone.alert = { [notices] in notices.show($0, error: true) }
        microphone.indicator = { [menu] in menu.microphoneIndicator($0, description: $1) }
    }
}
