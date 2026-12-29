import SwiftUI

struct MousePointerTab: View {
    @ObservedObject var mouse: MouseController
    private var p: MousePreferences { mouse.preferences }

    @ViewBuilder var body: some View {
        Section("Pointer Motion") {
            Picker(
                "Acceleration",
                selection: Binding(
                    get: { p.pointer?.mode },
                    set: { mode in
                        mouse.edit { settings in
                            var tuning = settings.pointer ?? PointerTuning()
                            tuning.mode = mode ?? .adjusted
                            settings.pointer = mode == nil ? nil : tuning
                        }
                    })
            ) {
                Text("Use macOS Settings").tag(PointerTuning.Mode?.none)
                Text("Fine-tune macOS").tag(PointerTuning.Mode?.some(.adjusted))
                Text("Custom Curve").tag(PointerTuning.Mode?.some(.custom))
            }
            if let tuning = p.pointer {
                PointerSlider(name: "Sensitivity", value: tuning.sensitivity, range: 0.5...4, percent: true) { value in
                    mouse.edit { $0.pointer?.sensitivity = value }
                }
                PointerSlider(name: "Acceleration", value: tuning.acceleration, range: 0...3, percent: false) { value in
                    mouse.edit { $0.pointer?.acceleration = value }
                }
                Text(
                    tuning.mode == .custom
                        ? "Slow movements stay precise. Faster movements gain speed. Set acceleration to zero for a constant speed ratio."
                        : "Adjust the macOS acceleration curve for this receiver only. Sensitivity changes how far the pointer travels."
                )
                .font(.callout).foregroundStyle(.secondary)
            } else {
                Text("Follow the tracking speed and acceleration in System Settings.").foregroundStyle(.secondary)
            }
        }
        Section("Mouse Sensor") {
            MouseAdjustment(
                mouse: mouse, name: "Hardware DPI", path: \.dpi, fallback: mouse.state?.dpi ?? 1000, range: 200...8000, step: 50
            )
            Text("Hardware DPI changes the sensor resolution before pointer adjustments.")
                .foregroundStyle(.secondary)
            HStack {
                Image(systemName: "target")
                Spacer()
                if mouse.active && (p.dpi != nil || p.pointer != nil) {
                    Text("Hold to Compare Original Settings")
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(.quaternary, in: .rect(cornerRadius: 6))
                        .onLongPressGesture(
                            minimumDuration: .infinity, maximumDistance: .infinity,
                            perform: {}, onPressingChanged: { mouse.comparePointer($0) }
                        )
                        .onDisappear { mouse.comparePointer(false) }
                } else {
                    Text("Move between targets to compare")
                }
                Spacer()
                Image(systemName: "target")
            }
        }
    }
}

// Commit one change per drag so each adjustment is undoable and only rebuilds the filter once.
private struct PointerSlider: View {
    let name: String
    let value: Double
    let range: ClosedRange<Double>
    let percent: Bool
    let commit: (Double) -> Void
    @State private var draft: Double?
    @State private var dragging = false

    var body: some View {
        let current = draft ?? value
        LabeledContent(name) {
            Slider(
                value: Binding(
                    get: { current },
                    set: { next in
                        if dragging { draft = next } else { commit(next) }
                    }), in: range, step: 0.05,
                onEditingChanged: { editing in
                    dragging = editing
                    if !editing, let draft {
                        commit(draft)
                        self.draft = nil
                    }
                }
            ).accessibilityLabel(name)
            Text(
                percent
                    ? current.formatted(.percent.precision(.fractionLength(0)))
                    : current.formatted(.number.precision(.fractionLength(2)))
            )
            .monospacedDigit().frame(width: 56, alignment: .trailing)
        }
    }
}
