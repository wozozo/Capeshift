import Carbon
import CommandAPI
import SwiftUI

struct MouseButtonsTab: View {
    @ObservedObject var mouse: MouseController
    @ObservedObject var keys: HotKeys
    @ObservedObject var remapper: Remapper
    let setup: MousePreferences?
    /// The bundle ID of the app whose assignments are shown, or empty for all apps.
    @Binding var app: String
    @Binding var recording: MouseButton?
    let cancelInput: () -> Void
    @State private var preview = false
    @State private var importPointer = true
    @State private var skipped = Set<MouseButton>()
    private var p: MousePreferences { mouse.preferences }

    @ViewBuilder var body: some View {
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
                    if remapper.recording { recording = button } else { mouse.issue = remapper.error.map { .message($0) } }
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
}
