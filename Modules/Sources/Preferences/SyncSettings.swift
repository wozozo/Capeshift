import SwiftUI

extension SyncProfile.Section {
    var title: String {
        switch self {
        case .search: "Search and input mode"
        case .shortcuts: "Shortcuts"
        case .snippets: "Snippets"
        case .quicklinks: "Quicklinks"
        case .remaps: "Key remapping"
        case .browsers: "Browser rules"
        case .assistant: "AI commands and models"
        case .colorPicker: "Color Picker"
        }
    }
}

public struct SyncSettings: View {
    @ObservedObject private var sync: SettingsSync
    @State private var creation: URL?
    @State private var preview: SyncProfile?
    @State private var restore: Store.Backup?
    @State private var removing: String?
    @State private var disconnecting = false
    @State private var error: String?

    public init(_ sync: SettingsSync) { self.sync = sync }

    public var body: some View {
        Section {
            // Holds what belongs to the whole page, because a modifier on several rows would run for each of them.
            HStack {
                Label(sync.status, systemImage: sync.connected ? "folder.badge.gearshape" : "folder")
                Spacer()
                if sync.busy { ProgressView().controlSize(.small) }
                if sync.pending { Text("Local changes pending").foregroundStyle(.secondary) }
            }
            .alert("Remove the shortcut on all connected Macs?", isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing
            ) { id in
                Button("Cancel", role: .cancel) {}
                Button("Remove", role: .destructive) { sync.removeReservation(id) }
            } message: { Text($0) }
            .alert("Disconnect this Mac?", isPresented: $disconnecting) {
                Button("Cancel", role: .cancel) {}
                Button("Disconnect", role: .destructive) { sync.disconnect() }
            } message: {
                Text(sync.pending ? "Pending changes won’t be sent. Local and folder files will remain." :
                     "Your local settings and the sync folder will remain.")
            }
            .onAppear { sync.check() }
            if let problem = error ?? sync.problem {
                Text(problem).foregroundStyle(.red).textSelection(.enabled)
            }
        }
        Group {
            sections
            folder
            if let creation, let preview { confirmation(creation, preview) }
            if sync.review != nil {
                Section { Button("Review Changes…") { sync.resumeReview() } }
            } else if !sync.backups.isEmpty && creation == nil && sync.waiting == nil {
                backups
            }
        }.disabled(!sync.available || sync.busy)
    }

    private var sections: some View {
        Section("Sync on This Mac") {
            ForEach(SyncProfile.Section.allCases, id: \.self) { section in
                Toggle(section.title, isOn: Binding(
                    get: { sync.selected.contains(section) }, set: { sync.select(section, $0) }))
            }
            Toggle("Chats", isOn: Binding(get: { sync.syncsChats }, set: { sync.setSyncsChats($0) }))
            if let note = sync.chatNote { Text(note).foregroundStyle(.secondary).textSelection(.enabled) }
            Text("Synced settings are saved as plain text, including the text of snippets, links, and AI prompts. Turn snippet expansion, key remapping, and AI commands on or off on each Mac. The API key isn’t synced. Chrome profiles are matched by name.")
                .font(.callout).foregroundStyle(.secondary)
            Text("Chats include the original text of answers you continued, saved as plain text. Once chats sync, update Capeshift on every Mac. Older versions pause syncing.")
                .font(.callout).foregroundStyle(.secondary)
        }
        // The folder being created was described with the current choice.
        .disabled(creation != nil || restore != nil)
    }

    @ViewBuilder private var folder: some View {
        if let path = sync.path {
            Section("Sync Folder") {
                VStack(alignment: .leading, spacing: 6) {
                    Text(path).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                    if let date = sync.lastCheck {
                        Text("Last checked \(date.formatted()). Delivery depends on your cloud provider.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: path) }
                    Button("Check Now") { sync.check() }.disabled(sync.review != nil)
                    Spacer()
                    Button("Disconnect…") { disconnecting = true }
                }
            }
            if !sync.unresolved.isEmpty {
                Section("Reserved shortcuts for unavailable apps or commands") {
                    ForEach(sync.unresolved, id: \.self) { id in
                        HStack {
                            Text(id).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(sync.reservationLabel(id)).foregroundStyle(.secondary)
                            Button("Remove…") { removing = id }.disabled(sync.review != nil)
                        }
                    }
                }
            }
        } else if let waiting = sync.waiting {
            Section("Sync Folder") {
                VStack(alignment: .leading, spacing: 6) {
                    Text(waiting.path).lineLimit(2).truncationMode(.middle)
                    Text("Download the folder in Finder if needed. Your settings stay local until you review the files.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Cancel") { sync.cancelReview() }
                    Button("Check Now") { sync.connect(waiting) }
                }
            }
        } else if sync.review == nil && creation == nil {
            Section("Sync Folder") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Choose a private folder in iCloud Drive or Dropbox to share the settings above between your Macs.")
                    Text("Anyone who can edit this folder can change your settings. Usage history and everything not listed above stay on this Mac.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Create Sync Folder…") { select(create: true) }
                    Button("Connect Existing Folder…") { select(create: false) }
                }
            }
        }
    }

    private func confirmation(_ creation: URL, _ preview: SyncProfile) -> some View {
        Section("Sync Folder") {
            VStack(alignment: .leading, spacing: 6) {
                Text("Create \(creation.path)?").fontWeight(.medium)
                Text("Share \(sync.selectedTitles). Existing folders won’t be replaced.")
            }
            HStack {
                Button("Cancel") { self.creation = nil }
                Button("Create") {
                    self.creation = nil
                    sync.create(at: creation, preview: preview)
                }
            }
        }
    }

    private var backups: some View {
        Section {
            DisclosureGroup("Local Backups") {
                ForEach(sync.backups) { item in
                    LabeledContent(item.id.formatted()) {
                        Button("Restore…") {
                            do {
                                preview = try sync.preview()
                                restore = item
                            } catch { self.error = error.localizedDescription }
                        }
                    }
                }
            }
            if let restore, let preview {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Restore \(restore.id.formatted())? This change will sync if connected.")
                    SyncDifferences(sync: sync, local: preview, incoming: sync.restoredProfile(restore))
                }
                HStack {
                    Button("Cancel") { self.restore = nil }
                    Button("Restore") {
                        sync.restore(restore, expecting: preview)
                        self.restore = nil
                    }
                }
            }
        }
    }

    private func select(create: Bool) {
        error = nil
        restore = nil
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = create ? "Choose where to create the Capeshift folder." : "Choose the existing Capeshift folder."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if create {
            do {
                preview = try sync.preview()
                creation = url.appending(path: "Capeshift")
            } catch { self.error = error.localizedDescription }
        } else { sync.connect(url) }
    }
}
