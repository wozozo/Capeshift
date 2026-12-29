import SwiftUI

private enum MouseTab: String, CaseIterable {
    case buttons = "Buttons"
    case wheel = "Wheel"
    case pointer = "Pointer"
    case device = "Device"
}

@MainActor public struct MouseSettings: View {
    @ObservedObject private var mouse: MouseController
    @ObservedObject private var keys: HotKeys
    @ObservedObject private var remapper: Remapper
    private let setup: MousePreferences?
    @State private var tab = MouseTab.buttons
    @State private var app = ""
    @State private var recording: MouseButton?
    @State private var reset = false

    public init(_ mouse: MouseController, keys: HotKeys, remapper: Remapper, setup: MousePreferences?) {
        self.mouse = mouse
        self.keys = keys
        self.remapper = remapper
        self.setup = setup
    }

    private var p: MousePreferences { mouse.preferences }
    private var status: (text: String, icon: String, color: Color) {
        if mouse.busy { return ("Checking device…", "clock", .secondary) }
        if mouse.active { return ("Active", "checkmark.circle.fill", .green) }
        if mouse.recovery.needed { return ("Restore pending", "exclamationmark.triangle.fill", .orange) }
        if mouse.enabled { return ("Paused", "pause.circle.fill", .orange) }
        return (mouse.state == nil ? "Off" : "Connected · Off", "power", .secondary)
    }

    public var body: some View {
        Section {
            HStack {
                Image(systemName: "computermouse").font(.title)
                VStack(alignment: .leading) {
                    Text("MX Master 4").bold()
                    HStack(spacing: 8) {
                        Text("Logi Bolt USB").foregroundStyle(.secondary)
                        HStack(spacing: 4) {
                            Image(systemName: status.icon).accessibilityHidden(true)
                            Text(status.text).fontWeight(.semibold)
                        }
                        .foregroundStyle(status.color)
                    }
                    .font(.callout)
                    .accessibilityElement(children: .combine)
                }
                Spacer()
                if mouse.enabled {
                    Button("Restore and Stop") { mouse.stop() }
                } else if mouse.state != nil {
                    Button("Enable") { mouse.enable() }.disabled(mouse.busy)
                }
                if !mouse.active {
                    Button(mouse.state == nil ? "Retry" : "Refresh") { mouse.start() }.disabled(mouse.busy)
                }
            }
            if let issue = mouse.issue {
                Text(issue.text).foregroundStyle(.red)
                if issue == .mouse(.shiftReserved) && mouse.enabled {
                    Button("Release Top Button and Retry") { mouse.start(releaseShift: true) }
                }
            } else if mouse.conflict {
                Text(
                    "Quit SteerMouse Manager in Activity Monitor and close other mouse utilities before enabling control. You can edit assignments now."
                ).foregroundStyle(.secondary)
            }
            if let warning = mouse.state?.warning, !warning.isEmpty {
                Text(warning).foregroundStyle(.secondary)
            }
            Picker("Section", selection: $tab) {
                ForEach(MouseTab.allCases, id: \.self) { Text($0.rawValue) }
            }.pickerStyle(.segmented).labelsHidden()
                .onAppear { if !mouse.enabled && mouse.state == nil { mouse.start() } }
                .onDisappear { cancelInput() }
                .onChange(of: tab) { cancelInput() }
                .onExitCommand { cancelInput() }
                .onFocusLoss { if recording != nil { remapper.stopRecording() } }
        }
        switch tab {
        case .buttons:
            MouseButtonsTab(
                mouse: mouse, keys: keys, remapper: remapper, setup: setup, app: $app, recording: $recording,
                cancelInput: cancelInput)
        case .wheel: MouseWheelTab(mouse: mouse)
        case .pointer: MousePointerTab(mouse: mouse)
        case .device: MouseDeviceTab(mouse: mouse)
        }
        Section {
            HStack {
                if tab != .device {
                    Button("Reset \(tab.rawValue)…") { reset = true }
                        .confirmationDialog(
                            "Reset \(tab.rawValue)\(tab == .buttons ? " for " + (p.apps[app] ?? "All Apps") : "")?",
                            isPresented: $reset
                        ) {
                            Button("Reset", role: .destructive) {
                                mouse.edit {
                                    switch tab {
                                    case .buttons: $0.rules[app] = nil
                                    case .wheel:
                                        $0.vertical = MouseScroll()
                                        $0.horizontal = MouseScroll()
                                        $0.threshold = nil
                                        $0.torque = nil
                                    case .pointer:
                                        $0.dpi = nil
                                        $0.pointer = nil
                                    case .device: break
                                    }
                                }
                            }
                        }
                }
                Spacer()
                Button("Undo") {
                    if let previous = mouse.undo {
                        mouse.edit { $0 = previous }
                        app = ""
                    }
                }.disabled(mouse.undo == nil)
            }
        }
    }

    private func cancelInput() {
        if recording != nil {
            remapper.stopRecording()
            recording = nil
        }
        mouse.comparePointer(false)
        if mouse.identifying { mouse.identify(false) }
    }
}
