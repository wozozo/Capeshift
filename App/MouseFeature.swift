import CommandAPI
import Input

/// Settings and buttons of the mouse. The rest of the app works without it.
@MainActor final class MouseFeature {
    /// Nil if the mouse settings couldn’t be read.
    private(set) var controller: MouseController?
    /// Settings that `mouse-setup.json` offers to load.
    private(set) var setup: MousePreferences?
    /// The IDs of the items on a button.
    let commandIDs: Set<String>

    private let saved: SavedSettings
    private let profile: Result<MousePreferences, Error>
    private let preferences: MousePreferences

    init(_ saved: SavedSettings) {
        self.saved = saved
        profile = Result {
            let value = try saved.store.load("mouse", default: MousePreferences())
            guard value.valid else { throw Failure.message("Invalid mouse.json. Restore the file and reopen Capeshift.") }
            return value
        }
        if case .failure(let error) = profile { saved.report(error.localizedDescription) }
        preferences = (try? profile.get()) ?? MousePreferences()
        commandIDs = preferences.commandIDs
    }

    /// Restores the hardware even if the profile is damaged, but never saves the fallback over it.
    func start(
        monitor: KeyMonitor, changed: @escaping (Set<String>) -> Void, recording: @escaping () -> Bool,
        command: @escaping (String) -> Void
    ) {
        do {
            let recovery = try saved.store.load("mouse-recovery", default: MouseRecovery())
            controller = try MouseController(
                preferences, recovery: recovery, monitor: monitor,
                save: { [saved, profile] value in
                    _ = try profile.get()
                    try saved.store.save(value, as: "mouse")
                    changed(value.commandIDs)
                },
                journal: { [saved] in try saved.store.saveDuringTransaction($0, as: "mouse-recovery") },
                recording: recording, command: command)
            setup = try saved.store.load("mouse-setup", default: Optional<MousePreferences>.none)
        } catch { saved.report(error.localizedDescription) }
    }
}
