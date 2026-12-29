import AppKit
import Controls
import SwiftUI
import UniformTypeIdentifiers

public struct QuicklinkSettings: View {
    @ObservedObject private var library: QuicklinkLibrary
    @State private var error: String?

    private let openRaycastExport: (Data) throws -> Void

    /// `openRaycastExport` takes over the import of a `.rayconfig` file.
    public init(_ library: QuicklinkLibrary, openRaycastExport: @escaping (Data) throws -> Void) {
        self.library = library
        self.openRaycastExport = openRaycastExport
    }

    public var body: some View {
        if let draft = library.draft {
            // Another link starts without the previous one's error.
            QuicklinkEditor(library: library).id(draft.id)
        } else {
            list
        }
    }

    private var list: some View {
        Section {
            let links = library.preferences.links.sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            if links.isEmpty { Text("No quicklinks yet.").foregroundStyle(.secondary) }
            ForEach(links) { link in
                EditableRow(
                    name: link.name, edit: { library.draft = link },
                    delete: { attempt { try library.remove(link.id) } }
                ) {
                    Text(link.name).lineLimit(1)
                    if let keyword = link.keyword {
                        Text(keyword).lineLimit(1).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }
            HStack {
                Button("New Quicklink") { library.draft = Quicklink(name: "", link: "") }
                Button("Import…", action: importFile)
            }
            if let error = error ?? library.issue { Text(error).foregroundStyle(.red) }
            Text("Type a keyword or name in the palette, followed by a space and your search. Quicklinks are stored unencrypted on this Mac.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func attempt(_ change: () throws -> Void) {
        do {
            try change()
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "rayconfig")].compactMap { $0 }
        panel.message = "Choose a Raycast export (.rayconfig)."
        panel.prompt = "Import"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt { try openRaycastExport(Data(contentsOf: url)) }
    }
}

/// Edits `library.draft` in place, so the text stays until it is saved or cancelled.
private struct QuicklinkEditor: View {
    @ObservedObject var library: QuicklinkLibrary
    @State private var error: String?
    @FocusState private var naming: Bool

    var body: some View {
        Section {
            TextField("Name", text: field(\.name))
                .focused($naming)
                // The field can take the focus only after it is in the window.
                .onAppear { DispatchQueue.main.async { naming = true } }
            VStack(alignment: .leading, spacing: 6) {
                TextField("Link", text: field(\.link), prompt: Text(verbatim: "https://github.com/search?q={query}"))
                Text("Use {query} where the search text goes.").font(.callout).foregroundStyle(.secondary)
            }
            TextField("Keyword (Optional)", text: keyword)
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { library.draft = nil }.keyboardShortcut(.cancelAction)
                Button("Save", action: save).keyboardShortcut(.defaultAction)
            }
        }
    }

    private func field(_ path: WritableKeyPath<Quicklink, String>) -> Binding<String> {
        Binding(get: { library.draft?[keyPath: path] ?? "" }, set: { library.draft?[keyPath: path] = $0 })
    }

    private var keyword: Binding<String> {
        Binding(get: { library.draft?.keyword ?? "" }, set: { library.draft?.keyword = $0.isEmpty ? nil : $0 })
    }

    /// Keeps the fields when saving fails.
    private func save() {
        guard let draft = library.draft else { return }
        do {
            try library.put(draft)
            library.draft = nil
        } catch { self.error = error.localizedDescription }
    }
}
