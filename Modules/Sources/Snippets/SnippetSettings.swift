import AppKit
import CommandAPI
import SwiftUI
import UniformTypeIdentifiers

public struct SnippetSettings<Notice: View, Exclusions: View>: View {
    @ObservedObject private var library: SnippetLibrary
    @State private var error: String?
    @State private var result: String?
    @State private var deleting: Snippet?
    private let openRaycastExport: (Data) throws -> Void
    private let notice: Notice
    private let exclusions: ([String], @escaping ([String]) -> Void, @escaping (String) -> Void) -> Exclusions

    /// `openRaycastExport` takes over the import of a `.rayconfig` file.
    /// `notice` explains a clipboard access problem.
    /// `exclusions` lists the excluded apps, changes them, and reports an error.
    public init(
        _ library: SnippetLibrary, openRaycastExport: @escaping (Data) throws -> Void,
        @ViewBuilder notice: () -> Notice,
        @ViewBuilder exclusions: @escaping (
            [String], _ change: @escaping ([String]) -> Void, _ failure: @escaping (String) -> Void
        ) -> Exclusions
    ) {
        self.library = library
        self.openRaycastExport = openRaycastExport
        self.notice = notice()
        self.exclusions = exclusions
    }

    public var body: some View {
        if let draft = library.draft {
            // Another snippet starts without the previous one's error.
            SnippetEditor(library: library).id(draft.id)
        } else {
            list
        }
    }

    @ViewBuilder private var list: some View {
        Section {
            let snippets = library.preferences.search("")
            if snippets.isEmpty { Text("No snippets yet.").foregroundStyle(.secondary) }
            ForEach(snippets) { snippet in
                HStack(spacing: 12) {
                    Text(snippet.name).lineLimit(1)
                    if let keyword = snippet.keyword {
                        Text(keyword).lineLimit(1).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Group {
                        Button { library.edit(snippet.id) } label: { Image(systemName: "pencil") }
                            .accessibilityLabel("Edit \(snippet.name)")
                        Button { deleting = snippet } label: { Image(systemName: "trash") }
                            .accessibilityLabel("Delete \(snippet.name)")
                    }.buttonStyle(.plain).foregroundStyle(.secondary)
                }
            }
            // On one row, because an alert on the section would appear once for each row.
            HStack {
                Button("New Snippet") { library.create() }
                Button("Import…", action: importFile)
            }
            .alert(
                deleting.map { "Delete “\($0.name)”? This can’t be undone." } ?? "",
                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                presenting: deleting
            ) { snippet in
                Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
                Button("Delete", role: .destructive) { attempt { try library.remove(snippet.id) } }
            }
            if let result { Text(result).foregroundStyle(.secondary) }
            if let error { Text(error).foregroundStyle(.red) }
            Text("Snippets are stored unencrypted on this Mac. Don’t save passwords in them.")
                .font(.callout).foregroundStyle(.secondary)
            notice
        }

        exclusions(library.preferences.excluded) { ids in attempt { try library.setExcluded(ids) } } _: {
            result = nil
            error = $0
        }
    }

    private func attempt(_ change: () throws -> Void) {
        result = nil
        do {
            try change()
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func importFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json] + [UTType(filenameExtension: "rayconfig")].compactMap { $0 }
        panel.message = "Choose a Raycast export (.rayconfig or snippets .json)."
        panel.prompt = "Import"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        attempt {
            let data = try Data(contentsOf: url)
            if url.pathExtension.lowercased() == "rayconfig" {
                try openRaycastExport(data)
            } else {
                result = try library.merge(data).summary
            }
        }
    }
}

/// Edits `library.draft` in place, so the text stays until it is saved or cancelled.
private struct SnippetEditor: View {
    @ObservedObject var library: SnippetLibrary
    @State private var error: String?
    @FocusState private var naming: Bool

    var body: some View {
        Section {
            TextField("Name", text: field(\.name))
                .focused($naming)
                // The field can take the focus only after it is in the window.
                .onAppear { DispatchQueue.main.async { naming = true } }
            VStack(alignment: .leading, spacing: 6) {
                TextField("Keyword", text: keyword)
                Text("Start with a symbol, such as ;addr, so ordinary words don’t expand.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Text").accessibilityHidden(true)
                TextEditor(text: field(\.text)).font(.system(size: 13)).frame(minHeight: 120)
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.22)))
                    .accessibilityLabel("Text")
                let problems = SnippetTemplate(library.draft?.text ?? "").problems
                if !problems.isEmpty {
                    Text("Inserted as plain text: " + problems.joined(separator: ", "))
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { library.draft = nil }.keyboardShortcut(.cancelAction)
                Button("Save", action: save)
            }
        }
    }

    private func field(_ path: WritableKeyPath<Snippet, String>) -> Binding<String> {
        Binding(get: { library.draft?[keyPath: path] ?? "" }, set: { library.draft?[keyPath: path] = $0 })
    }

    // An empty keyword is stored as none, so clearing it leaves an unchanged draft unchanged.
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
