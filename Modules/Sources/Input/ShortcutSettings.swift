import CommandAPI
import SwiftUI

public struct ShortcutSettings: View {
    @ObservedObject private var keys: HotKeys
    @State private var filter = ShortcutFilter()
    @State private var switchError: ShortcutSwitchError?

    public init(_ keys: HotKeys) { self.keys = keys }

    public var body: some View {
        let targets = keys.targets.filter { !keys.isWindowCommand($0.id) }
        let shown = Dictionary(grouping: filter.items(targets, assigned: keys.hasBinding), by: ShortcutCategory.init)
        let missing = [
            ShortcutCategory.applications: keys.missingApplications.filter { filter.matches([$0]) },
            .shortcuts: keys.missingShortcuts.filter { filter.matches([keys.title($0)]) },
            .ai: keys.missingAICommands.filter { filter.matches([keys.title($0)]) },
        ].filter { !$0.value.isEmpty && (filter.category == nil || filter.category == $0.key) }
        Section {
            searchField
            Text("Try another shortcut if nothing happens or two apps respond.")
                .font(.callout).foregroundStyle(.secondary)
            if shown.isEmpty && missing.isEmpty {
                ContentUnavailableView(
                    filter.assignedOnly && filter.query.isEmpty ? "No Assigned Shortcuts" : "Nothing Found",
                    systemImage: filter.assignedOnly ? "keyboard" : "magnifyingglass",
                    description: Text(filter.emptyMessage))
            }
        }
        ForEach(ShortcutCategory.commandsPage) { category in
            let items = shown[category] ?? []
            let absent = missing[category] ?? []
            if !items.isEmpty || !absent.isEmpty {
                Section {
                    ForEach(absent, id: \.self, content: missingRow)
                    ForEach(items) { ShortcutRow(keys: keys, item: $0, error: $switchError).id($0.id) }
                } header: {
                    header(category, count: items.count)
                }
            }
        }
    }

    /// Changes the filter on behalf of the user. The row being recorded may disappear.
    private func change<T: Equatable>(_ path: WritableKeyPath<ShortcutFilter, T>) -> Binding<T> {
        Binding(
            get: { filter[keyPath: path] },
            set: {
                // The search field writes its text again when it loses the focus.
                guard filter[keyPath: path] != $0 else { return }
                keys.stopRecording()
                filter[keyPath: path] = $0
            })
    }

    // Holds what belongs to the whole page, because a modifier on several sections would run for each of them.
    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search", text: change(\.query), prompt: Text("Search apps and commands"))
                .labelsHidden().textFieldStyle(.plain).disabled(keys.recording != nil)
            if !filter.query.isEmpty {
                Button {
                    filter.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Clear Search")
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("Category", selection: change(\.category)) {
                        Text("All Categories").tag(ShortcutCategory?.none)
                        ForEach(ShortcutCategory.commandsPage) { Text($0.rawValue).tag(Optional($0)) }
                    }.pickerStyle(.inline).labelsHidden()
                    Divider()
                    Toggle("Assigned Only", isOn: change(\.assignedOnly))
                } label: {
                    Label(
                        filter.category?.rawValue ?? "All Categories",
                        systemImage: filter.assignedOnly
                            ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                }.labelStyle(.titleAndIcon)
            }
        }
        .recordsShortcuts(keys, shows: { !keys.isWindowCommand($0) }, reveal: { filter = ShortcutFilter() })
    }

    private func header(_ category: ShortcutCategory, count: Int) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(category.rawValue)
                Group {
                    switch category {
                    case .applications: Text("Press a shortcut to open or show an app. Press it again to hide it.")
                    case .shortcuts: Text("Run a shortcut from the Shortcuts app.")
                    case .ai: Text("Run an AI command you created.")
                    case .capeshift: Text("Run a Capeshift command from any application.")
                    case .window, .audio, .system: EmptyView()
                    }
                }.font(.callout).foregroundStyle(.secondary)
                ShortcutSwitchMessage(error: switchError, source: category)
            }
            Spacer()
            if category == .applications {
                Text("\(count) \(count == 1 ? "application" : "applications")")
                    .font(.callout).monospacedDigit().foregroundStyle(.secondary)
            }
            ShortcutCategorySwitch(
                keys: keys, category: category, title: "Enable All in \(category.rawValue)", error: $switchError
            )
            .disabled(filter.isNarrowed)
            .help(filter.isNarrowed ? "Show every item to change them together." : "Turn all on or off")
        }
    }

    private func missingRow(_ id: String) -> some View {
        LabeledContent {
            Text(keys.savedLabel(id) ?? "")
            Button("Remove") { keys.remove(id) }
        } label: {
            Label(keys.title(id), systemImage: "exclamationmark.triangle")
                .lineLimit(1).help(id.hasPrefix("/") ? id : keys.title(id))
            Text(keys.message(for: id) ?? "Unavailable · Shortcut reserved")
        }
    }
}
