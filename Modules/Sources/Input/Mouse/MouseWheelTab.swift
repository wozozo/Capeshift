import SwiftUI

struct MouseWheelTab: View {
    @ObservedObject var mouse: MouseController
    private var p: MousePreferences { mouse.preferences }

    @ViewBuilder var body: some View {
        Section("SmartShift") {
            HStack {
                Text(mouse.state.map { $0.mode == 1 ? "Free Spin" : "Ratchet" } ?? "Wheel Mode")
                Spacer()
                Button("Switch Mode") { mouse.toggleMode() }.disabled(!mouse.active)
            }
            Toggle(
                "Auto-switch at Speed",
                isOn: Binding(
                    get: { (p.threshold ?? mouse.state?.threshold ?? 16) != 255 },
                    set: { on in mouse.edit { $0.threshold = on ? 16 : 255 } }))
            if (p.threshold ?? mouse.state?.threshold ?? 16) != 255 {
                MouseAdjustment(
                    mouse: mouse, name: "Threshold", path: \.threshold,
                    fallback: mouse.state?.threshold ?? 16, range: 1...254)
            }
            MouseAdjustment(
                mouse: mouse, name: "Resistance (%)", path: \.torque,
                fallback: mouse.state?.torque ?? 75, range: 1...100)
        }
        axis("Vertical Wheel", \.vertical)
        axis("Thumb Wheel", \.horizontal)
    }

    private func axis(_ name: String, _ path: WritableKeyPath<MousePreferences, MouseScroll>)
        -> some View
    {
        let scroll = binding(path)
        return Section(name) {
            Toggle("Customize Scrolling", isOn: scroll.enabled)
            if path == \.vertical {
                Button("Use SteerMouse Preset") { scroll.wrappedValue = .steerMouseVertical }
                    .help("Approximate MX Master 4 vertical scrolling at sensitivity −21 and acceleration 0.3125.")
            }
            if scroll.wrappedValue.enabled {
                Toggle("Reverse Direction", isOn: scroll.reversed)
                Toggle("Smooth Scrolling", isOn: scroll.smooth)
                LabeledContent("Speed") {
                    Slider(value: scroll.speed, in: 0.1...4, step: 0.1).accessibilityLabel("Speed")
                    Text(scroll.wrappedValue.speed, format: .percent).monospacedDigit().frame(width: 60)
                }
                LabeledContent("Acceleration") {
                    Slider(value: scroll.acceleration, in: 0...2, step: 0.0625).accessibilityLabel("Acceleration")
                    Text(scroll.wrappedValue.acceleration, format: .number.precision(.fractionLength(0...4)))
                        .monospacedDigit().frame(width: 60)
                }
                if path == \.vertical {
                    Toggle(
                        "Discrete Wheel Events",
                        isOn: Binding(
                            get: { scroll.wrappedValue.discrete ?? false },
                            set: { scroll.wrappedValue.discrete = $0 }))
                        .help("Send vertical scrolling as fractional wheel lines. Distance depends on the app’s line height.")
                    let boost = Binding(
                        get: { scroll.wrappedValue.lowSpeedBoost ?? 0 },
                        set: { scroll.wrappedValue.lowSpeedBoost = $0 })
                    LabeledContent("Low-Speed Boost") {
                        Slider(value: boost, in: 0...1, step: 0.05).accessibilityLabel("Low-Speed Boost")
                        Text(boost.wrappedValue, format: .percent).monospacedDigit().frame(width: 60)
                    }
                    .disabled(scroll.wrappedValue.acceleration == 0)
                    .help("Increase slow scrolling up to the maximum set by acceleration. Fast scrolling stays unchanged.")
                }
                let direction: Axis.Set = path == \.vertical ? .vertical : .horizontal
                ScrollView(direction) {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.fixed(42)), count: direction == .vertical ? 6 : 50)
                    ) {
                        ForEach(1...150, id: \.self) { Text(String($0)).monospacedDigit().padding(4) }
                    }
                }.frame(height: 80).accessibilityLabel("Test scrolling")
            }
        }
    }

    private func binding<T>(_ path: WritableKeyPath<MousePreferences, T>) -> Binding<T> {
        Binding(get: { p[keyPath: path] }, set: { value in mouse.edit { $0[keyPath: path] = value } })
    }
}

/// Changes a number of the mouse, or gives it back to the mouse.
struct MouseAdjustment: View {
    @ObservedObject var mouse: MouseController
    let name: String
    let path: WritableKeyPath<MousePreferences, Int?>
    /// The number the mouse uses without a change.
    let fallback: Int
    let range: ClosedRange<Int>
    var step = 1
    private var p: MousePreferences { mouse.preferences }

    var body: some View {
        HStack {
            Text(name)
            Spacer()
            Stepper(
                String(p[keyPath: path] ?? fallback),
                value: Binding(
                    get: { p[keyPath: path] ?? fallback },
                    set: { value in mouse.edit { $0[keyPath: path] = value } }), in: range, step: step)
            Button("Native") { mouse.edit { $0[keyPath: path] = nil } }.disabled(p[keyPath: path] == nil)
        }
    }
}
