import SwiftUI

@MainActor public struct AudioSettings: View {
    @ObservedObject private var audio: AudioDevices
    private let release: (String, AudioPreferences) throws -> Void
    private let didSwitch: () -> Void
    @State private var pending = [AudioDirection: String]()
    @State private var failure: String?
    @State private var editing: AudioLink?
    @State private var device: AudioRoute?
    private var pairs: [AudioLink] { audio.links.filter { $0.named != true } }
    @State private var removing: AudioLink?

    public init(_ audio: AudioDevices, release: @escaping (String, AudioPreferences) throws -> Void, didSwitch: @escaping () -> Void) {
        self.audio = audio
        self.release = release
        self.didSwitch = didSwitch
    }

    public var body: some View {
        Section {
            HStack(alignment: .top, spacing: 16) {
                column(.output)
                Divider()
                column(.input)
            }
            HStack {
                Button("Link Selection", systemImage: "link", action: link).disabled(selection == nil)
                Spacer()
                if !pending.isEmpty {
                    Button("Cancel") { pending.removeAll() }
                    Button("Select Devices") { apply(pending) }.buttonStyle(.borderedProminent)
                }
            }
            if let message = failure ?? audio.error {
                Text(message).foregroundStyle(.red).font(.callout)
            }
        } footer: {
            Text("Use the sliders button for a nickname and default volume. Star a device to keep it at the top.")
        }
        .disabled(audio.busy)
        Section("Linked Devices") {
            if pairs.isEmpty {
                Text("Choose an output and input above, then click Link Selection to save them together.")
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(pairs.enumerated()), id: \.element.id) { index, pair in
                let connected = pair.available(in: audio.routes)
                HStack {
                    Button {
                        choose([.input: pair.input, .output: pair.output].compactMapValues { $0 })
                    } label: {
                        HStack {
                            if index < 9 { Text("⌘" + String(index + 1)).monospacedDigit().foregroundStyle(.secondary) }
                            Text(pair.title).multilineTextAlignment(.leading)
                            if !connected { Text("Disconnected").font(.callout).foregroundStyle(.secondary) }
                            Spacer()
                            if selected(.output)?.uid == pair.output && selected(.input)?.uid == pair.input {
                                Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                            }
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(!connected)
                    .keyboardShortcut(index < 9 ? KeyboardShortcut(KeyEquivalent(Character(String(index + 1)))) : nil)
                    if audio.preferences.links.contains(pair) {
                        Button("Remove", systemImage: "minus.circle") { removing = pair }
                            .labelStyle(.iconOnly).buttonStyle(.borderless).help("Remove linked devices")
                    }
                }
            }
        }
        .disabled(audio.busy)
        Section("Profiles") {
            ForEach(audio.preferences.links.filter { $0.named == true }) { profile in
                HStack {
                    VStack(alignment: .leading) {
                        Text(profile.title)
                        Text(audio.summary(profile)).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Apply") { apply(profile) }.disabled(!profile.available(in: audio.routes))
                    Button("Edit") { editing = profile }
                    Button("Remove", systemImage: "minus.circle") { removing = profile }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                }
            }
            Button("New Profile…", systemImage: "plus") {
                editing = AudioLink(title: "", output: selected(.output)?.uid, input: selected(.input)?.uid)
            }
        }
        .disabled(audio.busy)
        .sheet(item: $editing) { ProfileEditor(audio: audio, profile: $0) }
        .sheet(item: $device) { DeviceEditor(audio: audio, route: $0) }
        .confirmationDialog("Remove this combination and its shortcut?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing
        ) { pair in
            Button("Remove", role: .destructive) {
                do {
                    try audio.remove(pair, commit: release)
                } catch { failure = error.localizedDescription }
            }
        }
        MicrophoneSection(audio: audio, mic: audio.microphone)
        Section("Switching") {
            Toggle("Change devices immediately", isOn: setting(\.immediate))
            Toggle("Notify when other apps or macOS change devices", isOn: setting(\.notifications))
            Toggle("Speak audio device changes", isOn: setting(\.speak))
        }
        .onAppear { audio.reload() }
        .onChange(of: audio.routes) { _, routes in
            if pending.contains(where: { direction, uid in
                !routes.contains { $0.direction == direction && $0.uid == uid }
            }) {
                pending.removeAll()
                failure = "A selected device disconnected. Choose again."
            }
        }
    }

    private func column(_ direction: AudioDirection) -> some View {
        let items = audio.devices(direction).sorted { a, b in
            let favorites = audio.preferences.favorites
            let first = favorites.contains(a.candidate.id), second = favorites.contains(b.candidate.id)
            return first == second ? a.name.localizedStandardCompare(b.name) == .orderedAscending : first
        }
        return VStack(alignment: .leading, spacing: 6) {
            Label(direction.label, systemImage: direction.symbol).font(.headline)
            if items.isEmpty { Text("No devices connected").foregroundStyle(.secondary) }
            ForEach(Array(items.enumerated()), id: \.element.uid) { index, device in
                let key = direction == .output ? String(index + 1) : String(UnicodeScalar(65 + index) ?? "?")
                let favorite = audio.preferences.favorites.contains(device.candidate.id)
                let chosen = selected(direction)?.uid == device.uid
                HStack(spacing: 4) {
                    Button {
                        choose([direction: device.uid])
                    } label: {
                        HStack(spacing: 6) {
                            if index < 9 { Text(key).font(.callout.monospaced()).foregroundStyle(.secondary) }
                            Text(device.name).lineLimit(2).multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                            if device.current { Image(systemName: "checkmark").font(.caption.bold()) }
                        }
                        .padding(6).background(chosen ? Color.accentColor.opacity(0.16) : .clear, in: .rect(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help(device.name + " · " + device.transport)
                    .accessibilityValue(device.current ? "Current" : chosen ? "Selected" : "")
                    .keyboardShortcut(index < 9 ? KeyboardShortcut(KeyEquivalent(Character(key.lowercased())), modifiers: []) : nil)
                    Button("Device Settings", systemImage: "slider.horizontal.3") { self.device = device }
                        .buttonStyle(.borderless).labelStyle(.iconOnly).help("Nickname and default volume")
                    Button {
                        update {
                            if favorite { $0.favorites.remove(device.candidate.id) }
                            else { $0.favorites.insert(device.candidate.id) }
                        }
                    } label: {
                        Image(systemName: favorite ? "star.fill" : "star")
                            .foregroundStyle(favorite ? Color.orange : Color.secondary)
                    }.buttonStyle(.borderless)
                        .accessibilityLabel((favorite ? "Unfavorite " : "Favorite ") + device.name)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func selected(_ direction: AudioDirection) -> AudioRoute? {
        audio.routes.first { device in
            device.direction == direction && (pending[direction].map { device.uid == $0 } ?? device.current)
        }
    }

    private var selection: AudioLink? {
        guard let output = selected(.output), let input = selected(.input),
            !pairs.contains(where: { $0.output == output.uid && $0.input == input.uid })
        else { return nil }
        return AudioLink(output: output, input: input)
    }

    private func link() {
        guard let pair = selection else { return }
        update { $0.links.append(pair) }
    }

    private func choose(_ targets: [AudioDirection: String]) {
        if audio.preferences.immediate { apply(targets) }
        else { pending.merge(targets) { _, new in new } }
    }

    private func apply(_ targets: [AudioDirection: String]) {
        apply(AudioLink(title: "", output: targets[.output], input: targets[.input]))
    }

    private func apply(_ profile: AudioLink) {
        failure = nil
        Task {
            do {
                try await audio.apply(profile)
                pending.removeAll()
                didSwitch()
            } catch { failure = error.localizedDescription }
        }
    }

    private func setting(_ key: WritableKeyPath<AudioPreferences, Bool>) -> Binding<Bool> {
        Binding(get: { audio.preferences[keyPath: key] }, set: { value in
            update { $0[keyPath: key] = value }
            if audio.preferences.immediate { pending.removeAll() }
        })
    }

    private func update(_ change: (inout AudioPreferences) -> Void) {
        do {
            try audio.update(change)
            failure = nil
        } catch { failure = error.localizedDescription }
    }
}

extension AudioRoute: Identifiable {
    public var id: String { candidate.id }
}

extension AudioDevices {
    func summary(_ profile: AudioLink) -> String {
        AudioDirection.allCases.map { direction in
            guard let uid = direction == .output ? profile.output : profile.input else {
                return direction.label + " unchanged"
            }
            guard let route = routes.first(where: { $0.uid == uid && $0.direction == direction }) else {
                return direction.label + " disconnected"
            }
            let level = direction == .output ? profile.outputLevel : profile.inputLevel
            guard let value = level ?? preferences.levels?[route.id] else { return route.name }
            return route.name + (route.supportsVolume == true ? " · \(value)%" : " · Volume unavailable")
        }.joined(separator: "  +  ")
    }
}

private struct VolumeSetting: View {
    let supported: Bool
    let fallback: String
    @Binding var level: Int?

    var body: some View {
        HStack {
            Toggle("Set volume", isOn: Binding(get: { level != nil }, set: { level = $0 ? 50 : nil }))
                .toggleStyle(.checkbox).disabled(!supported && level == nil)
            if let level {
                Slider(value: Binding(get: { Double(level) }, set: { self.level = Int($0) }), in: 0...100, step: 1)
                    .disabled(!supported).accessibilityLabel("Volume")
                Text("\(level)%").monospacedDigit().frame(width: 44, alignment: .trailing)
            } else {
                Spacer()
                Text(supported ? fallback : "Device has no volume control").foregroundStyle(.secondary)
            }
        }
    }
}

private struct DeviceEditor: View {
    @ObservedObject var audio: AudioDevices
    let route: AudioRoute
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var level: Int?
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(route.name + " · " + route.direction.label, systemImage: route.direction.symbol).font(.headline)
            TextField("Nickname", text: $name, prompt: Text("Use device name"))
            VolumeSetting(supported: route.supportsVolume == true, fallback: "Keep current volume", level: $level)
            Text("Applied when you select this device in Capeshift.").foregroundStyle(.secondary)
            if let failure { Text(failure).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    do {
                        try audio.update {
                            var levels = $0.levels ?? [:], names = $0.nicknames ?? [:]
                            levels[route.id] = level
                            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                            names[route.id] = trimmed.isEmpty ? nil : trimmed
                            $0.levels = levels
                            $0.nicknames = names
                        }
                        dismiss()
                    } catch { failure = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 440)
        .onAppear {
            name = audio.preferences.nicknames?[route.id] ?? ""
            level = audio.preferences.levels?[route.id]
        }
    }
}

private struct ProfileEditor: View {
    @ObservedObject var audio: AudioDevices
    @State var profile: AudioLink
    @Environment(\.dismiss) private var dismiss
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Audio Profile").font(.headline)
            TextField("Name", text: $profile.title, prompt: Text("Meeting"))
            device(.output, uid: $profile.output, level: $profile.outputLevel)
            device(.input, uid: $profile.input, level: $profile.inputLevel)
            if let failure { Text(failure).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    do {
                        try audio.update { try $0.store(profile) }
                        dismiss()
                    } catch { failure = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 460)
    }

    @ViewBuilder private func device(_ direction: AudioDirection, uid: Binding<String?>, level: Binding<Int?>) -> some View {
        let items = audio.devices(direction)
        let route = items.first { $0.uid == uid.wrappedValue }
        Picker(direction.label, selection: uid) {
            Text("Keep Current").tag(String?.none)
            if let missing = uid.wrappedValue, route == nil { Text("Disconnected").tag(Optional(missing)) }
            ForEach(items) { Text($0.name).tag(Optional($0.uid)) }
        }.onChange(of: uid.wrappedValue) { level.wrappedValue = nil }
        if let route {
            let fallback = audio.preferences.levels?[route.id].map { "Device default · \($0)%" } ?? "Keep current volume"
            VolumeSetting(supported: route.supportsVolume == true, fallback: fallback, level: level)
        }
    }
}

private struct MicrophoneSection: View {
    @ObservedObject var audio: AudioDevices
    @ObservedObject var mic: Microphone
    @State private var failure: String?

    var body: some View {
        Section {
            HStack {
                Label(mic.name, systemImage: mic.muted == true ? "mic.slash" : "mic")
                Spacer()
                Text(mic.status).foregroundStyle(.secondary)
                Button(mic.muted == true ? "Unmute" : "Mute") {
                    Task {
                        do {
                            try await audio.toggleInput()
                            failure = nil
                        } catch { failure = error.localizedDescription }
                    }
                }.disabled(mic.mode != nil || mic.muted == nil || audio.busy)
            }
            HStack {
                Picker("Hold mode", selection: Binding(get: { audio.preferences.holdMode ?? .talk }, set: { value in
                    do { try audio.update { $0.holdMode = value } }
                    catch { failure = error.localizedDescription }
                })) {
                    ForEach(HoldMode.allCases, id: \.self) { Text($0.rawValue) }
                }.disabled(mic.mode != nil)
                Button(mic.mode == nil ? "Enable for Session" : "Stop") {
                    failure = nil
                    if mic.mode != nil { mic.stop() }
                    else {
                        do { try mic.arm(audio.preferences.holdMode ?? .talk) }
                        catch { failure = error.localizedDescription }
                    }
                }.disabled(audio.busy || (mic.mode == nil && mic.muted == nil))
            }
            if let warning = mic.warning {
                HStack {
                    Text(warning).foregroundStyle(.red)
                    Spacer()
                    Button("Dismiss") { mic.dismissWarning() }
                }
            }
            if let failure { Text(failure).foregroundStyle(.red) }
        } header: {
            Text("Microphone")
        } footer: {
            Text((audio.preferences.holdMode ?? .talk) == .talk
                ? "Assign Hold Microphone Key below. Enabling mutes the default input. Hold the key to talk. Stopping leaves it muted."
                : "Assign Hold Microphone Key below. Hold to mute the default input. Release to restore its previous state.")
        }
        .task {
            while !Task.isCancelled {
                if !audio.busy && mic.mode == nil { mic.refresh() }
                do { try await Task.sleep(for: .milliseconds(600)) } catch { return }
            }
        }
    }
}
