import Carbon
import CommandAPI
import SwiftUI

@MainActor public struct MouseSettings: View {
    @ObservedObject private var mouse: MouseController
    @ObservedObject private var keys: HotKeys
    @ObservedObject private var remapper: Remapper
    private let setup: MousePreferences?
    @State private var tab = "Buttons"
    @State private var app = ""
    @State private var recording: MouseButton?
    @State private var preview = false
    @State private var importPointer = true
    @State private var reset = false
    @State private var discardRecovery = false
    @State private var skipped = Set<MouseButton>()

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
                    Button("Restore and Stop") { mouse.setEnabled(false) }
                } else if mouse.state != nil {
                    Button("Enable") { mouse.setEnabled(true) }.disabled(mouse.busy)
                }
                if !mouse.active {
                    Button(mouse.state == nil ? "Retry" : "Refresh") { mouse.start() }.disabled(mouse.busy)
                }
            }
            if let error = mouse.error {
                Text(error).foregroundStyle(.red)
                if error == MouseError.shiftReserved.localizedDescription && mouse.enabled {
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
                ForEach(["Buttons", "Wheel", "Pointer", "Device"], id: \.self) { Text($0) }
            }.pickerStyle(.segmented).labelsHidden()
                .onAppear { if !mouse.enabled && mouse.state == nil { mouse.start() } }
                .onDisappear { cancelInput() }
                .onChange(of: tab) { cancelInput() }
                .onExitCommand { cancelInput() }
                .onFocusLoss { if recording != nil { remapper.stopRecording() } }
        }
        switch tab {
        case "Buttons": buttons
        case "Wheel": wheel
        case "Pointer": pointer
        default: device
        }
        Section {
            HStack {
                if tab != "Device" {
                    Button("Reset \(tab)…") { reset = true }
                        .confirmationDialog(
                            "Reset \(tab)\(tab == "Buttons" ? " for " + (p.apps[app] ?? "All Apps") : "")?",
                            isPresented: $reset
                        ) {
                            Button("Reset", role: .destructive) {
                                mouse.edit {
                                    switch tab {
                                    case "Buttons": $0.rules[app] = nil
                                    case "Wheel":
                                        $0.vertical = MouseScroll()
                                        $0.horizontal = MouseScroll()
                                        $0.threshold = nil
                                        $0.torque = nil
                                    default:
                                        $0.dpi = nil
                                        $0.pointer = nil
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

    @ViewBuilder private var buttons: some View {
        Section {
            HStack {
                Picker("For", selection: $app) {
                    Text("All Apps").tag("")
                    ForEach(p.apps.keys.sorted(), id: \.self) { id in Text(p.apps[id] ?? id).tag(id) }
                }.onChange(of: app) { cancelInput() }
                Button("Add App…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.applicationBundle]
                    panel.directoryURL = URL(filePath: "/Applications")
                    guard panel.runModal() == .OK, let url = panel.url,
                        let id = Bundle(url: url)?.bundleIdentifier
                    else { return }
                    mouse.edit { $0.apps[id] = url.deletingPathExtension().lastPathComponent }
                    if p.apps[id] != nil { app = id }
                }
                if app != "" {
                    Button("Remove") {
                        mouse.edit {
                            $0.apps[app] = nil
                            $0.rules[app] = nil
                        }
                        app = ""
                    }
                }
            }
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 9) {
                    MouseDiagram(selected: $mouse.selected)
                    Text(mouse.selected.name).bold()
                    Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(
                        horizontal: false, vertical: true)
                    Button(mouse.identifying ? "Cancel" : "Identify Button") {
                        mouse.identify(!mouse.identifying)
                    }
                    .disabled(!mouse.active || recording != nil)
                }.frame(width: 145)
                VStack(spacing: 0) {
                    LabeledContent("Left / Right", value: "Native").foregroundStyle(.secondary).padding(.trailing, 36)
                        .padding(6)
                    ForEach(MouseDiagram.order, id: \.self) { button in
                        Divider()
                        assignment(button)
                    }
                }
            }
            if mouse.identifying {
                Text("Press a side, middle or top button within 10 seconds. Escape cancels.")
            }
            if let recording { Text("Press a shortcut for \(recording.name). Escape cancels.") }
            if let setup, setup.valid {
                Button("Review SteerMouse Setup…") {
                    skipped = []
                    importPointer = true
                    preview = true
                }
                .sheet(isPresented: $preview) { migration(setup) }
            }
        }
    }

    private var hint: String {
        switch mouse.selected {
        case .gesture: "Frontmost side button, toward the USB-C port."
        case .panel: "Press the broad panel under your thumb."
        case .shift: "Behind the main wheel."
        case .middle: "Press the main wheel."
        case .back: "Rear button of the side pair."
        case .forward: "Front button of the side pair."
        }
    }

    private func label(_ action: MouseAction) -> String {
        switch action {
        case .native: "Native"
        case .ignore: "Do Nothing"
        case .toggle: "Toggle Wheel Mode"
        case .key(let stroke): stroke.label
        case .command(let id):
            keys.isEnabled(id) ? keys.target(id)?.info.title ?? "Missing Command" : "Disabled Command"
        }
    }

    private func assign(_ button: MouseButton, _ action: MouseAction?) {
        mouse.selected = button
        mouse.edit { $0.rules[app, default: [:]][String(button.rawValue)] = action }
    }

    private func assignment(_ button: MouseButton) -> some View {
        let inherited = !app.isEmpty && p.rules[app]?[String(button.rawValue)] == nil
        return HStack(spacing: 4) {
            Button {
                mouse.selected = button
            } label: {
                HStack(spacing: 6) {
                    ButtonNumber(button: button, selected: mouse.selected == button)
                    VStack(alignment: .leading) {
                        Text(button.name).lineLimit(1)
                        if !app.isEmpty {
                            Text(inherited ? "All Apps" : "This app").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }.buttonStyle(.plain).layoutPriority(1)
            Spacer(minLength: 0)
            Menu {
                if !app.isEmpty {
                    Button("Use All Apps") { assign(button, nil) }
                    Divider()
                }
                Button("Native") { assign(button, .native) }
                Button("Do Nothing") { assign(button, .ignore) }
                Button("Return") { assign(button, .key(KeyStroke(kVK_Return))) }
                Button("Back (⌘[)") { assign(button, .key(KeyStroke(kVK_ANSI_LeftBracket, cmdKey))) }
                Button("Forward (⌘])") { assign(button, .key(KeyStroke(kVK_ANSI_RightBracket, cmdKey))) }
                Button("Mission Control") { assign(button, .command("system.missionControl")) }
                Button("Toggle Wheel Mode") { assign(button, .toggle) }
                Button("Record Shortcut…") {
                    cancelInput()
                    mouse.selected = button
                    remapper.record { result in
                        if case .stroke(let stroke) = result { assign(button, .key(stroke)) }
                        cancelInput()
                    }
                    if remapper.recording { recording = button } else { mouse.error = remapper.error }
                }
                Menu("Capeshift Command") {
                    ForEach(
                        keys.targets.filter {
                            keys.canAssignToMouse($0)
                        }, id: \.id
                    ) { item in
                        Button(item.info.title) { assign(button, .command(item.id)) }
                    }
                }
            } label: {
                Text(label(p.action(button, app))).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .help(label(p.action(button, app)))
            .accessibilityLabel(button.name + ", " + label(p.action(button, app)))
            .disabled(recording != nil)
        }.padding(6).background(
            mouse.selected == button ? Color.accentColor.opacity(0.12) : .clear,
            in: .rect(cornerRadius: 6))
    }

    private func migration(_ preset: MousePreferences) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Review SteerMouse Setup").font(.headline)
            Text("Apply selected settings to this Mac. Unlisted apps and hardware DPI stay unchanged.")
            ForEach(MouseButton.allCases, id: \.self) { button in
                Toggle(
                    isOn: Binding(
                        get: { !skipped.contains(button) },
                        set: { if $0 { skipped.remove(button) } else { skipped.insert(button) } })
                ) {
                    VStack(alignment: .leading) {
                        Text(button.name + " · " + label(preset.action(button, "")))
                        ForEach(preset.apps.keys.sorted(), id: \.self) { id in
                            if let action = preset.rules[id]?[String(button.rawValue)] {
                                Text((preset.apps[id] ?? id) + " · " + label(action)).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            if let pointer = preset.pointer {
                Toggle(isOn: $importPointer) {
                    Text(
                        "Pointer · Sensitivity \(pointer.sensitivity, format: .percent) · Acceleration \(pointer.acceleration, format: .number)"
                    )
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { preview = false }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    mouse.edit { next in
                        if importPointer, let pointer = preset.pointer { next.pointer = pointer }
                        for (id, rules) in preset.rules {
                            for button in MouseButton.allCases where !skipped.contains(button) {
                                let key = String(button.rawValue)
                                if let action = rules[key] {
                                    if let name = preset.apps[id] { next.apps[id] = name }
                                    next.rules[id, default: [:]][key] = action
                                }
                            }
                        }
                    }
                    preview = false
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 420)
    }

    private func binding<T>(_ path: WritableKeyPath<MousePreferences, T>) -> Binding<T> {
        Binding(get: { p[keyPath: path] }, set: { value in mouse.edit { $0[keyPath: path] = value } })
    }

    @ViewBuilder private var wheel: some View {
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
                adjustment(
                    "Threshold", path: \.threshold, fallback: mouse.state?.threshold ?? 16, range: 1...254)
            }
            adjustment(
                "Resistance (%)", path: \.torque, fallback: mouse.state?.torque ?? 75, range: 1...100)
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

    private func adjustment(
        _ name: String, path: WritableKeyPath<MousePreferences, Int?>, fallback: Int,
        range: ClosedRange<Int>, step: Int = 1
    ) -> some View {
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

    @ViewBuilder private var pointer: some View {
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
            adjustment(
                "Hardware DPI", path: \.dpi, fallback: mouse.state?.dpi ?? 1000, range: 200...8000, step: 50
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

    private var device: some View {
        Section("Device") {
            LabeledContent("Connection", value: "Logi Bolt USB")
            LabeledContent(
                "Accessibility", value: KeyMonitor.isTrusted(prompt: false) ? "Allowed" : "Required")
            LabeledContent(
                "Input Monitoring", value: CGPreflightListenEventAccess() ? "Allowed" : "Not granted")
            Text(
                "Select Identify Button in Buttons to check input. Stop control here before switching back to SteerMouse."
            )
            if mouse.active { Button("Restore and Stop") { mouse.setEnabled(false) } }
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

private struct ButtonNumber: View {
    let button: MouseButton
    let selected: Bool

    var body: some View {
        Text(String((MouseDiagram.order.firstIndex(of: button) ?? 0) + 1))
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .foregroundStyle(selected ? Color.white : Color.primary)
            .frame(width: 18, height: 18)
            .background(selected ? Color.accentColor : Color(nsColor: .controlBackgroundColor), in: .circle)
            .overlay(Circle().stroke(selected ? Color.accentColor : Color.secondary.opacity(0.55), lineWidth: 0.8))
            .accessibilityHidden(true)
    }
}

private struct MouseDiagram: View {
    // Follow the two views from front to back, then the thumb rest.
    static let order: [MouseButton] = [.middle, .shift, .gesture, .forward, .back, .panel]
    @Binding var selected: MouseButton

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Top view").font(.caption).foregroundStyle(.secondary)
            ZStack(alignment: .topLeading) {
                top
                marker(.middle, x: 129, y: 29)
                marker(.shift, x: 129, y: 56)
            }.frame(width: 145, height: 124)
            Text("Left side · Front ←").font(.caption).foregroundStyle(.secondary)
            ZStack(alignment: .topLeading) {
                side
                marker(.gesture, x: 26, y: 12)
                marker(.forward, x: 52, y: 12)
                marker(.back, x: 77, y: 12)
                marker(.panel, x: 120, y: 89)
            }.frame(width: 145, height: 101)
        }
    }

    private func marker(_ button: MouseButton, x: CGFloat, y: CGFloat) -> some View {
        Button {
            selected = button
        } label: {
            ButtonNumber(button: button, selected: selected == button)
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(button.name).help(button.name)
        .accessibilityAddTraits(selected == button ? .isSelected : [])
        .position(x: x, y: y)
    }

    private func part(_ button: MouseButton, width: CGFloat, height: CGFloat, x: CGFloat, y: CGFloat, angle: Double = 0)
        -> some View
    {
        Button {
            selected = button
        } label: {
            Capsule()
                .fill(selected == button ? Color.accentColor : Color(nsColor: .controlBackgroundColor))
                .overlay(Capsule().stroke(.secondary, lineWidth: 0.8))
                .frame(width: width, height: height)
                .padding(2).contentShape(Rectangle())
        }
        .buttonStyle(.plain).rotationEffect(.degrees(angle)).position(x: x, y: y)
        .accessibilityHidden(true)
    }

    private var top: some View {
        ZStack {
            Path { path in
                path.move(to: CGPoint(x: 48, y: 48))
                path.addLine(to: CGPoint(x: 49, y: 19))
                path.addQuadCurve(to: CGPoint(x: 67, y: 4), control: CGPoint(x: 50, y: 0))
                path.addCurve(
                    to: CGPoint(x: 103, y: 24), control1: CGPoint(x: 89, y: 10), control2: CGPoint(x: 100, y: 11))
                path.addCurve(
                    to: CGPoint(x: 106, y: 94), control1: CGPoint(x: 107, y: 39), control2: CGPoint(x: 109, y: 80))
                path.addCurve(
                    to: CGPoint(x: 56, y: 113), control1: CGPoint(x: 102, y: 118), control2: CGPoint(x: 78, y: 129))
                path.addQuadCurve(to: CGPoint(x: 26, y: 79), control: CGPoint(x: 23, y: 92))
                path.addQuadCurve(to: CGPoint(x: 48, y: 48), control: CGPoint(x: 33, y: 53))
                path.closeSubpath()
            }.fill(.quaternary).stroke(.secondary, lineWidth: 1)
            Path { path in
                path.move(to: CGPoint(x: 48, y: 48))
                path.addLine(to: CGPoint(x: 51, y: 98))
                path.addQuadCurve(to: CGPoint(x: 31, y: 78), control: CGPoint(x: 27, y: 88))
                path.addQuadCurve(to: CGPoint(x: 48, y: 56), control: CGPoint(x: 38, y: 58))
                path.addLine(to: CGPoint(x: 105, y: 43))
                path.move(to: CGPoint(x: 76, y: 7))
                path.addLine(to: CGPoint(x: 76, y: 49))
            }.stroke(.secondary, lineWidth: 0.8)
            Capsule().fill(.secondary).frame(width: 6, height: 17).position(x: 50, y: 67)
            Circle().fill(.secondary).frame(width: 3, height: 3).position(x: 76, y: 67)
            leader(.middle, from: CGPoint(x: 82, y: 29), to: CGPoint(x: 120, y: 29))
            leader(.shift, from: CGPoint(x: 81, y: 56), to: CGPoint(x: 120, y: 56))
            part(.middle, width: 12, height: 25, x: 76, y: 29)
            ForEach(-2...2, id: \.self) { i in
                Rectangle().fill(.secondary).frame(width: 8, height: 0.7).position(x: 76, y: 29 + CGFloat(i * 3))
            }.allowsHitTesting(false)
            part(.shift, width: 10, height: 13, x: 76, y: 56)
        }
    }

    private var side: some View {
        ZStack {
            Path { path in
                path.move(to: CGPoint(x: 4, y: 65))
                path.addCurve(
                    to: CGPoint(x: 91, y: 25), control1: CGPoint(x: 10, y: 59), control2: CGPoint(x: 74, y: 25))
                path.addCurve(
                    to: CGPoint(x: 141, y: 63), control1: CGPoint(x: 108, y: 23), control2: CGPoint(x: 134, y: 49))
                path.addQuadCurve(to: CGPoint(x: 64, y: 83), control: CGPoint(x: 133, y: 91))
                path.addLine(to: CGPoint(x: 23, y: 81))
                path.addLine(to: CGPoint(x: 5, y: 70))
                path.closeSubpath()
            }.fill(.quaternary).stroke(.secondary, lineWidth: 1)
            Path { path in
                path.move(to: CGPoint(x: 5, y: 69))
                path.addLine(to: CGPoint(x: 81, y: 38))
                path.move(to: CGPoint(x: 47, y: 53))
                path.addQuadCurve(to: CGPoint(x: 65, y: 83), control: CGPoint(x: 54, y: 79))
            }.stroke(.secondary, lineWidth: 0.8)
            Capsule().fill(.secondary).frame(width: 23, height: 8).rotationEffect(.degrees(-18)).position(x: 92, y: 32)
            leader(.gesture, from: CGPoint(x: 26, y: 21), to: CGPoint(x: 39, y: 62))
            leader(.forward, from: CGPoint(x: 52, y: 21), to: CGPoint(x: 61, y: 53))
            leader(.back, from: CGPoint(x: 77, y: 21), to: CGPoint(x: 78, y: 46))
            leader(.panel, from: CGPoint(x: 113, y: 83), to: CGPoint(x: 100, y: 69))
            part(.gesture, width: 16, height: 8, x: 39, y: 62, angle: -21)
            part(.forward, width: 16, height: 8, x: 61, y: 53, angle: -21)
            part(.back, width: 16, height: 8, x: 78, y: 46, angle: -21)
            part(.panel, width: 62, height: 21, x: 93, y: 65, angle: -9)
        }
    }

    private func leader(_ button: MouseButton, from: CGPoint, to: CGPoint) -> some View {
        Path { path in
            path.move(to: from)
            path.addLine(to: to)
        }
        .stroke(selected == button ? Color.accentColor : Color.secondary, lineWidth: selected == button ? 1.6 : 0.8)
        .allowsHitTesting(false)
    }
}
