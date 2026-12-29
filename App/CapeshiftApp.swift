import SwiftUI

@main
struct CapeshiftApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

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
