import AppKit
import Carbon
import SwiftUI

extension KeyStroke {
    static let outputs: [(label: String, stroke: KeyStroke)] = [
        ("英数", KeyStroke(kVK_JIS_Eisu)), ("かな", KeyStroke(kVK_JIS_Kana)),
        ("←", KeyStroke(kVK_LeftArrow)), ("→", KeyStroke(kVK_RightArrow)),
        ("↑", KeyStroke(kVK_UpArrow)), ("↓", KeyStroke(kVK_DownArrow)),
        ("Home", KeyStroke(kVK_Home)), ("End", KeyStroke(kVK_End)),
        ("Page Up", KeyStroke(kVK_PageUp)), ("Page Down", KeyStroke(kVK_PageDown)),
        ("Esc", .escape), ("`", KeyStroke(kVK_ANSI_Grave)), ("~", KeyStroke(kVK_ANSI_Grave, shiftKey)),
    ]

    @MainActor var label: String {
        Self.outputs.first { $0.stroke == self }?.label ?? Shortcut.label(key: key, modifiers: modifiers)
    }
}

private extension RemapRule.Input {
    @MainActor var label: String {
        switch self {
        case .chord(let stroke, _): Shortcut.label(key: stroke.key, modifiers: stroke.modifiers)
        case .tap(kVK_Command): "Tap Left ⌘"
        case .tap(kVK_RightCommand): "Tap Right ⌘"
        case .tap(kVK_Option): "Tap Left ⌥"
        case .tap(kVK_RightOption): "Tap Right ⌥"
        case .tap(kVK_Control): "Tap Left ⌃"
        case .tap(kVK_RightControl): "Tap Right ⌃"
        case .tap(kVK_Shift): "Tap Left ⇧"
        case .tap(kVK_RightShift): "Tap Right ⇧"
        case .tap(let key): "Key \(key)"
        }
    }

    var side: RemapRule.Side? {
        if case .chord(_, let side) = self { side } else { nil }
    }
}

public struct RemapSettings: View {
    private enum Field { case input, output }

    private struct Draft {
        let id: UUID
        var input: RemapRule.Input?
        var output: KeyStroke?

        init() { id = UUID() }

        init(_ rule: RemapRule) {
            id = rule.id
            input = rule.input
            output = rule.output
        }
    }

    private struct Slot: Equatable {
        let id: UUID
        let field: Field
    }

    @ObservedObject private var remapper: Remapper
    @ObservedObject private var keys: HotKeys
    @State private var draft: Draft?
    @State private var slot: Slot?
    @State private var problem: (id: UUID, message: String)?

    public init(_ remapper: Remapper, keys: HotKeys) {
        self.remapper = remapper
        self.keys = keys
    }

    public var body: some View {
        Section {
            Toggle(
                "Enable Key Remapping",
                isOn: Binding(get: { remapper.active }, set: { remapper.setEnabled($0) }))
            if let error = remapper.error { KeyMonitorError(message: error) }
        }
        Section("Rules") {
            ForEach(remapper.preferences.rules) { row(Draft($0), rule: $0) }
            if let draft { row(draft, rule: nil) }
            // Looks after the whole page, because a modifier on several rows would run for each of them.
            HStack {
                Button("Add Rule") {
                    stop()
                    draft = Draft()
                }.disabled(draft != nil)
                Spacer()
                if remapper.recording {
                    Text("Esc to cancel").font(.callout).foregroundStyle(.secondary)
                    Button("Cancel", action: stop).buttonStyle(.link).font(.callout)
                }
            }
            .onDisappear(perform: stop)
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in stop() }
            Text("Quit other key remapping apps first. Remapping is unavailable in secure fields such as passwords.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func row(_ item: Draft, rule: RemapRule?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    record(Slot(id: item.id, field: .input), item)
                } label: {
                    field(item.input?.label ?? "Record Input", active: isRecording(item.id, .input))
                }
                .buttonStyle(.plain).frame(width: 112, alignment: .leading).accessibilityLabel("Input")
                Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                Menu {
                    ForEach(KeyStroke.outputs, id: \.stroke) { option in
                        Button(option.label) { change(item) { $0.output = option.stroke } }
                    }
                    Divider()
                    Button("Record…") { record(Slot(id: item.id, field: .output), item) }
                } label: {
                    Text(isRecording(item.id, .output) ? "Press keys…" : item.output?.label ?? "Choose Output")
                }
                .frame(width: 122).accessibilityLabel("Output")
                Spacer(minLength: 0)
                if case .chord(let stroke, let side) = item.input {
                    Picker(
                        "Side",
                        selection: Binding(
                            get: { side }, set: { next in change(item) { $0.input = .chord(stroke, next) } })
                    ) {
                        Text("Either").tag(RemapRule.Side.either)
                        Text("Left").tag(RemapRule.Side.left)
                        Text("Right").tag(RemapRule.Side.right)
                    }.labelsHidden().frame(width: 78)
                }
                Button {
                    stop()
                    if let rule { attempt(item.id) { try remapper.remove(rule.id) } } else { draft = nil }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Remove Rule")
                if let rule {
                    Toggle(
                        "Enable Rule",
                        isOn: Binding(
                            get: { rule.enabled },
                            set: { on in
                                var next = rule
                                next.enabled = on
                                attempt(item.id) { try remapper.put(next) }
                            })
                    ).labelsHidden().toggleStyle(.checkbox)
                }
            }
            if case .chord(let stroke, _) = item.input, let title = keys.title(using: stroke) {
                Text("\(item.input?.label ?? "") is also assigned to \(title). Remapping runs first.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let problem, problem.id == item.id {
                Text(problem.message).font(.callout).foregroundStyle(.red)
            }
        }
    }

    private func field(_ text: String, active: Bool) -> some View {
        Text(active ? "Press keys…" : text).font(.system(size: 12, weight: .medium)).lineLimit(1)
            .padding(.horizontal, 6).frame(minHeight: 21)
            .foregroundStyle(active ? Color.accentColor : .primary)
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(active ? Color.accentColor : .primary.opacity(0.22)))
    }

    private func isRecording(_ id: UUID, _ field: Field) -> Bool {
        remapper.recording && slot == Slot(id: id, field: field)
    }

    private func stop() {
        remapper.stopRecording()
        slot = nil
        problem = nil
    }

    private func record(_ next: Slot, _ item: Draft) {
        let repeated = remapper.recording && slot == next
        stop()
        guard !repeated else { return }
        slot = next
        remapper.record { recorded in
            switch (recorded, next.field) {
            case (.cancel, _): stop()
            case (.tap(let key), .input): change(item) { $0.input = .tap(key) }
            case (.stroke(let stroke), .input):
                let input = RemapRule.Input.chord(stroke, item.input?.side ?? .either)
                if input.isValid {
                    change(item) { $0.input = input }
                } else {
                    problem = (item.id, RemapRule.Input.requirement)
                }
            case (.tap, .output): break
            case (.stroke(let stroke), .output): change(item) { $0.output = stroke }
            }
        }
    }

    private func change(_ item: Draft, _ edit: (inout Draft) -> Void) {
        stop()
        var next = item
        edit(&next)
        if var rule = remapper.preferences.rules.first(where: { $0.id == item.id }) {
            guard let input = next.input, let output = next.output else { return }
            rule.input = input
            rule.output = output
            attempt(item.id) { try remapper.put(rule) }
        } else {
            draft = next
            guard let input = next.input, let output = next.output else { return }
            attempt(item.id) {
                try remapper.put(RemapRule(input, output))
                draft = nil
            }
        }
    }

    private func attempt(_ id: UUID, _ action: () throws -> Void) {
        problem = nil
        do { try action() } catch { problem = (id, error.localizedDescription) }
    }
}
