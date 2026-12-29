import SwiftUI

public struct WindowSettings: View {
    @ObservedObject private var keys: HotKeys
    private let selected: String?
    private let preset: HotKeys.Bindings
    @State private var skipped = [String]()
    @State private var showsSkipped = true
    @State private var presetError: String?
    @State private var switchError: ShortcutSwitchError?

    public init(_ keys: HotKeys, preset: HotKeys.Bindings, selected: String? = nil) {
        self.selected = selected
        self.keys = keys
        self.preset = preset
    }

    public var body: some View {
        Section {
            LabeledContent {
                ShortcutCategorySwitch(
                    keys: keys, category: .window, title: "Enable Window Commands", error: $switchError)
            } label: {
                Text("Enable Window Commands")
                Text("Turn off to hide them from the palette and stop their shortcuts. The shortcuts stay saved.")
                ShortcutSwitchMessage(error: switchError, source: ShortcutCategory.window)
            }
            .onChange(of: selected) { if selected != nil { keys.stopRecording() } }
            .recordsShortcuts(keys, shows: keys.isWindowCommand)
            presetRow
        }
        Section {
            ForEach(keys.targets.filter { keys.isWindowCommand($0.id) }) {
                ShortcutRow(keys: keys, item: $0, error: $switchError, highlighted: selected == $0.id).id($0.id)
            }
        } footer: {
            Text("Try another shortcut if nothing happens or two apps respond.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var presetRow: some View {
        LabeledContent {
            Button("Assign", action: assignPreset).disabled(keys.recording != nil)
                .accessibilityLabel("Assign Magnet Shortcuts")
        } label: {
            Text("Assign Magnet Shortcuts")
            Text("Adds the shortcuts Magnet uses. The ones you have stay.")
            if let presetError { Text(presetError).foregroundStyle(.red) }
        }
        if !skipped.isEmpty {
            DisclosureGroup("Skipped shortcuts (\(skipped.count))", isExpanded: $showsSkipped) {
                Text(skipped.joined(separator: "\n")).font(.callout).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func assignPreset() {
        skipped = []
        presetError = nil
        do { skipped = try keys.assign(preset).skipped } catch { presetError = error.localizedDescription }
    }
}
