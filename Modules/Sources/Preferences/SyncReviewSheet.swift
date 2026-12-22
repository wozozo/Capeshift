import SwiftUI

/// Blocks the settings window until the user decides what to do with settings that aren’t applied yet.
public struct SyncReviewSheet: ViewModifier {
    @ObservedObject private var sync: SettingsSync
    @State private var replacing = false

    public init(_ sync: SettingsSync) { self.sync = sync }

    public func body(content: Content) -> some View {
        // Only the buttons decide. Replacing the window content must not discard the review.
        content.sheet(isPresented: Binding(get: { sync.decision != nil }, set: { _ in })) {
            VStack(alignment: .leading, spacing: 14) {
                if let review = sync.decision { details(review) }
            }
            .padding(20).frame(width: 460)
            .disabled(sync.busy)
            .interactiveDismissDisabled()
            .alert("Use this Mac’s settings on all connected Macs?", isPresented: $replacing) {
                Button("Cancel", role: .cancel) {}
                Button("Use This Mac", role: .destructive) { sync.choose(nil) }
            }
        }
    }

    @ViewBuilder private func details(_ review: SettingsSync.Review) -> some View {
        Text("Synced settings aren’t applied yet").font(.headline)
        Text(review.connection.path).font(.callout).lineLimit(2).truncationMode(.middle)
        Text("Compare settings (this Mac → folder). Your current settings will be backed up.")
            .font(.callout).foregroundStyle(.secondary)
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(review.choices, id: \.writer) { item in
                    if review.choices.count > 1 { Text("Device " + item.writer.prefix(8)).bold() }
                    SyncDifferences(sync: sync, local: review.local, incoming: sync.incoming(item))
                    if review.choices.count > 1 {
                        Button("Use These Settings") { sync.choose(item) }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 240).fixedSize(horizontal: false, vertical: true)
        if let problem = sync.problem {
            Text(problem).font(.callout).foregroundStyle(.red).textSelection(.enabled)
        }
        HStack {
            Button("Use This Mac…") { replacing = true }
            Spacer()
            if sync.busy { ProgressView().controlSize(.small) }
            Button("Not Now") { sync.postponeReview() }.keyboardShortcut(.cancelAction)
            if review.choices.count == 1, let item = review.choices.first {
                Button("Use Folder Settings") { sync.choose(item) }
            }
        }
    }
}

struct SyncDifferences: View {
    let sync: SettingsSync
    let local: SyncProfile
    let incoming: SyncProfile

    var body: some View {
        let lines = sync.differences(local, incoming)
        Text(lines.isEmpty ? "No changes" : lines.joined(separator: "\n"))
            .font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
}
