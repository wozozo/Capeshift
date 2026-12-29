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
    private let desktop: Desktop

    /// `bound` and `mouse` have the IDs of the items with a shortcut or on a mouse button.
    init(_ saved: SavedSettings, keys: HotKeys, desktop: Desktop, bound: Set<String>, mouse: Set<String>) {
        self.saved = saved
        self.keys = keys
        self.desktop = desktop
        var labels = AudioLabels()
        do { labels = try saved.store.loadCache("audio-bindings", default: labels) } catch {
            saved.report(error.localizedDescription)
        }
        devices = AudioDevices(
            saved.load("audio", default: AudioPreferences()), labels: labels, bound: bound, mouse: mouse)
        devices.saveLabels = { [saved] in try saved.store.save($0, as: "audio-bindings") }
        devices.labelError = { [desktop] in desktop.notice($0, error: true) }
    }

    func start() {
        keys.acceptsBoundCommand = { [devices] in devices.contains($0) }
        devices.save = { [saved] in try saved.store.save($0, as: "audio") }
        devices.openSettings = { [weak self] in self?.configure() }
        devices.notice = { [desktop] in desktop.audioNotice($0) }
        devices.outputNotice = { [desktop] in desktop.notice($0) }
        devices.changed = { [weak self] in self?.changed() }
        devices.choose = { [weak self] in self?.choose($0, $1) }
        connectMicrophone()
        desktop.audioProfiles = { [devices, keys] in
            devices.profileMenu.filter { !keys.disabled.contains($0.id) }
        }
        devices.start()
    }

    /// Deletes the profile together with its key.
    func release(_ id: String, _ next: AudioPreferences) throws {
        try saved.save(next, as: "audio", releasing: id, from: keys)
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
        microphone.alert = { [desktop] in desktop.notice($0, error: true) }
        microphone.indicator = { [desktop] in desktop.microphoneIndicator($0, description: $1) }
    }
}
