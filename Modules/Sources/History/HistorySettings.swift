import SwiftUI

public struct HistorySettings<Notice: View, Exclusions: View>: View {
    @ObservedObject private var history: ClipboardHistory
    @State private var error: String?
    private let notice: Notice
    private let exclusions: ([String], @escaping ([String]) -> Void, @escaping (String) -> Void) -> Exclusions
    private let deleteEntries: () -> Void

    /// `notice` explains a clipboard access problem. `exclusions` lists the excluded apps, changes them,
    /// and reports an error.
    public init(
        _ history: ClipboardHistory, @ViewBuilder notice: () -> Notice,
        @ViewBuilder exclusions: @escaping (
            [String], _ change: @escaping ([String]) -> Void, _ failure: @escaping (String) -> Void
        ) -> Exclusions,
        deleteEntries: @escaping () -> Void
    ) {
        self.history = history
        self.notice = notice()
        self.exclusions = exclusions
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

        exclusions(history.preferences.excluded) { ids in
            var next = history.preferences
            next.excluded = ids
            update(next)
        } _: { error = $0 }

        Section { Button("Delete Entries…", action: deleteEntries) }
    }
}
