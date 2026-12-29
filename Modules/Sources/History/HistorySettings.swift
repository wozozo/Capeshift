import Controls
import SwiftUI

public struct HistorySettings<Notice: View>: View {
    @ObservedObject private var history: ClipboardHistory
    @State private var error: String?
    private let notice: Notice
    private let deleteEntries: () -> Void

    /// `notice` explains a clipboard access problem.
    public init(
        _ history: ClipboardHistory, @ViewBuilder notice: () -> Notice, deleteEntries: @escaping () -> Void
    ) {
        self.history = history
        self.notice = notice()
        self.deleteEntries = deleteEntries
    }

    private func update(_ preferences: HistoryPreferences) {
        Task {
            do {
                try await history.update(preferences)
                error = nil
            } catch { self.error = error.localizedDescription }
        }
    }

    public var body: some View {
        let settings = Binding(get: { history.preferences }, set: update)
        Section {
            Toggle(isOn: settings.enabled) {
                Text("Save Clipboard History")
                Text(
                    "Text and images you copy are stored unencrypted on this Mac. Items marked as sensitive and copies from excluded apps are skipped, but some sensitive data may still be saved."
                )
            }
            Picker("Keep History For", selection: settings.days) {
                ForEach(HistoryPreferences.periods, id: \.self) { Text($0 == 1 ? "1 Day" : "\($0) Days") }
            }
            if let message = error ?? history.issue { Text(message).foregroundStyle(.red) }
            notice
        }

        ExcludedApps(history.preferences.excluded) { ids in
            var next = history.preferences
            next.excluded = ids
            update(next)
        } failure: { error = $0 }

        Section { Button("Delete Entries…", action: deleteEntries) }
    }
}
