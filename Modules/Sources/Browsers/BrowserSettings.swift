import SwiftUI

public struct BrowserSettings<Apps: View>: View {
    @ObservedObject private var router: BrowserRouter
    @State private var options = [BrowserOption]()
    @State private var isDefault = InstalledBrowsers.isDefault
    @State private var draft: BrowserRule?
    @State private var deleting: BrowserRule?
    @State private var error: String?
    private let apps: ([String], @escaping ([String]) -> Void, @escaping (String) -> Void) -> Apps

    /// `apps` lists the apps a rule applies to, changes them, and reports an error.
    public init(
        _ router: BrowserRouter,
        @ViewBuilder apps: @escaping (
            [String], _ change: @escaping ([String]) -> Void, _ failure: @escaping (String) -> Void
        ) -> Apps
    ) {
        self.router = router
        self.apps = apps
    }

    public var body: some View {
        // This section stays while a rule is edited, so its first row can look after the whole page.
        general
        if let draft {
            BrowserRuleEditor(rule: draft, options: options, apps: apps) { self.draft = nil } save: { rule in
                try change { preferences in
                    if let index = preferences.rules.firstIndex(where: { $0.id == rule.id }) {
                        preferences.rules[index] = rule
                    } else {
                        preferences.rules.append(rule)
                    }
                }
                self.draft = nil
            }
        } else {
            prompt
            profiles
            rules
        }
    }

    private var general: some View {
        Section {
            LabeledContent(isDefault ? "Capeshift is your default browser." : "Capeshift is not your default browser.") {
                if !isDefault { Button("Set as Default…", action: makeDefault) }
            }
            .onAppear(perform: refresh)
            // The user may be back from System Settings. The prompt and the palette can’t become main, so opening a
            // link never reads Chrome’s profiles.
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) {
                if ($0.object as? NSWindow)?.canBecomeMain == true { refresh() }
            }
            .onChange(of: draft == nil) { router.editing = !$1 }
            .onDisappear { router.editing = false }
            .onChange(of: router.preferences.profiles) { options = InstalledBrowsers.options($1) }
            DestinationPicker(
                title: "Open Links In", options: options,
                selection: Binding(
                    get: { router.preferences.fallback }, set: { new in attempt { $0.fallback = new } }))
            Text("Hold Fn while clicking a link to choose a browser. Links clicked inside a browser stay there.")
                .font(.callout).foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red) }
        }
    }

    private var prompt: some View {
        Section("Shown in Prompt") {
            let shown = router.preferences.shown ?? options.map(\.destination)
            ForEach(shown + options.map(\.destination).filter { !shown.contains($0) }, id: \.self) { item in
                let option = options.first { $0.destination == item }
                let name = option?.name ?? item.missingName ?? "Unavailable"
                HStack(spacing: 10) {
                    if let option {
                        BrowserIcon(option: option, size: 24)
                    } else {
                        Image(systemName: "app.dashed").frame(width: 24)
                    }
                    Text(name).lineLimit(1).foregroundStyle(option == nil ? .secondary : .primary)
                    Spacer()
                    if let index = shown.firstIndex(of: item) {
                        MoveButtons(name: name, index: index, count: shown.count) { target in
                            attempt { $0.shown = shown.moving(index, to: target) }
                        }
                    }
                    Toggle(
                        name,
                        isOn: Binding(
                            get: { shown.contains(item) },
                            set: { on in attempt { $0.shown = on ? shown + [item] : shown.filter { $0 != item } } })
                    )
                    .labelsHidden().toggleStyle(.checkbox).disabled(shown == [item])
                }
            }
        }
    }

    private var profiles: some View {
        Section("Chrome Profiles") {
            switch router.problem {
            case nil:
                LabeledContent(router.preferences.profiles.map(\.name).joined(separator: ", ")) {
                    Button("Refresh", action: refresh)
                }
            case .blocked:
                Text(
                    "macOS is blocking access to Chrome profiles. Turn on Google Chrome under Capeshift in Files & Folders."
                ).foregroundStyle(.red)
                HStack {
                    Button("Open System Settings", action: openSystemSettings)
                    Button("Try Again", action: refresh)
                }
            case .missing: Text("Google Chrome has no profiles on this Mac.").foregroundStyle(.secondary)
            case .unreadable: Text("Couldn’t read Chrome profiles.").foregroundStyle(.red)
            }
        }
    }

    private var rules: some View {
        Section("Rules") {
            let rules = router.preferences.rules
            ForEach(Array(rules.enumerated()), id: \.element.id) { index, rule in
                HStack(spacing: 10) {
                    Text(rule.title).lineLimit(1)
                    Text("→ " + DestinationPicker.name(rule.destination, options)).lineLimit(1)
                        .foregroundStyle(.secondary)
                    Spacer()
                    MoveButtons(name: rule.title, index: index, count: rules.count) { target in
                        attempt { $0.rules = rules.moving(index, to: target) }
                    }
                    Group {
                        Button { draft = rule } label: { Image(systemName: "pencil") }
                            .accessibilityLabel("Edit \(rule.title)")
                        Button { deleting = rule } label: { Image(systemName: "trash") }
                            .accessibilityLabel("Delete \(rule.title)")
                    }.buttonStyle(.plain).foregroundStyle(.secondary)
                    Toggle(
                        rule.title,
                        isOn: Binding(get: { rule.enabled }, set: { on in attempt { $0.rules[index].enabled = on } })
                    ).labelsHidden().toggleStyle(.checkbox)
                }
            }
            // On one row, because an alert on the section would appear once for each row.
            Button("Add Rule…") {
                draft = BrowserRule(
                    destination: router.preferences.fallback, conditions: [URLCondition(kind: .domain, pattern: "")])
            }
            .alert(
                deleting.map { "Delete “\($0.title)”? This can’t be undone." } ?? "",
                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting
            ) { rule in
                Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
                Button("Delete", role: .destructive) { attempt { $0.rules.removeAll { $0.id == rule.id } } }
            }
            Text("The first rule that matches is used.").font(.callout).foregroundStyle(.secondary)
        }
    }

    private func refresh() {
        isDefault = InstalledBrowsers.isDefault
        router.refreshProfiles()
        options = InstalledBrowsers.options(router.preferences.profiles)
    }

    private func change(_ edit: (inout BrowserPreferences) -> Void) throws {
        var next = router.preferences
        edit(&next)
        try router.update(next)
        error = nil
    }

    private func attempt(_ edit: (inout BrowserPreferences) -> Void) {
        do { try change(edit) } catch { self.error = error.localizedDescription }
    }

    private func makeDefault() {
        Task {
            router.asking(true)
            try? await InstalledBrowsers.makeDefault()
            router.asking(false)
            isDefault = InstalledBrowsers.isDefault
            error = isDefault ? nil : "Capeshift wasn’t set as your default browser."
        }
    }

    private func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders") {
            NSWorkspace.shared.open(url)
        }
    }
}

struct DestinationPicker: View {
    let title: String
    let options: [BrowserOption]
    @Binding var selection: Destination

    static func name(_ destination: Destination, _ options: [BrowserOption]) -> String {
        if destination == .prompt { return "Prompt" }
        return options.first { $0.destination == destination }?.name ?? destination.missingName ?? "Unavailable"
    }

    var body: some View {
        Picker(title, selection: $selection) {
            Text("Prompt").tag(Destination.prompt)
            Divider()
            ForEach(options) { Text($0.name).tag($0.destination) }
            if selection != .prompt, !options.contains(where: { $0.destination == selection }) {
                Text(selection.missingName ?? "Unavailable").tag(selection)
            }
        }
    }
}

private struct MoveButtons: View {
    let name: String
    let index: Int
    let count: Int
    let move: (Int) -> Void

    var body: some View {
        Button { move(index - 1) } label: { Image(systemName: "chevron.up") }
            .buttonStyle(.plain).disabled(index == 0).accessibilityLabel("Move \(name) Up")
        Button { move(index + 1) } label: { Image(systemName: "chevron.down") }
            .buttonStyle(.plain).disabled(index == count - 1).accessibilityLabel("Move \(name) Down")
    }
}

private extension Array {
    func moving(_ index: Int, to target: Int) -> Self {
        var result = self
        result.swapAt(index, target)
        return result
    }
}

private extension BrowserRule {
    /// Describes a rule without a name by what it matches.
    var title: String {
        if !name.isEmpty { return name }
        if let condition = conditions.first { return condition.pattern }
        let app = sources.first.flatMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
        return app.map { FileManager.default.displayName(atPath: $0.path) } ?? sources.first ?? "Untitled"
    }
}
