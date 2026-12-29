import CoreGraphics
import SwiftUI

struct MouseDeviceTab: View {
    @ObservedObject var mouse: MouseController
    @State private var discardRecovery = false

    var body: some View {
        Section("Device") {
            LabeledContent("Connection", value: "Logi Bolt USB")
            LabeledContent(
                "Accessibility", value: KeyMonitor.isTrusted(prompt: false) ? "Allowed" : "Required")
            LabeledContent(
                "Input Monitoring", value: CGPreflightListenEventAccess() ? "Allowed" : "Not granted")
            Text(
                "Select Identify Button in Buttons to check input. Stop control here before switching back to SteerMouse."
            )
            if mouse.active { Button("Restore and Stop") { mouse.stop() } }
            if !mouse.enabled && mouse.recovery.needed {
                Button("Discard Pending Restore…", role: .destructive) { discardRecovery = true }
                    .disabled(mouse.busy)
                    .confirmationDialog("Discard the original mouse settings?", isPresented: $discardRecovery) {
                        Button("Discard Pending Restore", role: .destructive) { mouse.discardRecovery() }
                    } message: {
                        Text(
                            "Only discard if the original mouse is permanently unavailable. Capeshift will no longer be able to restore its hardware settings. Button assignments are kept."
                        )
                    }
            }
        }
    }
}
