import CommandAPI
import SwiftUI

/// Shown at the checkbox that caused it.
struct ShortcutSwitchError {
    let source: AnyHashable
    let message: String
}

extension HotKeys {
    /// Turns items on or off and reports a failure at the checkbox, `source`.
    fileprivate func setEnabled(
        _ ids: [String], _ on: Bool, from source: AnyHashable, error: Binding<ShortcutSwitchError?>
    ) {
        do {
            try setEnabled(ids, on)
            error.wrappedValue = nil
        } catch let failure {
            error.wrappedValue = ShortcutSwitchError(source: source, message: failure.localizedDescription)
        }
    }
}

struct ShortcutSwitchMessage: View {
    let error: ShortcutSwitchError?
    let source: AnyHashable

    var body: some View {
        if let error, error.source == source {
            Text(error.message).font(.callout).foregroundStyle(.red)
        }
    }
}

/// A checkbox for all items of a category.
struct ShortcutCategorySwitch: View {
    @ObservedObject var keys: HotKeys
    let category: ShortcutCategory
    let title: String
    @Binding var error: ShortcutSwitchError?

    var body: some View {
        let ids = keys.targets.filter { ShortcutCategory($0) == category && !HotKeys.alwaysOn.contains($0.id) }.map(\.id)
        let on = ids.filter(keys.isEnabled).count
        // Two sources show a partial state as mixed. Only the first one changes the items, all in one save.
        let states = [
            Binding(get: { on == ids.count }, set: { keys.setEnabled(ids, $0, from: category, error: $error) }),
            Binding(get: { on > 0 }, set: { _ in }),
        ]
        Toggle(sources: states, isOn: \.self) { Text(title) }
            .toggleStyle(.checkbox).labelsHidden().disabled(ids.isEmpty)
    }
}

/// An app or command with its shortcut and its checkbox.
struct ShortcutRow: View {
    @ObservedObject var keys: HotKeys
    let item: Candidate
    @Binding var error: ShortcutSwitchError?
    var highlighted = false

    private static let icons: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 256
        return cache
    }()

    static func clearIcons() { icons.removeAllObjects() }

    private func icon(for url: URL) -> NSImage {
        if let image = Self.icons.object(forKey: url as NSURL) { return image }
        let image = NSWorkspace.shared.icon(forFile: url.path)
        Self.icons.setObject(image, forKey: url as NSURL)
        return image
    }

    var body: some View {
        let active = keys.recording == item.id
        let on = keys.isEnabled(item.id)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Group {
                    if let url = item.icon {
                        Image(nsImage: icon(for: url)).resizable()
                    } else {
                        Image(systemName: item.info.symbol).font(.system(size: 15)).foregroundStyle(.secondary)
                    }
                }.frame(width: 24, height: 24).opacity(on ? 1 : 0.4)
                Text(item.info.title).lineLimit(1).truncationMode(.middle).foregroundStyle(on ? .primary : .secondary)
                    .help(item.icon?.path ?? item.info.title)
                Spacer(minLength: 8)
                shortcut(active: active).disabled(!on)
                // The columns keep their width without a control in them.
                Group {
                    if keys.hasBinding(item.id) {
                        Button {
                            keys.remove(item.id)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                        }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel("Remove Shortcut for \(item.info.title)")
                    }
                }.frame(width: 16)
                Group {
                    if !HotKeys.alwaysOn.contains(item.id) {
                        Toggle(
                            "Enable \(item.info.title)",
                            isOn: Binding(
                                get: { on }, set: { keys.setEnabled([item.id], $0, from: item.id, error: $error) })
                        )
                        .toggleStyle(.checkbox).labelsHidden()
                    }
                }.frame(width: 16)
            }
            if active {
                HStack {
                    Text("Esc to cancel  ·  Delete to remove")
                    Spacer()
                    Button("Cancel") { keys.stopRecording() }.buttonStyle(.link)
                }.font(.callout).foregroundStyle(.secondary).padding(.leading, 34)
            }
            if let message = keys.message(for: item.id) {
                Text(message).font(.callout).foregroundStyle(.red).padding(.leading, 34)
            }
            ShortcutSwitchMessage(error: error, source: item.id).padding(.leading, 34)
        }
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.accentColor)
                .padding(.horizontal, -6).padding(.vertical, -8)
                .opacity(highlighted ? 0.14 : 0)
                .animation(.easeOut(duration: 0.25), value: highlighted)
        }
    }

    private func shortcut(active: Bool) -> some View {
        let assigned = keys.hasBinding(item.id)
        return Button {
            keys.record(item.id)
        } label: {
            Text(active ? "Press keys…" : keys.savedLabel(item.id) ?? "Record Shortcut")
                .font(.system(size: 12, weight: assigned || active ? .medium : .regular))
                .padding(.horizontal, 8).frame(minWidth: 24, minHeight: 24)
                .foregroundStyle(active ? Color.accentColor : assigned ? .primary : .secondary)
                .background(
                    active ? Color.accentColor.opacity(0.12) : .primary.opacity(assigned ? 0.07 : 0),
                    in: .rect(cornerRadius: 6))
        }
        .buttonStyle(.plain).accessibilityHint(item.info.title)
    }
}

extension View {
    /// Starts a requested recording and stops recording when the page or the window goes away. Goes on one row of the
    /// page, because a modifier on several sections would run for each of them. Another page may appear before this
    /// one disappears, so each page touches only the items it `shows`. `reveal` makes a requested item visible.
    func recordsShortcuts(
        _ keys: HotKeys, shows: @escaping (String) -> Bool, reveal: @escaping () -> Void = {}
    ) -> some View {
        modifier(ShortcutRecording(keys: keys, shows: shows, reveal: reveal))
    }
}

private struct ShortcutRecording: ViewModifier {
    @ObservedObject var keys: HotKeys
    let shows: (String) -> Bool
    let reveal: () -> Void

    func body(content: Content) -> some View {
        content
            .onAppear(perform: showRequested)
            .onChange(of: keys.requested) { showRequested() }
            .onDisappear {
                // Without a recording, this still clears an error.
                if keys.recording.map(shows) ?? true { keys.stopRecording() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
                keys.stopRecording()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in
                keys.stopRecording()
            }
    }

    /// The window scrolls to the row by its ID.
    private func showRequested() {
        guard let id = keys.requested, shows(id) else { return }
        keys.requested = nil
        reveal()
        // Recording the same item again would stop it.
        if keys.recording != id { keys.record(id) }
    }
}

/// Reuse the command recorder on a feature's settings page.
public struct CommandShortcuts: View {
    @ObservedObject private var keys: HotKeys
    private let ids: [String]
    @State private var error: ShortcutSwitchError?

    public init(_ keys: HotKeys, ids: [String]) {
        self.keys = keys
        self.ids = ids
    }

    public var body: some View {
        ForEach(ids, id: \.self) { id in
            if let item = keys.target(id) {
                ShortcutRow(keys: keys, item: item, error: $error)
            }
        }.onDisappear { if let id = keys.recording, ids.contains(id) { keys.stopRecording() } }
    }
}
