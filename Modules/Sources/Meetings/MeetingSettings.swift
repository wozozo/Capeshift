import SwiftUI

public struct MeetingSettings: View {
    @ObservedObject private var calendar: MeetingCalendar
    @State private var error: String?

    public init(_ calendar: MeetingCalendar) { self.calendar = calendar }

    private func update(_ preferences: MeetingPreferences) {
        Task {
            do {
                try await calendar.update(preferences)
                error = nil
            } catch { self.error = error.localizedDescription }
        }
    }

    public var body: some View {
        let settings = Binding(get: { calendar.preferences }, set: update)
        Section {
            Toggle(isOn: settings.enabled) {
                Text("Show Upcoming Events")
                Text(
                    "Uses the accounts in the macOS Calendar app. When a meeting with a Zoom, Google Meet, or Teams link starts, Capeshift shows a dialog to join. macOS requires full access to read events, but Capeshift never changes them."
                )
            }
            Picker("Show in Menu Bar", selection: settings.lead) {
                ForEach(MeetingPreferences.leads, id: \.self) { Text(Self.title($0)) }
            }
            if let message = calendar.blocked ? "Allow full access to Calendars in System Settings." : error {
                LabeledContent {
                    Button("Open System Settings", action: openSystemSettings)
                } label: {
                    Text(message).foregroundStyle(.red)
                }
            }
        }
        if calendar.preferences.enabled && !calendar.blocked {
            let accounts = Dictionary(grouping: calendar.calendars, by: \.account)
            ForEach(accounts.keys.sorted(), id: \.self) { account in
                Section(account) {
                    ForEach(accounts[account] ?? []) { item in
                        Toggle(item.title, isOn: included(item.id, settings))
                    }
                }
            }
        }
    }

    private func included(_ id: String, _ settings: Binding<MeetingPreferences>) -> Binding<Bool> {
        Binding(
            get: { !settings.wrappedValue.excluded.contains(id) },
            set: {
                if $0 { settings.wrappedValue.excluded.remove(id) } else { settings.wrappedValue.excluded.insert(id) }
            })
    }

    private static func title(_ lead: Int?) -> String {
        guard let lead else { return "Always" }
        return lead == 60 ? "1 Hour Before" : "\(lead) Minutes Before"
    }

    private func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            NSWorkspace.shared.open(url)
        }
    }
}
