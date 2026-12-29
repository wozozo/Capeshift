import Controls
import SwiftUI

struct PrivacySection: View {
    @State private var capture = CGPreflightScreenCaptureAccess()
    @State private var accessibility = AXIsProcessTrusted()

    var body: some View {
        Section("Permissions") {
            row(
                "Screen Recording", allowed: capture,
                detail: "Capeshift captures your screen only on request. Text recognition runs locally on this Mac."
            ) {
                SystemSettingsPane.screenRecording.open()
            }
            .id(AppWindows.permissions)
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
                refresh()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                refresh()
            }
            if !capture {
                Text(
                    "Allow Screen Recording to capture an area or copy text from the screen. If macOS asks, quit and reopen Capeshift."
                )
            }
            row(
                "Accessibility", allowed: accessibility,
                detail:
                    "Allow Accessibility to arrange windows, paste from clipboard history, paste and expand snippets, translate the selected text, lock the screen, control media, remap keys, and use the F18 layer."
            ) {
                // The prompt also adds Capeshift to the list in System Settings.
                let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(options)
                SystemSettingsPane.accessibility.open()
            }
            // macOS reports this permission only while the other app is running.
            LabeledContent {
                Button("Open System Settings") { SystemSettingsPane.automation.open() }
                    .accessibilityHint("Automation")
            } label: {
                Text("Automation")
                Text(
                    "Allow Automation of System Events and Finder to switch the appearance, restart, shut down, log out, and empty the Trash. macOS asks the first time."
                )
            }
        }
    }

    private func row(
        _ title: String, allowed: Bool, detail: String, request: @escaping () -> Void
    ) -> some View {
        LabeledContent {
            if allowed {
                Label("Allowed", systemImage: "checkmark")
            } else {
                Button("Open System Settings", action: request).accessibilityHint(title)
            }
            Button(action: refresh) { Image(systemName: "arrow.clockwise") }
                .accessibilityLabel("Check \(title) Permission Again")
        } label: {
            Text(title)
            Text(detail)
        }
    }

    private func refresh() {
        capture = CGPreflightScreenCaptureAccess()
        accessibility = AXIsProcessTrusted()
    }
}
