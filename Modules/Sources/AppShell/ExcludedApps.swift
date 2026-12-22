import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A section with the apps a feature ignores or is limited to, and a picker to add more. `failure` reports an app that can’t be added.
public struct ExcludedApps: View {
    private let ids: [String]
    private let title: String
    private let prompt: String
    private let change: ([String]) -> Void
    private let failure: (String) -> Void

    /// `prompt` is the button that adds the chosen app.
    public init(
        _ ids: [String], title: String = "Excluded Apps", prompt: String = "Exclude",
        change: @escaping ([String]) -> Void, failure: @escaping (String) -> Void
    ) {
        self.ids = ids
        self.title = title
        self.prompt = prompt
        self.change = change
        self.failure = failure
    }

    public var body: some View {
        Section(title) {
            ForEach(ids, id: \.self) { id in
                ExcludedApp(id: id) { change(ids.filter { $0 != id }) }
            }
            Button("Add App…", action: add)
        }
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(filePath: "/Applications")
        panel.prompt = prompt
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let id = Bundle(url: url)?.bundleIdentifier else {
            return failure("This app can’t be added because it has no bundle identifier.")
        }
        guard !ids.contains(id) else { return }
        change(ids + [id])
    }
}

private struct ExcludedApp: View {
    let id: String
    let remove: () -> Void

    var body: some View {
        let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
        HStack(spacing: 10) {
            if let url {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 24, height: 24)
            } else {
                Image(systemName: "app.dashed").frame(width: 24)
            }
            let name = url.map { FileManager.default.displayName(atPath: $0.path) } ?? id
            Text(name).lineLimit(1)
            Spacer()
            Button(action: remove) { Image(systemName: "minus.circle") }
                .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("Remove \(name)")
        }
    }
}
