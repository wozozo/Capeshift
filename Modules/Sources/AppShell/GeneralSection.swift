import ServiceManagement
import SwiftUI

struct GeneralSection: View {
    @State private var status = SMAppService.mainApp.status
    @State private var error: String?
    @AppStorage(Appearance.key) private var appearance = Appearance.auto

    var body: some View {
        Section {
            // An item that still needs approval is registered, so it can be turned off here.
            Toggle(isOn: Binding(get: { status == .enabled || status == .requiresApproval }, set: update)) {
                Text("Launch at Login")
                Text("The command palette stays closed when Capeshift starts at login.")
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
                refresh()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                refresh()
            }
            if let message = status == .requiresApproval ? "Allow Capeshift in Login Items in System Settings." : error {
                LabeledContent {
                    Button("Open System Settings") { SMAppService.openSystemSettingsLoginItems() }
                } label: {
                    Text(message).foregroundStyle(.red)
                }
            }
        }
        Section {
            Picker("Appearance", selection: $appearance) {
                ForEach(Appearance.allCases, id: \.self) { Text($0.rawValue) }
            }
            .onChange(of: appearance) { appearance.apply() }
        }
    }

    private func update(_ enabled: Bool) {
        var failure: String?
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch { failure = error.localizedDescription }
        refresh()
        // Registering throws when macOS wants the user's approval, which has its own message.
        error = status == .requiresApproval && enabled ? nil : failure
    }

    private func refresh() {
        let current = SMAppService.mainApp.status
        if current != status { error = nil }
        status = current
    }
}
